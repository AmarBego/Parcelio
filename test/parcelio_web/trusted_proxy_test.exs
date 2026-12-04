defmodule ParcelioWeb.TrustedProxyTest do
  use ExUnit.Case, async: true
  import Plug.Conn
  import ExUnit.CaptureLog
  alias ParcelioWeb.TrustedProxy

  test "only configured peers can convey a client address and scheme" do
    peer = {192, 0, 2, 4}

    conn =
      %{Plug.Test.conn(:get, "/") | remote_ip: peer}
      |> put_req_header("x-forwarded-proto", "https")
      |> put_req_header("x-forwarded-for", "192.0.2.10, 192.0.2.20")

    assert TrustedProxy.call(conn, [peer]).remote_ip == {192, 0, 2, 20}
    mapped = %{conn | remote_ip: {0, 0, 0, 0, 0, 65535, 0xC000, 0x0204}}
    assert TrustedProxy.call(mapped, [peer]).remote_ip == {192, 0, 2, 20}
    direct = TrustedProxy.call(conn, [])
    assert direct.remote_ip == peer
    assert get_req_header(direct, "x-forwarded-proto") == []
  end

  test "an unrecognized HTTPS proxy gets one uncached error and logs the socket peer" do
    peer = {172, 22, 0, 5}
    conn = %{Plug.Test.conn(:get, "/auth/oidc/callback?code=private-code") | remote_ip: peer}
    conn = put_req_header(conn, "x-forwarded-proto", "https")

    log =
      capture_log(fn ->
        rejected = TrustedProxy.call(conn, [], true)
        assert rejected.halted and rejected.status == 503
        assert get_resp_header(rejected, "cache-control") == ["no-store"]
        assert get_resp_header(rejected, "location") == []
        refute rejected.resp_body =~ "172.22.0.5"
      end)

    assert log =~ "proxy peer 172.22.0.5"
    refute log =~ "private-code"
  end

  @tag capture_log: true
  test "mobile clients receive the proxy diagnostic as JSON" do
    conn =
      Plug.Test.conn(:get, "/api/compatibility") |> put_req_header("x-forwarded-proto", "https")

    rejected = TrustedProxy.call(conn, [], true)
    assert rejected.status == 503
    assert Jason.decode!(rejected.resp_body) == %{"error" => "https_proxy_unverified"}
  end

  @tag capture_log: true
  test "a trusted proxy must supply an unambiguous scheme and health probes still work" do
    peer = {172, 22, 0, 6}
    conn = %{Plug.Test.conn(:get, "/users/log-in") | remote_ip: peer}
    assert TrustedProxy.call(conn, [peer], true).status == 503
    duplicate = put_req_header(conn, "x-forwarded-proto", "https,http")
    assert TrustedProxy.call(duplicate, [peer], true).status == 503

    for probe <- ["/livez", "/readyz"] do
      conn = %{Plug.Test.conn(:get, probe) | remote_ip: peer}
      assert TrustedProxy.health_probe?(conn)
      refute TrustedProxy.call(conn, [peer], true).halted

      refute TrustedProxy.call(put_req_header(conn, "x-forwarded-proto", "https"), [], true).halted
    end
  end

  test "direct HTTP and forwarded HTTP reach the HTTPS redirect, trusted HTTPS receives HSTS" do
    ssl =
      Plug.SSL.init(
        rewrite_on: [:x_forwarded_proto],
        host: "parcelio.example.test",
        exclude: [],
        log: false
      )

    peer = {172, 22, 0, 7}
    conn = %{Plug.Test.conn(:get, "/users/log-in") | remote_ip: peer}

    assert conn |> TrustedProxy.call([], true) |> Plug.SSL.call(ssl) |> Map.fetch!(:status) == 301
    http = put_req_header(conn, "x-forwarded-proto", "http")

    assert http |> TrustedProxy.call([peer], true) |> Plug.SSL.call(ssl) |> Map.fetch!(:status) ==
             301

    https =
      conn
      |> put_req_header("x-forwarded-proto", "https")
      |> TrustedProxy.call([peer], true)
      |> Plug.SSL.call(ssl)

    refute https.halted
    assert https.scheme == :https
    assert get_resp_header(https, "strict-transport-security") != []
  end
end
