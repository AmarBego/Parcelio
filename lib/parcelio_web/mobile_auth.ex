defmodule ParcelioWeb.MobileAuth do
  import Plug.Conn
  import Phoenix.Controller, only: [json: 2]
  alias Parcelio.Accounts.MobileDevices

  def no_store(conn, _opts), do: put_resp_header(conn, "cache-control", "private, no-store")

  def require_device(conn, _opts) do
    with [token] <- get_req_header(conn, "x-parcelio-device-token"),
         {:ok, id, scope} <- MobileDevices.authenticate(token) do
      conn |> assign(:current_scope, scope) |> assign(:mobile_session_id, id)
    else
      _ -> conn |> put_status(:unauthorized) |> json(%{error: "device_unauthorized"}) |> halt()
    end
  end
end
