defmodule ParcelioWeb.Mobile.SessionController do
  use ParcelioWeb, :controller

  alias Parcelio.Accounts.MobileDevices
  alias Parcelio.Notifications
  alias ParcelioWeb.Layouts

  def exchange(conn, params) do
    case MobileDevices.exchange(params["code"], params["verifier"]) do
      {:ok, token} ->
        conn |> put_status(:created) |> json(%{token: token})

      {:error, :invalid_pairing} ->
        conn |> put_status(:unauthorized) |> json(%{error: "invalid_pairing"})
    end
  end

  def show(conn, _params) do
    user = conn.assigns.current_scope.user

    json(conn, %{
      display_name: user.display_name,
      accent_color: user.accent_color || Layouts.default_accent(),
      push_public_key: Notifications.public_key(),
      push_registered:
        Notifications.mobile_registered?(
          conn.assigns.current_scope,
          conn.assigns.mobile_session_id
        )
    })
  end

  def delete(conn, _params) do
    :ok = MobileDevices.revoke(conn.assigns.current_scope, conn.assigns.mobile_session_id)
    send_resp(conn, :no_content, "")
  end

  def register_push(conn, attrs) do
    case Notifications.register_mobile_device(
           conn.assigns.current_scope,
           conn.assigns.mobile_session_id,
           attrs
         ) do
      {:ok, _} ->
        Notifications.start_delivery_alerts(conn.assigns.current_scope)
        send_resp(conn, :no_content, "")

      {:error, :push_unavailable} ->
        error(conn, :service_unavailable, "push_unavailable")

      {:error, :forbidden} ->
        error(conn, :unauthorized, "device_unauthorized")

      {:error, :already_registered} ->
        error(conn, :conflict, "push_already_registered")

      {:error, :invalid_subscription} ->
        error(conn, :unprocessable_content, "invalid_push_subscription")
    end
  end

  def remove_push(conn, _params) do
    :ok =
      Notifications.remove_mobile_device(
        conn.assigns.current_scope,
        conn.assigns.mobile_session_id
      )

    send_resp(conn, :no_content, "")
  end

  defp error(conn, status, code), do: conn |> put_status(status) |> json(%{error: code})
end
