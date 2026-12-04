defmodule ParcelioWeb.Mobile.NotificationController do
  use ParcelioWeb, :controller

  alias Parcelio.Notifications

  def start(conn, _) do
    Notifications.start_delivery_alerts(conn.assigns.current_scope)
    send_resp(conn, :no_content, "")
  end

  def index(conn, params) do
    case cursor(params["after"]) do
      {:ok, cursor} ->
        json(conn, Notifications.alerts(conn.assigns.current_scope, cursor))

      :error ->
        conn |> put_status(:bad_request) |> json(%{error: "invalid_cursor"})
    end
  end

  def reminders(conn, params) do
    case cursor(params["after"]) do
      {:ok, after_id} ->
        json(
          conn,
          Parcelio.Notifications.FollowUpAlerts.feed(conn.assigns.current_scope, after_id)
        )

      :error ->
        conn |> put_status(:bad_request) |> json(%{error: "invalid_cursor"})
    end
  end

  defp cursor(nil), do: {:ok, nil}

  defp cursor(value) when is_binary(value) and byte_size(value) in 1..19 do
    case Integer.parse(value) do
      {id, ""} when id in 0..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> :error
    end
  end

  defp cursor(_), do: :error
end
