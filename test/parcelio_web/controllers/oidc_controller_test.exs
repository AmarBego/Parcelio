defmodule ParcelioWeb.OIDCControllerTest do
  use ParcelioWeb.ConnCase, async: false

  alias Parcelio.Accounts.{OIDC, Scope, User}
  alias Parcelio.Repo

  import Parcelio.AccountsFixtures
  import Phoenix.LiveViewTest

  @issuer "https://idp.example.test/household/"
  @callback_url "https://parcelio.example.test/auth/oidc/callback"
  @client_id "parcelio-test"
  @secret "oidc-test-secret"
  @settings "/settings/account/single-sign-on"
  @attrs %{
    "enabled" => "true",
    "label" => "Household sign-in",
    "issuer" => @issuer,
    "client_id" => @client_id
  }

  setup do
    saved = Application.get_env(:parcelio, :oidc_req_options)
    Application.put_env(:parcelio, :oidc_req_options, plug: {Req.Test, __MODULE__})

    on_exit(fn ->
      if saved,
        do: Application.put_env(:parcelio, :oidc_req_options, saved),
        else: Application.delete_env(:parcelio, :oidc_req_options)
    end)

    admin = user_fixture()
    member = user_fixture(%{role: :member})
    %{admin: admin, member: member, scope: Scope.for_user(admin)}
  end

  test "only administrators with a local password can configure the encrypted secret", context do
    assert redirected_to(get(build_conn(), @settings)) == ~p"/users/log-in"
    assert response(get(log_in_user(build_conn(), context.member), @settings), 403)

    attrs = Map.merge(@attrs, %{"client_secret" => @secret, "password" => "wrong"})
    admin_conn = log_in_user(build_conn(), context.admin)
    conn = post(admin_conn, @settings, %{"intent" => "save", "oidc" => attrs})
    assert html_response(conn, 200) =~ "Confirm your local Parcelio password"
    assert is_nil(OIDC.enabled_settings())

    attrs = %{attrs | "password" => valid_user_password()}
    conn = post(recycle(conn), @settings, %{"intent" => "save", "oidc" => attrs})
    assert redirected_to(conn) == @settings
    config = OIDC.enabled_settings()
    assert config.secret_ciphertext != @secret
    assert OIDC.Settings.open(config) == {:ok, @secret}

    assert OIDC.Settings.open(%{config | issuer: "https://other.example.test/"}) ==
             {:error, :secret_unavailable}

    assert :binary.match(html_response(get(recycle(conn), @settings), 200), @secret) == :nomatch

    assert {:error, :secret_required} =
             save_settings(context.scope, Map.put(@attrs, "client_id", "change"), "")
  end

  test "preserves a successful pushed authorization response status and body" do
    Req.Test.stub(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_status(:created)
      |> Req.Test.json(%{request_uri: "urn:example:request", expires_in: 60})
    end)

    assert {:ok, {{_, 201, _}, _, body}} =
             OIDC.HTTP.request(
               :post,
               {~c"https://idp.example.test/par", [], ~c"application/x-www-form-urlencoded", ""},
               [timeout: 1000],
               [],
               %{}
             )

    assert %{"request_uri" => "urn:example:request"} = Jason.decode!(body)
  end

  test "test connection verifies discovery and keys without saving or sending the client secret",
       context do
    stub_provider()

    assert {:ok, {_config, _}} =
             Oidcc.ProviderConfiguration.load_configuration(@issuer, %{
               request_opts: %{http_adapter: {OIDC.HTTP, %{}}}
             })

    attrs = Map.merge(@attrs, %{"client_secret" => @secret, "password" => valid_user_password()})

    conn =
      post(log_in_user(build_conn(), context.admin), @settings, %{
        "intent" => "test",
        "oidc" => attrs
      })

    assert html_response(conn, 200) =~ "Discovery and signing keys verified"
    assert is_nil(OIDC.enabled_settings())
  end

  test "uses local password to link an identity, then signs in and returns to Android pairing",
       context do
    config = enable(context.scope)
    key = stub_provider()

    {:ok, view, _} = live(log_in_user(build_conn(), context.member), ~p"/settings/account")
    assert has_element?(view, "#oidc-link-form")
    refute has_element?(view, "#manage-single-sign-on")

    conn = log_in_user(build_conn(), context.member)
    bad_password = post(conn, ~p"/auth/oidc/link", %{"identity" => %{"password" => "wrong"}})
    assert redirected_to(bad_password) == ~p"/settings/account"
    assert is_nil(get_session(bad_password, :oidc_browser))

    link =
      post(recycle(bad_password), ~p"/auth/oidc/link", %{
        "identity" => %{"password" => valid_user_password()}
      })

    params = authorization_params(link)
    assert params["prompt"] == "login"
    assert params["max_age"] == "0"
    assert params["scope"] == "openid"
    assert params["redirect_uri"] == @callback_url
    assert params["code_challenge_method"] == "S256"

    stub_provider(
      key: key,
      nonce: params["nonce"],
      challenge: params["code_challenge"],
      subject: "member-235"
    )

    linked =
      get(recycle(link), ~p"/auth/oidc/callback", code: "provider-code", state: params["state"])

    assert redirected_to(linked) == ~p"/settings/account"
    assert OIDC.account_for(config, "member-235").id == context.member.id

    pairing =
      ~p"/mobile/authorize?#{%{challenge: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false), state: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)}}"

    waiting = get(build_conn(), pairing)
    assert redirected_to(waiting) == ~p"/users/log-in"
    {:ok, view, _} = live(recycle(waiting), ~p"/users/log-in")
    assert has_element?(view, "#oidc-login-form")
    assert has_element?(view, "#login-form")

    login = post(recycle(waiting), ~p"/auth/oidc")
    params = authorization_params(login)

    stub_provider(
      key: key,
      nonce: params["nonce"],
      challenge: params["code_challenge"],
      subject: "member-235"
    )

    signed_in =
      get(recycle(login), ~p"/auth/oidc/callback", code: "provider-code", state: params["state"])

    assert redirected_to(signed_in) == pairing

    assert Parcelio.Accounts.get_user_by_session_token(get_session(signed_in, :user_token))
           |> elem(0)
           |> Map.fetch!(:id) ==
             context.member.id

    unlinked =
      delete(recycle(signed_in), ~p"/auth/oidc/link", %{
        "identity" => %{"password" => valid_user_password()}
      })

    assert redirected_to(unlinked) == ~p"/users/log-in"
    refute get_session(unlinked, :user_token)
    assert is_nil(OIDC.account_for(config, "member-235"))
  end

  test "ignores email and role claims, refuses a duplicate identity and a disabled account",
       context do
    config = enable(context.scope)
    key = stub_provider()
    login = post(build_conn(), ~p"/auth/oidc")
    params = authorization_params(login)

    stub_provider(
      key: key,
      nonce: params["nonce"],
      subject: "unlinked",
      claims: %{
        "email" => context.admin.email,
        "email_verified" => true,
        "role" => "administrator"
      }
    )

    rejected =
      get(recycle(login), ~p"/auth/oidc/callback", code: "provider-code", state: params["state"])

    assert redirected_to(rejected) == ~p"/users/log-in"
    refute get_session(rejected, :user_token)
    assert Repo.aggregate(User, :count) == 2

    assert {:ok, _} =
             OIDC.link(
               Scope.for_user(context.member),
               config,
               "unlinked",
               Parcelio.Accounts.generate_user_session_token(context.member)
             )

    assert {:error, %Ecto.Changeset{}} =
             OIDC.link(
               context.scope,
               config,
               "unlinked",
               Parcelio.Accounts.generate_user_session_token(context.admin)
             )

    assert OIDC.account_for(config, "unlinked").role == :member
    context.member |> Ecto.Changeset.change(status: :disabled) |> Repo.update!()
    assert is_nil(OIDC.account_for(config, "unlinked"))
  end

  test "rejects missing browser state, mismatches, and configuration changes before contacting the provider",
       context do
    enable(context.scope)
    stub_provider()
    login = post(build_conn(), ~p"/auth/oidc")
    params = authorization_params(login)
    Req.Test.stub(__MODULE__, fn _ -> flunk("unexpected provider request") end)

    denied =
      get(build_conn(), ~p"/auth/oidc/callback", code: "provider-code", state: params["state"])

    assert redirected_to(denied) == ~p"/users/log-in"

    denied =
      get(recycle(login), ~p"/auth/oidc/callback", code: "provider-code", state: "different")

    assert redirected_to(denied) == ~p"/users/log-in"
    assert get_session(denied, :oidc_browser) == get_session(login, :oidc_browser)

    denied =
      get(recycle(login), ~p"/auth/oidc/callback",
        code: "provider-code",
        state: params["state"],
        iss: "https://other.example.test"
      )

    assert redirected_to(denied) == ~p"/users/log-in"
    assert {:ok, _} = save_settings(context.scope, @attrs, "")

    denied =
      get(recycle(login), ~p"/auth/oidc/callback", code: "provider-code", state: params["state"])

    assert redirected_to(denied) == ~p"/users/log-in"
  end

  test "rejects a wrong nonce, audience, signing key and disabled provider while retaining local login",
       context do
    config = enable(context.scope)

    assert {:ok, _} =
             OIDC.link(
               context.scope,
               config,
               "subject",
               Parcelio.Accounts.generate_user_session_token(context.admin)
             )

    key = stub_provider()

    for options <- [
          [nonce: "wrong"],
          [claims: %{"auth_time" => nil}],
          [claims: %{"auth_time" => System.system_time(:second) - 1000}],
          [claims: %{"aud" => "another-client"}],
          [claims: %{"aud" => [@client_id, "other-client"], "azp" => @client_id}],
          [signing_key: new_key()],
          [ineligible_signer: new_key()]
        ] do
      stub_provider(key: key)
      login = post(build_conn(), ~p"/auth/oidc")
      params = authorization_params(login)

      stub_provider(
        Keyword.merge([key: key, nonce: params["nonce"], subject: "subject"], options)
      )

      denied =
        get(recycle(login), ~p"/auth/oidc/callback",
          code: "provider-code",
          state: params["state"]
        )

      assert redirected_to(denied) == ~p"/users/log-in"
      refute get_session(denied, :user_token)
    end

    assert {:ok, _} = save_settings(context.scope, Map.put(@attrs, "enabled", "false"), "")
    {:ok, view, _} = live(build_conn(), ~p"/users/log-in")
    refute has_element?(view, "#oidc-login-form")

    signed_in =
      post(build_conn(), ~p"/users/log-in",
        user: %{email: context.admin.email, password: valid_user_password()}
      )

    assert redirected_to(signed_in) == ~p"/"
    assert get_session(signed_in, :user_token)
  end

  test "checks each signing key's declared algorithm against the protected header", context do
    config = enable(context.scope)
    token = Parcelio.Accounts.generate_user_session_token(context.admin)
    assert {:ok, _} = OIDC.link(context.scope, config, "subject", token)
    key = stub_provider(declared_alg: "ES384")
    login = post(build_conn(), ~p"/auth/oidc")
    params = authorization_params(login)
    stub_provider(key: key, declared_alg: "ES384", nonce: params["nonce"], subject: "subject")

    denied =
      get(recycle(login), ~p"/auth/oidc/callback", code: "provider-code", state: params["state"])

    assert redirected_to(denied) == ~p"/users/log-in"
    refute get_session(denied, :user_token)
  end

  test "a new provider key ID refreshes the signing keys during login", context do
    config = enable(context.scope)
    token = Parcelio.Accounts.generate_user_session_token(context.admin)
    assert {:ok, _} = OIDC.link(context.scope, config, "subject", token)
    stub_provider(kid: "previous")
    login = post(build_conn(), ~p"/auth/oidc")
    params = authorization_params(login)
    stub_provider(kid: "current", nonce: params["nonce"], subject: "subject")

    accepted =
      get(recycle(login), ~p"/auth/oidc/callback", code: "provider-code", state: params["state"])

    assert redirected_to(accepted) == ~p"/"
    assert get_session(accepted, :user_token)
  end

  test "link completion requires its initiating session to remain live", context do
    config = enable(context.scope)
    token = Parcelio.Accounts.generate_user_session_token(context.admin)
    Parcelio.Accounts.delete_user_session_token(token)
    assert {:error, :invalid_sign_in} = OIDC.link(context.scope, config, "subject", token)
    refute OIDC.identity(context.scope)
  end

  test "signing in again cancels a pending identity link for the same account", context do
    enable(context.scope)
    stub_provider()

    link =
      build_conn()
      |> log_in_user(context.member)
      |> post(~p"/auth/oidc/link", %{"identity" => %{"password" => valid_user_password()}})

    params = authorization_params(link)

    Req.Test.stub(__MODULE__, fn _ ->
      flunk("Session changes must cancel the provider exchange")
    end)

    original = get_session(link, :user_token)
    replacement = Parcelio.Accounts.generate_user_session_token(context.member)

    callback =
      build_conn()
      |> init_test_session(%{
        oidc_browser: get_session(link, :oidc_browser),
        user_token: replacement
      })
      |> get(~p"/auth/oidc/callback", code: "provider-code", state: params["state"])

    assert redirected_to(callback) == ~p"/settings/account"
    assert Parcelio.Accounts.get_user_by_session_token(original)
    assert get_session(callback, :user_token) == replacement
    refute OIDC.identity(Scope.for_user(context.member))
  end

  test "concurrent tabs retain separate single-use callbacks bound to their originating browser" do
    a = %{state: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)}
    b = %{state: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)}
    assert :ok = OIDC.Attempts.put("first", {192, 0, 2, 1}, a)
    assert :ok = OIDC.Attempts.put("first", {192, 0, 2, 1}, b)
    refute OIDC.Attempts.take("second", a.state)
    assert b == OIDC.Attempts.take("first", b.state)
    assert a == OIDC.Attempts.take("first", a.state)
    refute OIDC.Attempts.take("first", a.state)
  end

  test "OIDC attempt admission limits each source and preserves room for new sources" do
    child =
      Supervisor.child_spec(
        {OIDC.Attempts, name: nil, capacity: 3, source_limit: 2, source_reserve: 1},
        id: make_ref()
      )

    server = start_supervised!(child)

    attempts =
      for _ <- 1..5,
          do: %{state: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)}

    [first, second, denied, third, newcomer] = attempts

    assert :ok = OIDC.Attempts.put("a", {192, 0, 2, 1}, first, server)
    assert :ok = OIDC.Attempts.put("b", {192, 0, 2, 1}, second, server)
    assert :full = OIDC.Attempts.put("c", {192, 0, 2, 1}, denied, server)
    assert :ok = OIDC.Attempts.put("d", {192, 0, 2, 2}, third, server)
    assert :ok = OIDC.Attempts.put("e", {192, 0, 2, 3}, newcomer, server)

    retained =
      [
        OIDC.Attempts.take("a", first.state, server),
        OIDC.Attempts.take("b", second.state, server)
      ]
      |> Enum.reject(&is_nil/1)

    assert length(retained) == 1
    assert newcomer == OIDC.Attempts.take("e", newcomer.state, server)
  end

  test "OIDC egress checks every resolved address and the destination port" do
    uri = URI.parse("https://idp.example.test/keys")
    assert {:ok, {8, 8, 8, 8}} = OIDC.HTTP.destination(uri, [{8, 8, 8, 8}])
    assert {:error, :egress_denied} = OIDC.HTTP.destination(uri, [{8, 8, 8, 8}, {127, 0, 0, 1}])
    assert {:error, :egress_denied} = OIDC.HTTP.destination(%{uri | port: 8080}, [{8, 8, 8, 8}])
  end

  test "reuses discovery per revision and coalesces signing-key refreshes" do
    key = make_ref()
    caller = self()

    loader = fn ->
      send(caller, :provider_load)
      {:ok, :metadata, :keys, 30_000}
    end

    for _ <- 1..2, do: assert({:ok, :metadata, :keys} == OIDC.ProviderCache.fetch(key, loader))
    assert_received :provider_load
    refute_received :provider_load
    for _ <- 1..2, do: OIDC.ProviderCache.fetch(key, loader, true)
    assert_received :provider_load
    refute_received :provider_load
  end

  test "host policy rejects existing password logins and requires the configured signed assurance",
       context do
    user = context.admin
    config = enable(context.scope)
    token = Parcelio.Accounts.generate_user_session_token(user)
    assert {:ok, _} = OIDC.link(context.scope, config, "protected", token)

    original =
      for key <- [:oidc_required_emails, :oidc_required_acr],
          do: {key, Application.get_env(:parcelio, key, [])}

    on_exit(fn -> Enum.each(original, fn {k, v} -> Application.put_env(:parcelio, k, v) end) end)
    Application.put_env(:parcelio, :oidc_required_emails, [user.email])
    Application.put_env(:parcelio, :oidc_required_acr, ["urn:example:mfa"])
    refute Parcelio.Accounts.get_user_by_session_token(token)
    refute Parcelio.Accounts.generate_user_session_token(user)
    refute Parcelio.Accounts.SignInPolicy.allowed?(user.email, "oidc", nil)
    assert Parcelio.Accounts.SignInPolicy.allowed?(user.email, "oidc", "urn:example:mfa")
    assert Parcelio.Accounts.generate_user_session_token(context.member)

    key = stub_provider()

    for assurance <- [nil, "urn:example:password", "urn:example:mfa"] do
      login = post(build_conn(), ~p"/auth/oidc")
      params = authorization_params(login)
      assert params["acr_values"] == "urn:example:mfa"

      stub_provider(
        key: key,
        nonce: params["nonce"],
        subject: "protected",
        claims: %{"acr" => assurance}
      )

      callback =
        get(recycle(login), ~p"/auth/oidc/callback",
          code: "provider-code",
          state: params["state"]
        )

      if assurance == "urn:example:mfa" do
        token = get_session(callback, :user_token)
        assert {authenticated, _} = Parcelio.Accounts.get_user_by_session_token(token)

        assert authenticated.id == user.id
        assert authenticated.auth_acr == assurance
        scope = Scope.for_user(authenticated)
        assert {:error, :required_identity} = OIDC.unlink(scope, token)
        challenge = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
        assert {:ok, _} = Parcelio.Accounts.MobileDevices.approve(scope, challenge, token)

        override_token_authenticated_at(
          token,
          DateTime.add(DateTime.utc_now(:second), -11, :minute)
        )

        assert Parcelio.Accounts.get_user_by_session_token(token)

        assert {:error, :unauthorized} =
                 Parcelio.Accounts.MobileDevices.approve(scope, challenge, token)

        assert {:error, :forbidden} = OIDC.save_settings(scope, @attrs, @secret, token)
        assert {:error, :not_linked} = OIDC.unlink(scope, token)
        assert OIDC.account_for(config, "protected").id == user.id
      else
        refute get_session(callback, :user_token)
      end
    end
  end

  test "protected recovery replaces the external identity before restoring access", context do
    config = enable(context.scope)
    member_scope = Scope.for_user(context.member)
    token = Parcelio.Accounts.generate_user_session_token(context.member)
    assert {:ok, _} = OIDC.link(member_scope, config, "old-subject", token)

    previous = Application.get_env(:parcelio, :oidc_required_emails, [])
    Application.put_env(:parcelio, :oidc_required_emails, [context.member.email])
    on_exit(fn -> Application.put_env(:parcelio, :oidc_required_emails, previous) end)

    member_id = context.member.id
    OIDC.Identity |> Repo.get_by!(user_id: member_id) |> Repo.delete!()
    recovery = OIDC.issue_recovery(context.member)
    key = stub_provider()

    page =
      build_conn()
      |> init_test_session(%{oidc_recovery: recovery})
      |> get(~p"/auth/oidc/recovery")

    assert html_response(page, 200)
           |> LazyHTML.from_document()
           |> LazyHTML.query("#oidc-recovery-form")

    start = post(recycle(page), ~p"/auth/oidc/recovery")
    params = authorization_params(start)

    stub_provider(
      key: key,
      nonce: params["nonce"],
      challenge: params["code_challenge"],
      subject: "replacement-subject"
    )

    callback =
      get(recycle(start), ~p"/auth/oidc/callback",
        code: "provider-code",
        state: params["state"]
      )

    assert redirected_to(callback) == ~p"/"
    assert OIDC.account_for(config, "replacement-subject").id == context.member.id
    assert is_nil(OIDC.account_for(config, "old-subject"))
    assert is_nil(OIDC.recovery_user(recovery))

    assert {logged_in, _} =
             Parcelio.Accounts.get_user_by_session_token(get_session(callback, :user_token))

    assert logged_in.id == context.member.id
    assert logged_in.auth_method == "oidc"
  end

  test "protected recovery cannot take an identity linked to another account", context do
    config = enable(context.scope)
    member_scope = Scope.for_user(context.member)
    member_token = Parcelio.Accounts.generate_user_session_token(context.member)
    admin_token = Parcelio.Accounts.generate_user_session_token(context.admin)

    assert {:ok, _} = OIDC.link(member_scope, config, "member-original", member_token)
    assert {:ok, _} = OIDC.link(context.scope, config, "administrator-identity", admin_token)

    previous = Application.get_env(:parcelio, :oidc_required_emails, [])
    Application.put_env(:parcelio, :oidc_required_emails, [context.member.email])
    on_exit(fn -> Application.put_env(:parcelio, :oidc_required_emails, previous) end)

    recovery = OIDC.issue_recovery(context.member)
    assert {:error, _} = OIDC.recover(config, "administrator-identity", recovery, nil)
    assert OIDC.account_for(config, "member-original").id == context.member.id
    assert OIDC.account_for(config, "administrator-identity").id == context.admin.id
    assert OIDC.recovery_user(recovery).id == context.member.id
  end

  test "configuration writes require the initiating administrator session", context do
    session = Parcelio.Accounts.generate_user_session_token(context.admin)
    Parcelio.Accounts.delete_user_session_token(session)
    assert {:error, :forbidden} = OIDC.save_settings(context.scope, @attrs, @secret, session)
    refute OIDC.enabled_settings()
  end

  defp save_settings(scope, attrs, secret) do
    OIDC.save_settings(
      scope,
      attrs,
      secret,
      Parcelio.Accounts.generate_user_session_token(scope.user)
    )
  end

  defp enable(scope) do
    {:ok, config} = save_settings(scope, @attrs, @secret)
    config
  end

  defp authorization_params(conn) do
    assert %{host: "idp.example.test", path: "/authorize", query: query} =
             conn |> redirected_to() |> URI.parse()

    URI.decode_query(query)
  end

  defp new_key, do: JOSE.JWK.generate_key({:ec, "P-256"})

  defp stub_provider(opts \\ []) do
    key = Keyword.get_lazy(opts, :key, &new_key/0)
    {_, public} = key |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
    spec = if opts[:declared_alg], do: %{"alg" => opts[:declared_alg]}, else: %{}
    kid = if opts[:kid], do: %{"kid" => opts[:kid]}, else: %{}
    public = Map.merge(public, Map.merge(spec, kid))

    Req.Test.stub(__MODULE__, fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/household/.well-known/openid-configuration"} ->
          assert get_req_header(conn, "authorization") == []

          Req.Test.json(conn, %{
            issuer: @issuer,
            authorization_endpoint: "https://idp.example.test/authorize",
            token_endpoint: "https://idp.example.test/token",
            jwks_uri: "https://idp.example.test/keys",
            response_types_supported: ["code"],
            scopes_supported: ["openid"],
            subject_types_supported: ["public"],
            code_challenge_methods_supported: ["S256"],
            id_token_signing_alg_values_supported: ["ES256", "ES384"],
            token_endpoint_auth_methods_supported: ["client_secret_basic"]
          })

        {"GET", "/keys"} ->
          assert get_req_header(conn, "authorization") == []

          other =
            if k = opts[:ineligible_signer] do
              {_, enc} = k |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
              [Map.put(enc, "use", "enc")]
            else
              []
            end

          Req.Test.json(conn, %{keys: [public | other]})

        {"POST", "/token"} ->
          assert get_req_header(conn, "authorization") == [
                   "Basic " <> Base.encode64(@client_id <> ":" <> @secret)
                 ]

          {:ok, body, conn} = read_body(conn)
          form = URI.decode_query(body)
          assert form["code"] == "provider-code"
          assert form["redirect_uri"] == @callback_url

          if challenge = opts[:challenge] do
            assert challenge ==
                     :crypto.hash(:sha256, form["code_verifier"])
                     |> Base.url_encode64(padding: false)
          end

          now = System.system_time(:second)

          claims =
            Map.merge(
              %{
                "iss" => @issuer,
                "aud" => @client_id,
                "sub" => Keyword.fetch!(opts, :subject),
                "nonce" => Keyword.fetch!(opts, :nonce),
                "iat" => now,
                "auth_time" => now,
                "exp" => now + 300
              },
              Keyword.get(opts, :claims, %{})
            )

          {_, jwt} =
            opts
            |> Keyword.get(:signing_key, opts[:ineligible_signer] || key)
            |> JOSE.JWT.sign(Map.put(kid, "alg", "ES256"), claims)
            |> JOSE.JWS.compact()

          Req.Test.json(conn, %{id_token: jwt, access_token: "unused", token_type: "Bearer"})
      end
    end)

    key
  end
end
