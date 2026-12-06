defmodule ParcelioWeb.AccessController do
  use ParcelioWeb, :controller
  alias Parcelio.Accounts.{Access, SignInPolicy}
  alias ParcelioWeb.{AuthAdmission, UserAuth}

  def maybe_login(
        %{method: "GET", path_info: ["users", "log-in"], assigns: %{current_scope: nil}} = conn,
        _
      ) do
    with [_assertion] <- get_req_header(conn, "cf-access-jwt-assertion"),
         false <- get_session(conn, :skip_access_login) == true,
         {_, _} <- Access.configuration(),
         {:ok, ref} <- AuthAdmission.checkout(:provider, conn.remote_ip, nil) do
      try do
        login(conn, :automatic)
      after
        AuthAdmission.release(ref)
      end
    else
      _ -> conn
    end
  end

  def maybe_login(conn, _), do: conn

  def login(conn, _params) when not is_nil(conn.assigns.current_scope),
    do: redirect(conn, to: ~p"/")

  def login(conn, mode) do
    with {:ok, identity} <- Access.verify(get_req_header(conn, "cf-access-jwt-assertion")),
         %{} = user <- Access.linked_user(identity),
         false <- SignInPolicy.protected?(user.email) do
      # Access may have renewed its application token without a fresh user interaction.
      conn
      |> UserAuth.log_in_user(
        %{user | authenticated_at: DateTime.from_unix!(0)},
        %{},
        {:access, identity}
      )
      |> halt()
    else
      _ when mode == :automatic ->
        conn

      _ ->
        conn
        |> put_flash(:error, "Sign in to Parcelio to link your Cloudflare account.")
        |> redirect(to: ~p"/users/log-in")
    end
  end

  def link(conn, %{"identity" => %{"password" => password}}) do
    with {:ok, identity} <- Access.verify(get_req_header(conn, "cf-access-jwt-assertion")),
         {:ok, _} <-
           Access.change_link(
             conn.assigns.current_scope,
             get_session(conn, :user_token),
             password,
             identity
           ) do
      result(conn, :info, "Cloudflare sign-in linked.")
    else
      _ ->
        result(
          conn,
          :error,
          "Could not link this identity. Confirm your password and open Parcelio through Access."
        )
    end
  end

  def link(conn, _), do: result(conn, :error, "Enter your Parcelio password.")

  def unlink(conn, %{"identity" => %{"password" => password}}) do
    case Access.change_link(
           conn.assigns.current_scope,
           get_session(conn, :user_token),
           password,
           nil
         ) do
      {:ok, {_user, tokens}} ->
        UserAuth.disconnect_sessions(tokens)

        conn
        |> UserAuth.log_out_user()
        |> put_flash(:info, "Cloudflare sign-in disconnected. Sign in again to continue.")

      _ ->
        result(conn, :error, "Confirm your password to disconnect.")
    end
  end

  def unlink(conn, _), do: result(conn, :error, "Enter your Parcelio password.")

  defp result(conn, kind, message),
    do: conn |> put_flash(kind, message) |> redirect(to: ~p"/settings/account")
end
