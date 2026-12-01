defmodule ParcelioWeb.HealthController do
  use ParcelioWeb, :controller

  alias Parcelio.Repo

  def live(conn, _params), do: reply(conn, 200, "ok")

  def ready(conn, _params) do
    case Repo.query("SELECT id FROM household_state LIMIT 1", [], timeout: 1_500, log: false) do
      {:ok, %{num_rows: 1}} -> reply(conn, 200, "ready")
      _ -> reply(conn, 503, "unavailable")
    end
  catch
    :exit, _ -> reply(conn, 503, "unavailable")
  end

  defp reply(conn, status, body) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("text/plain")
    |> send_resp(status, body)
  end
end
