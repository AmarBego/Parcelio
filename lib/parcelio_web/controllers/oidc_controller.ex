defmodule ParcelioWeb.OIDCController do
  use ParcelioWeb, :controller

  import Phoenix.Component, only: [to_form: 2]

  alias Parcelio.Accounts
  alias Parcelio.Accounts.{OIDC, User}
  alias ParcelioWeb.{Endpoint, HouseholdRateLimit, UserAuth}

  def settings(conn, _), do: settings_form(conn, OIDC.change_settings(OIDC.settings()))

  def configure(conn, %{"oidc" => attrs} = params) when is_map(attrs) do
    scope = conn.assigns.current_scope

    case confirm_password(conn, attrs["password"]) do
      :ok ->
        case params["intent"] do
          "test" ->
            {kind, message} =
              case OIDC.check_connection(attrs["issuer"]) do
                :ok ->
                  {:info,
                   "Discovery and signing keys verified. A sign-in tests the client credentials."}

                _ ->
                  {:error, "Couldn’t verify discovery and signing keys for this issuer."}
              end

            conn
            |> put_flash(kind, message)
            |> settings_form(OIDC.change_settings(OIDC.settings(), attrs))

          "save" ->
            save(
              conn,
              OIDC.save_settings(
                scope,
                attrs,
                attrs["client_secret"] || "",
                get_session(conn, :user_token)
              ),
              attrs
            )

          _ ->
            send_resp(conn, :bad_request, "Choose a settings action.")
        end

      :error ->
        conn
        |> put_flash(:error, "Confirm your local Parcelio password to continue.")
        |> settings_form(OIDC.change_settings(OIDC.settings(), attrs))
    end
  end

  def configure(conn, _), do: send_resp(conn, :bad_request, "Invalid sign-in settings.")

  def start(%{assigns: %{current_scope: nil}} = conn, _params) do
    if HouseholdRateLimit.allow?({:oidc_login, conn.remote_ip}),
      do: begin_attempt(conn, :login),
      else: send_resp(conn, :too_many_requests, "Try again in a minute.")
  end

  def start(conn, params) do
    user = conn.assigns.current_scope.user

    if Parcelio.Accounts.SignInPolicy.protected?(user.email) do
      target =
        case params do
          %{"challenge" => challenge, "state" => state} ->
            if Parcelio.Accounts.MobileDevices.valid_nonce?(challenge) and
                 Parcelio.Accounts.MobileDevices.valid_nonce?(state),
               do: ~p"/mobile/authorize?#{%{challenge: challenge, state: state}}",
               else: ~p"/"

          %{"confirm" => "household"} ->
            ~p"/settings/household"

          _ ->
            ~p"/settings/account"
        end

      conn |> put_session(:user_return_to, target) |> begin_attempt({:reauth, user.id})
    else
      redirect(conn, to: ~p"/")
    end
  end

  def recovery(conn, _params) do
    case recovery_account(conn) do
      {:ok, _user, config, _token} ->
        render(conn, :recovery,
          page_title: "Reconnect external sign-in",
          provider_label: config.label,
          form: to_form(%{}, as: :recovery)
        )

      :error ->
        invalid_recovery(conn)
    end
  end

  def start_recovery(conn, _params) do
    case recovery_account(conn) do
      {:ok, user, _config, token} -> begin_attempt(conn, {:recover, user.id}, token)
      :error -> invalid_recovery(conn)
    end
  end

  def link(conn, %{"identity" => %{"password" => password}}) do
    scope = conn.assigns.current_scope

    if confirm_password(conn, password) == :ok and is_nil(OIDC.identity(scope)) do
      begin_attempt(conn, {:link, scope.user.id})
    else
      failure(
        conn,
        {:link, scope.user.id},
        "Confirm your local password and check for an existing link."
      )
    end
  end

  def link(conn, _), do: send_resp(conn, :bad_request, "Confirm your local password.")

  def unlink(conn, %{"identity" => %{"password" => password}}) do
    scope = conn.assigns.current_scope

    with :ok <- confirm_password(conn, password),
         {:ok, {_user, tokens}} <- OIDC.unlink(scope, get_session(conn, :user_token)) do
      UserAuth.disconnect_sessions(tokens)

      conn
      |> delete_session(:oidc_browser)
      |> UserAuth.log_out_user()
      |> put_flash(:info, "External sign-in disconnected. Sign in again to continue.")
    else
      {:error, :required_identity} ->
        failure(
          conn,
          {:link, scope.user.id},
          "This account requires external sign-in. Change the host policy before disconnecting it."
        )

      _ ->
        failure(
          conn,
          {:link, scope.user.id},
          "Couldn’t disconnect external sign-in. Check your local password."
        )
    end
  end

  def unlink(conn, _), do: send_resp(conn, :bad_request, "Confirm your local password.")

  def callback(conn, params) do
    attempt = OIDC.Attempts.take(get_session(conn, :oidc_browser), params["state"])
    scope = conn.assigns.current_scope
    session = callback_session(conn, attempt)

    with %{mode: mode} <- attempt,
         true <- appropriate_session?(scope, attempt, session),
         %OIDC.Settings{} = config <- OIDC.enabled_settings(),
         {:ok, subject, authenticated_at, acr} <-
           OIDC.finish_login(config, attempt, callback_url(), params) do
      complete(conn, config, mode, subject, {authenticated_at, acr}, attempt[:link_session])
    else
      _ ->
        failure(
          conn,
          attempt && attempt.mode,
          "Couldn’t complete external sign-in. Start a new sign-in to try again."
        )
    end
  end

  defp appropriate_session?(nil, %{mode: :login}, _), do: true

  defp appropriate_session?(nil, %{mode: {:recover, _}, link_session: token}, token)
       when is_binary(token),
       do: true

  defp appropriate_session?(%{user: %{id: id}}, %{mode: {mode, id}, link_session: token}, token)
       when mode in [:link, :reauth] and is_binary(token),
       do: true

  defp appropriate_session?(_, _, _), do: false

  defp begin_attempt(conn, mode) do
    begin_attempt(conn, mode, get_session(conn, :user_token))
  end

  defp begin_attempt(conn, mode, session) do
    browser =
      get_session(conn, :oidc_browser) ||
        Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    with %OIDC.Settings{} = config <- OIDC.enabled_settings(),
         {:ok, url, attempt} <- OIDC.begin_login(config, callback_url(), mode),
         :ok <-
           OIDC.Attempts.put(
             browser,
             conn.remote_ip,
             Map.put(attempt, :link_session, session)
           ) do
      conn
      |> put_session(:oidc_browser, browser)
      |> redirect(external: url)
    else
      _ ->
        failure(
          conn,
          mode,
          "External sign-in is unavailable. Try again or contact your Parcelio administrator."
        )
    end
  end

  defp complete(conn, config, mode, subject, {authenticated_at, acr}, _session)
       when mode == :login or elem(mode, 0) == :reauth do
    case OIDC.account_for(config, subject) do
      %User{id: id} = user when mode == :login or mode == {:reauth, id} ->
        if Parcelio.Accounts.SignInPolicy.allowed?(user.email, "oidc", acr) do
          UserAuth.log_in_user(
            conn,
            %{user | authenticated_at: authenticated_at, auth_acr: acr},
            %{},
            {:oidc, config, subject}
          )
        else
          failure(
            conn,
            :login,
            "Your sign-in did not meet the account’s identity-provider policy."
          )
        end

      _ ->
        failure(
          conn,
          :login,
          "This identity isn’t linked to an active Parcelio account. Check which provider account you selected."
        )
    end
  end

  defp complete(
         conn,
         config,
         {:recover, id},
         subject,
         {authenticated_at, acr},
         recovery
       ) do
    case OIDC.recover(config, subject, recovery, acr) do
      {:ok, user} ->
        conn
        |> delete_session(:oidc_recovery)
        |> UserAuth.log_in_user(
          %{user | authenticated_at: authenticated_at, auth_acr: acr},
          %{},
          {:oidc, config, subject}
        )

      _ ->
        failure(
          conn,
          {:recover, id},
          "Couldn’t reconnect this identity. Start a new recovery if the link expired."
        )
    end
  end

  defp complete(conn, config, {:link, _} = mode, subject, _authenticated_at, session) do
    case OIDC.link(conn.assigns.current_scope, config, subject, session) do
      {:ok, _} ->
        conn
        |> put_flash(:info, "External sign-in linked.")
        |> redirect(to: ~p"/settings/account")

      _ ->
        failure(
          conn,
          mode,
          "Couldn’t link this identity. It may already be linked to a Parcelio account."
        )
    end
  end

  defp confirm_password(conn, password)
       when is_binary(password) and byte_size(password) in 1..1_024 do
    %{id: id, email: email} = conn.assigns.current_scope.user

    with true <- Parcelio.Accounts.SignInPolicy.fresh_for_changes?(conn.assigns.current_scope),
         true <- HouseholdRateLimit.allow?({:oidc_password, id}),
         %User{id: ^id} <- Accounts.get_user_by_email_and_password(email, password) do
      :ok
    else
      _ -> :error
    end
  end

  defp confirm_password(_, _), do: :error

  defp failure(conn, {:link, _}, message) do
    Parcelio.SecurityEvents.record(:oidc_link, :failure, conn.assigns[:current_scope])

    conn |> put_flash(:error, message) |> redirect(to: ~p"/settings/account")
  end

  defp failure(conn, {:recover, _}, message) do
    Parcelio.SecurityEvents.record(:oidc_link, :failure)
    conn |> put_flash(:error, message) |> redirect(to: ~p"/auth/oidc/recovery")
  end

  defp failure(conn, _, message) do
    Parcelio.SecurityEvents.record(:oidc_login, :failure)
    conn |> put_flash(:error, message) |> redirect(to: ~p"/users/log-in")
  end

  defp callback_url, do: Endpoint.url() <> ~p"/auth/oidc/callback"

  defp callback_session(conn, %{mode: {:recover, _}}), do: get_session(conn, :oidc_recovery)
  defp callback_session(conn, _), do: get_session(conn, :user_token)

  defp recovery_account(conn) do
    token = get_session(conn, :oidc_recovery)

    with %User{} = user <- OIDC.recovery_user(token),
         true <- Parcelio.Accounts.SignInPolicy.protected?(user.email),
         %OIDC.Settings{} = config <- OIDC.enabled_settings() do
      {:ok, user, config, token}
    else
      _ -> :error
    end
  end

  defp invalid_recovery(conn) do
    conn
    |> delete_session(:oidc_recovery)
    |> put_flash(:error, "This protected recovery has expired. Ask for a new recovery link.")
    |> redirect(to: ~p"/users/log-in")
  end

  defp save(conn, {:ok, _}, _) do
    conn
    |> put_flash(:info, "Single sign-on settings saved.")
    |> redirect(to: ~p"/settings/account/single-sign-on")
  end

  defp save(conn, {:error, %Ecto.Changeset{} = changeset}, _), do: settings_form(conn, changeset)

  defp save(conn, {:error, reason}, attrs) do
    message =
      case reason do
        :secret_required -> "Enter the client secret for this issuer and client ID."
        :secret_unavailable -> "Couldn’t encrypt the client secret."
        _ -> "Couldn’t save single sign-on settings."
      end

    conn
    |> put_flash(:error, message)
    |> settings_form(OIDC.change_settings(OIDC.settings(), attrs))
  end

  defp settings_form(conn, changeset) do
    render(conn, :settings,
      page_title: "Single sign-on",
      form: to_form(changeset, as: :oidc),
      callback_url: callback_url(),
      secret_saved?: is_binary(changeset.data.secret_ciphertext)
    )
  end
end
