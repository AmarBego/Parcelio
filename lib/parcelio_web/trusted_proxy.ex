defmodule ParcelioWeb.TrustedProxy do
  @moduledoc false
  import Plug.Conn

  def call(conn, peers) do
    if normalize(conn.remote_ip) in peers do
      chain = get_req_header(conn, "x-forwarded-for")

      case chain do
        [value] when byte_size(value) <= 1024 ->
          hops =
            value |> String.split(",") |> Enum.reverse() |> Enum.map(&address(String.trim(&1)))

          case Enum.find(hops, fn hop ->
                 case hop do
                   {:ok, ip} -> ip not in peers
                   _ -> true
                 end
               end) do
            {:ok, ip} -> %{conn | remote_ip: ip}
            _ -> conn
          end

        _ ->
          conn
      end
    else
      conn |> delete_req_header("x-forwarded-proto") |> delete_req_header("x-forwarded-for")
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
