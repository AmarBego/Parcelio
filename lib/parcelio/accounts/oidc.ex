defmodule Parcelio.Accounts.OIDC do
  @moduledoc "Optional household sign-in through one explicitly configured OpenID Connect issuer."

  import Ecto.Changeset
  import Ecto.Query

  alias Oidcc.{Authorization, ClientContext, ProviderConfiguration, Token}
  alias Parcelio.{Accounts, Repo}
  alias Parcelio.Accounts.{Scope, SignInPolicy, User, UserToken}
  alias Parcelio.Accounts.OIDC.{HTTP, Identity, ProviderCache, Settings}

  @request_opts %{request_opts: %{http_adapter: {HTTP, %{}}, timeout: 4_000}}
  @client_auth ["client_secret_basic", "client_secret_post"]
  @signing_algorithms ~w(RS256 RS384 RS512 ES256 ES384 ES512 PS256 PS384 PS512 EdDSA)
  @recovery_context "oidc_recovery"
  @recovery_minutes 10

  def settings, do: Repo.get(Settings, 1) || %Settings{id: 1}

  def enabled_settings do
    case settings() do
      %Settings{enabled: true} = config -> config
      _ -> nil
    end
  end

  def change_settings(config, attrs \\ %{}), do: Settings.changeset(config, attrs)

  def save_settings(scope, attrs, secret, session) do
    Repo.transact(
      fn ->
        case Accounts.user_for_security_change(scope, session) do
          %User{role: :administrator} ->
            persist_settings(attrs, secret)

          _ ->
            {:error, :forbidden}
        end
      end,
      mode: :immediate
    )
  end

  defp persist_settings(attrs, secret) do
    previous = settings()
    changeset = change_settings(previous, attrs)

    with {:ok, candidate} <- apply_action(changeset, :validate),
         {:ok, ciphertext} <- credential(candidate, previous, secret) do
      changeset
      |> put_change(:secret_ciphertext, ciphertext)
      |> put_change(:revision, nonce())
      |> Repo.insert_or_update()
    else
      {:error, %Ecto.Changeset{} = invalid} -> {:error, invalid}
      {:error, :secret_unavailable} -> {:error, :secret_unavailable}
      _ -> {:error, :secret_required}
    end
  end

  def check_connection(issuer) do
    issuer
    |> provider()
    |> case do
      {:ok, _, _, _} -> :ok
      {:error, _} = error -> error
    end
  end

  def begin_login(%Settings{} = config, callback, mode) do
    attempt = %{
      state: nonce(),
      nonce: nonce(),
      verifier: nonce(),
      revision: config.revision,
      started_at: System.system_time(:second),
      mode: mode
    }

    opts =
      authorization_options(attempt, callback)
      |> Map.merge(%{scopes: ["openid"], state: attempt.state})

    acr = Application.get_env(:parcelio, :oidc_required_acr, [])
    params = if acr == [], do: [], else: [{"acr_values", Enum.join(acr, " ")}]
    opts = Map.put(opts, :url_extension, [{"max_age", "0"}, {"prompt", "login"} | params])

    with true <- Settings.https_url?(callback),
         {:ok, ctx} <- context(config),
         {:ok, url} <- Authorization.create_redirect_url(ctx, opts) do
      {:ok, IO.iodata_to_binary(url), attempt}
    else
      _ -> {:error, :provider_unavailable}
    end
  end

  def finish_login(
        %Settings{} = config,
        attempt,
        callback,
        %{"state" => state, "code" => code} = params
      )
      when is_binary(state) and byte_size(state) == 43 and is_binary(code) and
             byte_size(code) in 1..4_096 do
    with true <- config.revision == attempt.revision,
         true <- (System.system_time(:second) - attempt.started_at) in 0..600,
         true <- Plug.Crypto.secure_compare(state, attempt.state),
         true <- Map.get(params, "iss", config.issuer) == config.issuer,
         false <- Map.has_key?(params, "error"),
         {:ok, ctx} <- context(config),
         true <- valid_response_issuer?(params, ctx.provider_configuration),
         opts =
           Map.put(authorization_options(attempt, callback), :preferred_auth_methods, [
             :client_secret_basic,
             :client_secret_post
           ]),
         {:ok, %Token{id: %Token.Id{claims: claims, token: signed}}} <-
           Token.retrieve(code, ctx, Map.put(opts, :refresh_jwks, refresh_keys(config))),
         true <- permitted_signing_key?(config, signed),
         %{"sub" => subject} <- claims,
         auth_time when is_integer(auth_time) <- claims["auth_time"],
         true <- auth_time >= attempt.started_at - 60 and auth_time <= System.system_time(:second),
         {:ok, authenticated_at} <- DateTime.from_unix(auth_time),
         true <- valid_subject?(subject),
         true <- authorized_party?(claims, config.client_id) do
      {:ok, subject, authenticated_at,
       if(is_binary(claims["acr"]) and byte_size(claims["acr"]) <= 512, do: claims["acr"])}
    else
      _ -> {:error, :invalid_sign_in}
    end
  end

  def finish_login(_, _, _, _), do: {:error, :invalid_sign_in}

  def account_for(%Settings{} = config, subject) do
    if current?(config) do
      with %Identity{user_id: id} <-
             Repo.get_by(Identity, issuer: config.issuer, subject: subject) do
        Repo.get_by(User, id: id, status: :active)
      end
    end
  end

  def identity(%Scope{user: %User{id: id}}), do: Repo.get_by(Identity, user_id: id)

  def linked_user?(id, config, subject) do
    current?(config) and
      Repo.get_by(Identity, user_id: id, issuer: config.issuer, subject: subject) != nil
  end

  def link(scope, %Settings{} = config, subject, session) when is_binary(session) do
    Repo.transact(
      fn ->
        with true <- current?(config) and valid_subject?(subject),
             %User{id: id} <- Accounts.user_for_security_change(scope, session) do
          %Identity{user_id: id, issuer: config.issuer, subject: subject}
          |> change()
          |> unique_constraint([:issuer, :subject])
          |> unique_constraint(:user_id)
          |> Repo.insert()
        else
          _ -> {:error, :invalid_sign_in}
        end
      end,
      mode: :immediate
    )
  end

  def link(_, _, _, _), do: {:error, :invalid_sign_in}

  def unlink(scope, session) do
    Repo.transact(
      fn ->
        with %User{} = user <- Accounts.user_for_security_change(scope, session),
             false <- SignInPolicy.protected?(user.email),
             %Identity{} = identity <- identity(scope) do
          with {:ok, _} <- Repo.delete(identity) do
            {:ok, {user, Accounts.revoke_credentials(user.id)}}
          end
        else
          true -> {:error, :required_identity}
          _ -> {:error, :not_linked}
        end
      end,
      mode: :immediate
    )
  end

  def issue_recovery(%User{id: id}) do
    token = nonce()

    Repo.insert!(%UserToken{
      user_id: id,
      context: @recovery_context,
      token: recovery_digest(token)
    })

    token
  end

  def recovery_user(token) when is_binary(token) and byte_size(token) == 43 do
    Repo.one(
      from credential in recovery_query(token),
        join: user in assoc(credential, :user),
        where: user.status == :active,
        select: user
    )
  end

  def recovery_user(_), do: nil

  def recover(%Settings{} = config, subject, token, acr)
      when is_binary(token) and byte_size(token) == 43 do
    Repo.transact(
      fn ->
        with true <- current?(config) and valid_subject?(subject),
             %User{} = user <- recovery_user(token),
             true <- SignInPolicy.protected?(user.email),
             true <- SignInPolicy.allowed?(user.email, "oidc", acr),
             {1, _} <- Repo.delete_all(recovery_query(token)) do
          Repo.delete_all(from identity in Identity, where: identity.user_id == ^user.id)

          changeset =
            %Identity{user_id: user.id, issuer: config.issuer, subject: subject}
            |> change()
            |> unique_constraint([:issuer, :subject])
            |> unique_constraint(:user_id)

          case Repo.insert(changeset) do
            {:ok, _identity} -> {:ok, user}
            {:error, _} = error -> error
          end
        else
          _ -> {:error, :invalid_recovery}
        end
      end,
      mode: :immediate
    )
  end

  def recover(_, _, _, _), do: {:error, :invalid_recovery}

  defp current?(config),
    do: match?(%Settings{revision: rev} when rev == config.revision, enabled_settings())

  defp credential(candidate, _previous, secret)
       when is_binary(secret) and byte_size(secret) in 1..2_048,
       do: Settings.seal(candidate, secret)

  defp credential(
         %{issuer: issuer, client_id: id},
         %{issuer: issuer, client_id: id, secret_ciphertext: cipher},
         ""
       )
       when is_binary(cipher), do: {:ok, cipher}

  defp credential(_, _, _), do: {:error, :secret_required}

  defp context(config) do
    with {:ok, secret} <- Settings.open(config),
         {:ok, provider, jwks} <- cached_provider(config) do
      {:ok, ClientContext.from_manual(provider, jwks, config.client_id, secret)}
    end
  end

  defp cached_provider(config, refresh \\ false) do
    ProviderCache.fetch(
      {config.issuer, config.revision},
      fn -> provider(config.issuer) end,
      refresh
    )
  end

  defp refresh_keys(config) do
    fn _keys, _kid ->
      case cached_provider(config, true) do
        {:ok, _, keys} -> {:ok, JOSE.JWK.to_record(keys)}
        error -> error
      end
    end
  end

  defp provider(issuer) do
    with true <- Settings.https_url?(issuer) and is_nil(URI.parse(issuer).query),
         {:ok, {%{issuer: ^issuer} = provider, configuration_ttl}} <-
           ProviderConfiguration.load_configuration(issuer, @request_opts),
         true <-
           Enum.all?(
             [provider.authorization_endpoint, provider.token_endpoint, provider.jwks_uri],
             &Settings.https_url?/1
           ),
         true <-
           !provider.require_pushed_authorization_requests and
             !provider.require_signed_request_object,
         true <-
           "code" in provider.response_types_supported and
             "authorization_code" in provider.grant_types_supported and
             "query" in provider.response_modes_supported and
             "openid" in provider.scopes_supported,
         true <-
           is_list(provider.code_challenge_methods_supported) and
             "S256" in provider.code_challenge_methods_supported,
         true <- Enum.any?(@client_auth, &(&1 in provider.token_endpoint_auth_methods_supported)),
         [_ | _] = algorithms <-
           Enum.filter(
             provider.id_token_signing_alg_values_supported,
             &(&1 in @signing_algorithms)
           ),
         {:ok, {_, keys_ttl, %{"keys" => key_set}}} <-
           ProviderConfiguration.load_jwks_raw(provider.jwks_uri, @request_opts),
         true <- is_list(key_set),
         [_ | _] = signing_keys <-
           Enum.filter(
             key_set,
             &(signing_key?(&1) and (not Map.has_key?(&1, "alg") or &1["alg"] in algorithms))
           ) do
      keys = JOSE.JWK.from_map(%{"keys" => signing_keys})

      {:ok, %{provider | id_token_signing_alg_values_supported: algorithms}, keys,
       min(configuration_ttl, keys_ttl)}
    else
      _ -> {:error, :provider_unavailable}
    end
  end

  # JOSE verifies the signature. Bind its protected algorithm and key ID to the same
  # published verification key, including the key set obtained after provider rotation.
  defp permitted_signing_key?(config, signed) do
    with {:ok, _, jwks} <- cached_provider(config),
         {_, %{"keys" => keys}} <- JOSE.JWK.to_map(jwks),
         {_, %{"alg" => alg} = header} <- signed |> JOSE.JWT.peek_protected() |> JOSE.JWS.to_map(),
         true <- alg in @signing_algorithms do
      Enum.any?(keys, fn key ->
        (not Map.has_key?(header, "kid") or
           (is_binary(header["kid"]) and header["kid"] == key["kid"])) and
          Map.get(key, "alg", alg) == alg and verifies?(key, alg, signed)
      end)
    else
      _ -> false
    end
  end

  defp verifies?(key, alg, signed) do
    match?({true, _, _}, JOSE.JWT.verify_strict(JOSE.JWK.from_map(key), [alg], signed))
  rescue
    _ -> false
  end

  defp signing_key?(%{"kty" => kind} = key) when kind in ["RSA", "EC", "OKP"] do
    Map.get(key, "use", "sig") == "sig" and
      case Map.get(key, "key_ops", ["verify"]) do
        ops when is_list(ops) -> "verify" in ops
        _ -> false
      end
  end

  defp signing_key?(_), do: false

  defp authorization_options(attempt, callback) do
    Map.merge(@request_opts, %{
      redirect_uri: callback,
      nonce: attempt.nonce,
      pkce_verifier: attempt.verifier,
      trusted_audiences: [],
      require_pkce: true
    })
  end

  defp valid_response_issuer?(params, %{
         authorization_response_iss_parameter_supported: true,
         issuer: issuer
       }),
       do: params["iss"] == issuer

  defp valid_response_issuer?(_, _), do: true

  defp valid_subject?(subject),
    do:
      is_binary(subject) and byte_size(subject) in 1..255 and
        Regex.match?(~r/\A[\x21-\x7e]+\z/, subject)

  defp authorized_party?(%{"aud" => [_, _ | _]} = claims, client_id),
    do: claims["azp"] == client_id

  defp authorized_party?(claims, client_id), do: Map.get(claims, "azp", client_id) == client_id

  defp recovery_query(token) do
    from credential in UserToken,
      where:
        credential.context == @recovery_context and
          credential.token == ^recovery_digest(token) and
          credential.inserted_at > ago(@recovery_minutes, "minute")
  end

  defp recovery_digest(token), do: :crypto.hash(:sha256, token)

  defp nonce, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
end
