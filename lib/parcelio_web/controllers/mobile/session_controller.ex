defmodule ParcelioWeb.Mobile.SessionController do
  use ParcelioWeb, :controller

  alias Parcelio.Accounts.MobileDevices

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
      push_public_key: Parcelio.Notifications.public_key()
    })
  end

  def delete(conn, _params) do
    :ok = MobileDevices.revoke(conn.assigns.current_scope, conn.assigns.mobile_session_id)
    send_resp(conn, :no_content, "")
  end
end
