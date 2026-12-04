defmodule ParcelioWeb.Mobile.ReturnReceiptController do
  use ParcelioWeb, :controller
  alias Parcelio.Tracking.ReturnReceipts

  def index(conn, _),
    do: json(conn, %{returns: ReturnReceipts.choices(conn.assigns.current_scope)})

  def show(conn, %{"id" => id}) do
    case ReturnReceipts.read(conn.assigns.current_scope, id) do
      nil -> failure(conn, :not_found)
      jpeg -> json(conn, %{image: Base.encode64(jpeg)})
    end
  end

  def update(conn, %{"id" => id, "image" => image, "date" => date}) do
    case ReturnReceipts.save(conn.assigns.current_scope, id, image, date) do
      {:ok, _} -> send_resp(conn, :no_content, "")
      {:error, :unavailable} -> failure(conn, :not_found)
      _ -> failure(conn, :unprocessable_content)
    end
  end

  def update(conn, _), do: failure(conn, :unprocessable_content)

  defp failure(conn, status),
    do: conn |> put_status(status) |> json(%{error: "receipt_unavailable"})
end
