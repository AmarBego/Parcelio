defmodule ParcelioWeb.CarrierDirectoryController do
  use ParcelioWeb, :controller

  def show(conn, _params) do
    case Parcelio.Tracking.Engine.carrier_directory() do
      :unavailable ->
        conn
        |> put_resp_header("cache-control", "no-store")
        |> put_status(:service_unavailable)
        |> json(%{error: "Carrier directory is temporarily unavailable."})

      {etag, directory} ->
        serve_directory(conn, etag, directory)
    end
  end

  defp serve_directory(conn, etag, directory) do
    conn =
      conn
      |> put_resp_content_type("application/json")
      |> put_resp_header("cache-control", "private, max-age=300")
      |> put_resp_header("etag", etag)

    tags = conn |> get_req_header("if-none-match") |> Enum.flat_map(&Plug.Conn.Utils.list/1)

    if Enum.any?(tags, &(&1 in [etag, String.trim_leading(etag, "W/"), "*"])) do
      send_resp(conn, 304, "")
    else
      send_resp(conn, 200, directory)
    end
  end
end
