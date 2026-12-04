defmodule ParcelioWeb.ReturnReceiptController do
  use ParcelioWeb, :controller
  alias Parcelio.Tracking.ReturnReceipts

  def show(conn, %{"id" => id}) do
    case ReturnReceipts.read(conn.assigns.current_scope, id) do
      nil ->
        send_resp(conn, :not_found, "")

      image ->
        conn
        |> put_resp_header("content-security-policy", "default-src 'none'; sandbox")
        |> put_resp_header("x-content-type-options", "nosniff")
        |> send_download({:binary, image},
          filename: "drop-off-receipt.jpg",
          content_type: "image/jpeg"
        )
    end
  end
end
