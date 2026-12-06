defmodule ParcelioWeb.UserSessionController do
  use ParcelioWeb, :controller

  alias Parcelio.Accounts
  alias ParcelioWeb.UserAuth

  def create(conn, %{"confirm" => "household", "user" => %{"password" => password}} = params)
      when is_binary(password) do
    selection =
      with %{"member" => member, "action" => action} <- params,
           true <- is_binary(member) and byte_size(member) <= 19,
           {id, ""} when id > 0 <- Integer.parse(member),
           true <- is_binary(action) and byte_size(action) <= 20 do
        %{member: id, action: action}
      else
        _ -> %{}
      end

    target = ~p"/settings/household?#{selection}"

    with %{user: current} <- conn.assigns.current_scope,
         %{id: id} = user <- Accounts.get_user_by_email_and_password(current.email, password),
         true <- id == current.id do
      conn
      |> put_session(:user_return_to, target)
      |> UserAuth.log_in_user(user)
    else
      _ ->
        conn
        |> put_flash(:error, "The password is incorrect.")
        |> redirect(
          to: if(selection == %{}, do: ~p"/users/log-in?confirm=household", else: target)
        )
    end
  end

  def create(conn, %{"user" => %{"email" => email, "password" => password} = params})
      when is_binary(email) and is_binary(password) do
    case Accounts.get_user_by_email_and_password(email, password) do
      nil ->
        invalid_credentials(conn)

      user ->
        if Parcelio.Accounts.SignInPolicy.protected?(user.email),
          do: invalid_credentials(conn),
          else: UserAuth.log_in_user(conn, user, params)
    end
  end

  def create(conn, _params), do: invalid_credentials(conn)

  defp invalid_credentials(conn) do
    Parcelio.SecurityEvents.record(:local_login, :failure)

    conn
    |> put_flash(:error, "The email or password is incorrect.")
    |> redirect(to: ~p"/users/log-in")
  end

  def update_password(conn, %{"user" => %{"current_password" => current_password} = params}) do
    scope = conn.assigns.current_scope

    with true <- Parcelio.Accounts.SignInPolicy.fresh_for_changes?(scope),
         true <- Accounts.User.valid_password?(scope.user, current_password),
         {:ok, {user, tokens}} <-
           Accounts.update_user_password(scope, params, get_session(conn, :user_token)) do
      UserAuth.disconnect_sessions(tokens)

      if Parcelio.Accounts.SignInPolicy.protected?(user.email) do
        conn |> UserAuth.log_out_user()
      else
        conn
        |> put_session(:user_return_to, ~p"/settings/account")
        |> put_flash(:info, "Password updated.")
        |> delete_session(:user_token)
        |> assign(:current_scope, nil)
        |> UserAuth.log_in_user(%{user | authenticated_at: DateTime.utc_now(:second)})
      end
    else
      false ->
        conn
        |> put_flash(:error, "The current password is incorrect.")
        |> redirect(to: ~p"/settings/account/password")

      {:error, :stale} ->
        conn
        |> put_flash(:error, "Your account credentials changed. Sign in again.")
        |> redirect(to: ~p"/users/log-in")

      {:error, %Ecto.Changeset{} = changeset} ->
        message =
          changeset
          |> Ecto.Changeset.traverse_errors(&ParcelioWeb.CoreComponents.translate_error/1)
          |> Map.values()
          |> List.flatten()
          |> Enum.join(". ")

        conn
        |> put_flash(:error, "New password #{message}.")
        |> redirect(to: ~p"/settings/account/password")
    end
  end

  def delete(conn, _params), do: UserAuth.log_out_user(conn)
end
