defmodule ParcelioWeb.TrustedProxy do
  @moduledoc false
  import Plug.Conn
  require Logger

  def call(conn, peers, require_https \\ false) do
    peer = normalize(conn.remote_ip)
    trusted? = peer in peers

    case forwarding_error(conn, peer, trusted?, require_https) do
      nil when trusted? ->
        put_client_address(conn, peers)

      nil ->
        conn |> delete_req_header("x-forwarded-proto") |> delete_req_header("x-forwarded-for")

      reason ->
        proxy_unavailable(conn, peer, reason)
    end
  end

  def health_probe?(conn), do: conn.path_info in [["livez"], ["readyz"]]

  defp forwarding_error(%{scheme: :http} = conn, peer, trusted?, true) do
    proto = get_req_header(conn, "x-forwarded-proto")
    direct? = proto == [] and get_req_header(conn, "x-forwarded-for") == []
    loopback? = peer in [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}]

    cond do
      health_probe?(conn) or proto in [["http"], ["ws"]] ->
        nil

      trusted? and proto in [["https"], ["wss"]] ->
        nil

      direct? and (loopback? or not trusted?) ->
        nil

      trusted? ->
        "configure the proxy to send one X-Forwarded-Proto header with the visitor's scheme"

      true ->
        "check the connector's Docker name or immediate IP in PARCELIO_TRUSTED_PROXIES"
    end
  end

  defp forwarding_error(_conn, _peer, _trusted?, _require_https), do: nil

  defp proxy_unavailable(conn, peer, reason) do
    Logger.warning(
      "Parcelio could not verify HTTPS from proxy peer #{:inet.ntoa(peer)}. #{reason}"
    )

    {type, body} =
      case conn.path_info do
        ["api" | _] ->
          {"application/json", Jason.encode!(%{error: "https_proxy_unverified"})}

        _ ->
          {"text/plain",
           "Parcelio could not verify its HTTPS proxy. The server owner can check Parcelio's logs.\n"}
      end

    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type(type)
    |> send_resp(503, body)
    |> halt()
  end

  defp put_client_address(conn, peers) do
    case get_req_header(conn, "x-forwarded-for") do
      [value] when byte_size(value) <= 1024 ->
        hops = value |> String.split(",") |> Enum.reverse() |> Enum.map(&address(String.trim(&1)))

        case Enum.find(hops, fn
               {:ok, ip} -> ip not in peers
               _ -> true
             end) do
          {:ok, ip} -> %{conn | remote_ip: ip}
          _ -> conn
        end

      _ ->
        conn
    end
  end

  def address(text) do
    case :inet.parse_strict_address(String.to_charlist(text)) do
      {:ok, ip} -> {:ok, normalize(ip)}
      error -> error
    end
  end

  defp normalize({0, 0, 0, 0, 0, 65535, hi, lo}),
    do: {div(hi, 256), rem(hi, 256), div(lo, 256), rem(lo, 256)}

  defp normalize(ip), do: ip
end
