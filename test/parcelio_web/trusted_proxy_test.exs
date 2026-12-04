defmodule ParcelioWeb.TrustedProxyTest do
  use ExUnit.Case, async: true
  import Plug.Conn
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
end
