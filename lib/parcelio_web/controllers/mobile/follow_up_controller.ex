defmodule ParcelioWeb.Mobile.FollowUpController do
  use ParcelioWeb, :controller
  alias Parcelio.Tracking.{FollowUps, Parcel}

  def index(conn, _) do
    scope = conn.assigns.current_scope
    json(conn, %{entries: FollowUps.list(scope), members: FollowUps.members(scope)})
  end

  def update(conn, %{"operation" => operation, "work" => attrs}) when is_map(attrs) do
    case FollowUps.perform(conn.assigns.current_scope, operation, attrs) do
      {:ok, %Parcel{id: id}} -> json(conn, %{parcel_id: id})
      {:ok, _} -> json(conn, %{})
      _ -> failure(conn)
    end
  end

  def update(conn, _), do: failure(conn)

  defp failure(conn),
    do: conn |> put_status(:unprocessable_content) |> json(%{error: "invalid_follow_up"})
end
