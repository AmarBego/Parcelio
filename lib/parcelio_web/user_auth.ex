defmodule ParcelioWeb.UserAuth do
  use ParcelioWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  alias Parcelio.Accounts
  alias Parcelio.Accounts.Scope

  # Make the remember me cookie valid for 14 days. This should match
  # the session validity setting in UserToken.
  @max_cookie_age_in_days 14
  @remember_me_cookie "_parcelio_web_user_remember_me"
  @remember_me_options [
    sign: true,
    max_age: @max_cookie_age_in_days * 24 * 60 * 60,
    same_site: "Lax",
    secure: Application.compile_env(:parcelio, :secure_cookies, false)
  ]

  # How old the session token should be before a new one is issued. When a request is made
  # with a session token older than this value, then a new session token will be created
  # and the session and remember-me cookies (if set) will be updated with the new token.
  # Lowering this value will result in more tokens being created by active users. Increasing
  # it will result in less time before a session token expires for a user to get issued a new
  # token. This can be set to a value greater than `@max_cookie_age_in_days` to disable
  # the reissuing of tokens completely.
  @session_reissue_age_in_days 7

  @doc """
  Logs the user in.

  Redirects to the session's `:user_return_to` path
  or falls back to the `signed_in_path/1`.
  """
  def log_in_user(conn, user, params \\ %{}, mode \\ :login) do
    user_return_to = get_session(conn, :user_return_to)

    case create_or_extend_session(conn, user, params, mode) do
      {:ok, logged_in} ->
        logged_in
        |> delete_session(:user_return_to)
        |> redirect(to: user_return_to || signed_in_path(conn))

      :error ->
        Parcelio.SecurityEvents.record(:session_issue, :denied)

        conn
        |> renew_session(nil)
        |> delete_resp_cookie(@remember_me_cookie, @remember_me_options)
        |> put_flash(:error, "Sign in again to continue.")
        |> redirect(to: ~p"/users/log-in")
    end
  end

  @doc """
  Logs the user out.

  It clears all session data for safety. See renew_session.
  """
  def log_out_user(conn) do
    Parcelio.SecurityEvents.record(:browser_logout, :success, conn.assigns[:current_scope])
    conn = reset_user_session(conn)

    conn
    |> put_session(:skip_access_login, true)
    |> redirect(to: ~p"/users/log-in")
  end

  @doc "Revokes the current browser family and clears its authentication cookies without redirecting."
  def reset_user_session(conn) do
    conn = fetch_cookies(conn, signed: [@remember_me_cookie])

    [get_session(conn, :user_token), conn.cookies[@remember_me_cookie]]
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
    |> Enum.each(fn token -> disconnect_sessions(Accounts.delete_user_session_token(token)) end)

    if live_socket_id = get_session(conn, :live_socket_id) do
      ParcelioWeb.Endpoint.broadcast(live_socket_id, "disconnect", %{})
    end

    conn
    |> renew_session(nil)
    |> delete_resp_cookie(@remember_me_cookie, @remember_me_options)
  end

  @doc """
  Authenticates the user by looking into the session and remember me token.

  Will reissue the session token if it is older than the configured age.
  """
  def fetch_current_scope_for_user(conn, _opts) do
    with {token, conn} <- ensure_user_token(conn),
         {user, token_inserted_at} <- Accounts.get_user_by_session_token(token) do
      conn
      |> assign(:current_scope, Scope.for_user(user))
      |> maybe_reissue_user_session_token(user, token_inserted_at)
    else
      nil -> assign(conn, :current_scope, Scope.for_user(nil))
    end
  end

  defp ensure_user_token(conn) do
    if token = get_session(conn, :user_token) do
      {token, conn}
    else
      conn = fetch_cookies(conn, signed: [@remember_me_cookie])

      if token = conn.cookies[@remember_me_cookie] do
        {token, conn |> put_token_in_session(token) |> put_session(:user_remember_me, true)}
      else
        nil
      end
    end
  end

  # Reissue the session token if it is older than the configured reissue age.
  defp maybe_reissue_user_session_token(conn, user, token_inserted_at) do
    token_age = DateTime.diff(DateTime.utc_now(:second), token_inserted_at, :day)

    if token_age >= @session_reissue_age_in_days do
      case create_or_extend_session(conn, user, %{}, :renew) do
        {:ok, renewed} -> renewed
        :error -> assign(conn, :current_scope, nil)
      end
    else
      conn
    end
  end

  # This function is the one responsible for creating session tokens
  # and storing them safely in the session and cookies. It may be called
  # either when logging in, during sudo mode, or to renew a session which
  # will soon expire.
  #
  # When the session is created, rather than extended, the renew_session
  # function will clear the session to avoid fixation attacks. See the
  # renew_session function to customize this behaviour.
  defp create_or_extend_session(conn, user, params, mode) do
    previous =
      if match?(%{user: %{id: id}} when id == user.id, conn.assigns[:current_scope]),
        do: get_session(conn, :user_token)

    if token = Accounts.generate_user_session_token(user, previous, mode) do
      if mode != :renew do
        method =
          case mode do
            {:access, _} -> :access_login
            {:oidc, _, _} -> :oidc_login
            _ -> :local_login
          end

        Parcelio.SecurityEvents.record(method, :success, user.id)
      end

      if previous, do: disconnect_sessions([%{token: previous}])

      remember_me =
        params["remember_me"] == "true" or
          (mode == :renew and get_session(conn, :user_remember_me) == true)

      if is_nil(previous) and get_session(conn, :user_token) do
        disconnect_sessions(Accounts.delete_user_session_token(get_session(conn, :user_token)))
      end

      renewed =
        conn
        |> renew_session(user)
        |> put_token_in_session(token)
        |> maybe_write_remember_me_cookie(token, remember_me)

      {:ok, renewed}
    else
      :error
    end
  end

  # Do not renew session if the user is already logged in
  # to prevent CSRF errors or data being lost in tabs that are still open
  defp renew_session(conn, user) when conn.assigns.current_scope.user.id == user.id do
    conn
  end

  # This function renews the session ID and erases the whole
  # session to avoid fixation attacks. If there is any data
  # in the session you may want to preserve after log in/log out,
  # you must explicitly fetch the session data before clearing
  # and then immediately set it after clearing, for example:
  #
  #     defp renew_session(conn, _user) do
  #       delete_csrf_token()
  #       preferred_locale = get_session(conn, :preferred_locale)
  #
  #       conn
  #       |> configure_session(renew: true)
  #       |> clear_session()
  #       |> put_session(:preferred_locale, preferred_locale)
  #     end
  #
  defp renew_session(conn, _user) do
    delete_csrf_token()

    conn
    |> configure_session(renew: true)
    |> clear_session()
  end

  defp maybe_write_remember_me_cookie(conn, _token, false) do
    conn
    |> delete_session(:user_remember_me)
    |> delete_resp_cookie(@remember_me_cookie, @remember_me_options)
  end

  defp maybe_write_remember_me_cookie(conn, token, true) do
    conn
    |> put_session(:user_remember_me, true)
    |> put_resp_cookie(@remember_me_cookie, token, @remember_me_options)
  end

  defp put_token_in_session(conn, token) do
    conn
    |> put_session(:user_token, token)
    |> put_session(:live_socket_id, user_session_topic(token))
  end

  @doc """
  Disconnects existing sockets for the given tokens.
  """
  def disconnect_sessions(tokens) do
    Enum.each(tokens, fn
      %{account_id: id} ->
        Phoenix.PubSub.broadcast(
          Parcelio.PubSub,
          "browser_account:#{id}",
          :browser_credentials_changed
        )

      %{token: token} ->
        ParcelioWeb.Endpoint.broadcast(user_session_topic(token), "disconnect", %{})
    end)
  end

  defp user_session_topic(token), do: "users_sessions:#{Base.url_encode64(token)}"

  @doc """
  Handles mounting and authenticating the current_scope in LiveViews.

  ## `on_mount` arguments

    * `:mount_current_scope` - Assigns current_scope
      to socket assigns based on user_token, or nil if
      there's no user_token or no matching user.

    * `:require_authenticated` - Authenticates the user from the session,
      and assigns the current_scope to socket assigns based
      on user_token.
      Redirects to login page if there's no logged user.

  ## Examples

  Use the `on_mount` lifecycle macro in LiveViews to mount or authenticate
  the `current_scope`:

      defmodule ParcelioWeb.PageLive do
        use ParcelioWeb, :live_view

        on_mount {ParcelioWeb.UserAuth, :mount_current_scope}
        ...
      end

  Or use the `live_session` of your router to invoke the on_mount callback:

      live_session :authenticated, on_mount: [{ParcelioWeb.UserAuth, :require_authenticated}] do
        live "/profile", ProfileLive, :index
      end
  """
  def on_mount(:mount_current_scope, _params, session, socket) do
    {:cont, mount_current_scope(socket, session)}
  end

  def on_mount(:require_authenticated, _params, session, socket) do
    socket = mount_current_scope(socket, session)

    if socket.assigns.current_scope && socket.assigns.current_scope.user do
      {:cont, revalidate_live_session(socket, session["user_token"])}
    else
      socket =
        socket
        |> Phoenix.LiveView.put_flash(:error, "You must log in to access this page.")
        |> Phoenix.LiveView.redirect(to: ~p"/users/log-in")

      {:halt, socket}
    end
  end

  defp revalidate_live_session(socket, token) do
    if Phoenix.LiveView.connected?(socket) do
      Phoenix.PubSub.subscribe(
        Parcelio.PubSub,
        "browser_account:#{socket.assigns.current_scope.user.id}"
      )

      Process.send_after(self(), :check_account_session, 15_000)

      socket
      |> Phoenix.LiveView.attach_hook(:account_session, :handle_event, fn _event,
                                                                          _params,
                                                                          socket ->
        validate_live_session(socket, token)
      end)
      |> Phoenix.LiveView.attach_hook(:account_params, :handle_params, fn _params, _uri, socket ->
        validate_live_session(socket, token)
      end)
      |> Phoenix.LiveView.attach_hook(:account_expiration, :handle_info, fn
        :browser_credentials_changed, socket ->
          {_, checked} = validate_live_session(socket, token)
          {:halt, checked}

        :check_account_session, socket ->
          case validate_live_session(socket, token) do
            {:cont, socket} ->
              Process.send_after(self(), :check_account_session, 15_000)
              {:halt, socket}

            halted ->
              halted
          end

        _message, socket ->
          validate_live_session(socket, token)
      end)
    else
      socket
    end
  end

  defp validate_live_session(socket, token) do
    case Accounts.get_user_by_session_token(token) do
      {user, _issued_at} ->
        {:cont, Phoenix.Component.assign(socket, :current_scope, Scope.for_user(user))}

      nil ->
        {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/users/log-in")}
    end
  end

  defp mount_current_scope(socket, session) do
    Phoenix.Component.assign_new(socket, :current_scope, fn ->
      {user, _} =
        if user_token = session["user_token"] do
          Accounts.get_user_by_session_token(user_token)
        end || {nil, nil}

      Scope.for_user(user)
    end)
  end

  @doc "Returns the path to redirect to after log in."
  def signed_in_path(_), do: ~p"/"

  @doc """
  Plug for routes that require the user to be authenticated.
  """
  def require_authenticated_user(conn, _opts) do
    if conn.assigns.current_scope && conn.assigns.current_scope.user do
      conn
    else
      conn
      |> put_flash(:error, "You must log in to access this page.")
      |> maybe_store_return_to()
      |> redirect(to: ~p"/users/log-in")
      |> halt()
    end
  end

  def require_administrator(conn, _opts) do
    if Accounts.administrator?(conn.assigns.current_scope) do
      conn
    else
      conn |> send_resp(403, "This setting is managed by a household administrator.") |> halt()
    end
  end

  defp maybe_store_return_to(%{private: %{store_return_to: false}} = conn), do: conn

  defp maybe_store_return_to(%{method: "GET"} = conn) do
    path = current_path(conn, %{})

    target =
      cond do
        byte_size(path) > 512 or String.starts_with?(path, "//") or String.contains?(path, "\\") ->
          "/"

        path == "/mobile/authorize" ->
          params = fetch_query_params(conn).query_params

          if Enum.all?(
               ~w(challenge state),
               &Parcelio.Accounts.MobileDevices.valid_nonce?(params[&1])
             ) do
            current_path(conn, Map.take(params, ~w(challenge state)))
          else
            "/"
          end

        true ->
          path
      end

    put_session(conn, :user_return_to, target)
  end

  defp maybe_store_return_to(conn), do: conn
end
