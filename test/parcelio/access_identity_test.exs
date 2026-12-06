defmodule Parcelio.AccessIdentityTest do
  use Parcelio.DataCase
  import Parcelio.AccountsFixtures
  alias Parcelio.{Accounts, Notifications, Repo}
  alias Parcelio.Accounts.Access
  alias Parcelio.Notifications.SigningKey

  @issuer "https://test-team.cloudflareaccess.com"
  @aud String.duplicate("a", 64)
  @now 1_800_000_000

  setup_all do
    key = JOSE.JWK.generate_key({:rsa, 2048})
    {_, public} = JOSE.JWK.to_public_map(key)
    {:ok, key: key, public: public}
  end

  defp signed(key, attrs) do
    claims =
      Map.merge(
        %{
          "type" => "app",
          "iss" => @issuer,
          "sub" => "user-123",
          "aud" => [@aud],
          "email" => "member@example.com",
          "iat" => @now - 1,
          "exp" => @now + 90
        },
        attrs
      )

    {_, token} =
      key |> JOSE.JWT.sign(%{"alg" => "RS256", "kid" => "test"}, claims) |> JOSE.JWS.compact()

    token
  end

  defp access_assertion(key, kid, subject) do
    issued = System.system_time(:second)

    {_, token} =
      key
      |> JOSE.JWT.sign(%{"alg" => "RS256", "kid" => kid}, %{
        "type" => "app",
        "iss" => @issuer,
        "sub" => subject,
        "aud" => [@aud],
        "email" => "member@example.com",
        "iat" => issued,
        "exp" => issued + 60
      })
      |> JOSE.JWS.compact()

    token
  end

  test "only signed human identities for this team, application and time window qualify", %{
    key: key,
    public: public
  } do
    assert {:ok, {@issuer, "user-123"}} =
             Access.verify_signature(signed(key, %{}), public, @issuer, @aud, @now)

    for invalid <- [
          %{"iss" => "https://other.cloudflareaccess.com"},
          %{"aud" => ["other"]},
          %{"type" => "org"},
          %{"common_name" => "service"},
          %{"exp" => @now},
          %{"nbf" => @now + 1},
          %{"iat" => @now + 1},
          %{"email" => ""},
          %{"sub" => ""}
        ] do
      assert :error == Access.verify_signature(signed(key, invalid), public, @issuer, @aud, @now)
    end

    assert :error == Access.verify_signature(signed(key, %{}) <> "A", public, @issuer, @aud, @now)
    assert :error == Access.verify([])
  end

  test "linking needs the local password, a live session and an identity unique to that member" do
    scope = user_scope_fixture()
    other = user_scope_fixture()
    token = Accounts.generate_user_session_token(scope.user)
    other_token = Accounts.generate_user_session_token(other.user)
    identity = {@issuer, "subject"}
    refute Accounts.generate_user_session_token(other.user, nil, {:access, identity})
    assert {:error, _} = Access.change_link(scope, other_token, valid_user_password(), identity)
    assert {:error, _} = Access.change_link(scope, token, "wrong", identity)
    assert {:ok, _} = Access.change_link(scope, token, valid_user_password(), identity)
    assert {:error, _} = Access.change_link(other, other_token, valid_user_password(), identity)
    access_user = %{scope.user | authenticated_at: DateTime.from_unix!(0)}
    t = Accounts.generate_user_session_token(access_user, nil, {:access, identity})
    {user, _} = Accounts.get_user_by_session_token(t)
    assert user.auth_method == "access"
    refute Accounts.recent_authentication?(%{scope | user: user})
    configure(:parcelio, :oidc_required_emails, [user.email])
    refute Accounts.generate_user_session_token(access_user, nil, {:access, identity})
    Accounts.delete_user_session_token(token)
    assert {:error, _} = Access.change_link(scope, token, valid_user_password(), nil)
  end

  test "an unknown Access key ID refreshes the cached Cloudflare key set once" do
    previous_state = :sys.get_state(Access)
    previous_req = Req.default_options()
    configure(:parcelio, :access_identity, {"test-team.cloudflareaccess.com", @aud})
    Req.default_options(plug: {Req.Test, __MODULE__})

    on_exit(fn ->
      :sys.replace_state(Access, fn _ -> previous_state end)
      Req.default_options(previous_req)
    end)

    old = JOSE.JWK.generate_key({:rsa, 2048})
    fresh = JOSE.JWK.generate_key({:rsa, 2048})
    {_, old_public} = JOSE.JWK.to_public_map(old)
    {_, fresh_public} = JOSE.JWK.to_public_map(fresh)
    now = System.monotonic_time(:second)

    :sys.replace_state(Access, fn _ ->
      %{
        issuer: @issuer,
        expires_at: now + 300,
        refresh_after: now,
        result: {:ok, [Map.put(old_public, "kid", "old-key")]}
      }
    end)

    Req.Test.expect(__MODULE__, 1, fn conn ->
      assert conn.request_path == "/cdn-cgi/access/certs"
      Req.Test.json(conn, %{keys: [Map.put(fresh_public, "kid", "fresh-key")]})
    end)

    Req.Test.allow(__MODULE__, self(), Process.whereis(Access))

    assert {:ok, {@issuer, "rotated-user"}} =
             Access.verify([access_assertion(fresh, "fresh-key", "rotated-user")])

    Req.Test.verify!(__MODULE__)
  end

  test "a failed Access key refresh keeps the unexpired last-known-good set" do
    previous_state = :sys.get_state(Access)
    previous_req = Req.default_options()
    configure(:parcelio, :access_identity, {"test-team.cloudflareaccess.com", @aud})
    Req.default_options(plug: {Req.Test, __MODULE__})

    on_exit(fn ->
      :sys.replace_state(Access, fn _ -> previous_state end)
      Req.default_options(previous_req)
    end)

    known = JOSE.JWK.generate_key({:rsa, 2048})
    unknown = JOSE.JWK.generate_key({:rsa, 2048})
    {_, known_public} = JOSE.JWK.to_public_map(known)
    now = System.monotonic_time(:second)

    :sys.replace_state(Access, fn _ ->
      %{
        issuer: @issuer,
        expires_at: now + 300,
        refresh_after: now,
        result: {:ok, [Map.put(known_public, "kid", "known-key")]}
      }
    end)

    Req.Test.expect(__MODULE__, 1, fn conn -> Plug.Conn.send_resp(conn, 503, "unavailable") end)
    Req.Test.allow(__MODULE__, self(), Process.whereis(Access))

    assert :error = Access.verify([access_assertion(unknown, "unknown-key", "unknown-user")])

    assert {:ok, {@issuer, "known-user"}} =
             Access.verify([access_assertion(known, "known-key", "known-user")])

    assert %{result: {:ok, [_]}} = :sys.get_state(Access)
    Req.Test.verify!(__MODULE__)
  end

  test "disconnecting Access revokes every credential for the account" do
    scope = user_scope_fixture()
    password_session = Accounts.generate_user_session_token(scope.user)
    identity = {@issuer, "disconnect-subject"}
    assert {:ok, _} = Access.change_link(scope, password_session, valid_user_password(), identity)

    access_user = %{scope.user | authenticated_at: DateTime.from_unix!(0)}
    access_session = Accounts.generate_user_session_token(access_user, nil, {:access, identity})

    assert {:ok, {_user, [%{account_id: id}]}} =
             Access.change_link(scope, password_session, valid_user_password(), nil)

    assert id == scope.user.id
    refute Accounts.get_user_by_session_token(password_session)
    refute Accounts.get_user_by_session_token(access_session)
    refute Access.linked_user(identity)
  end

  test "web push reuses the sealed application key and honors an operator-supplied key" do
    configure(:parcelio, :automatic_web_push, true)
    configure(:web_push_ex, :vapid, subject: "mailto:member@example.com")
    public = Notifications.public_key()
    assert is_binary(public)
    generated = Application.fetch_env!(:web_push_ex, :vapid)
    refute Repo.get!(SigningKey, 1).sealed_key == generated[:private_key]
    Application.put_env(:web_push_ex, :vapid, subject: "mailto:member@example.com")
    assert Notifications.public_key() == public
    assert generated == Application.fetch_env!(:web_push_ex, :vapid)
    {pk, sk} = :crypto.generate_key(:ecdh, :prime256v1)

    explicit = [
      public_key: WebPushEx.encode(pk),
      private_key: WebPushEx.encode(sk),
      subject: "mailto:operator@example.com"
    ]

    Application.put_env(:web_push_ex, :vapid, explicit)
    assert Notifications.public_key() == explicit[:public_key]
    assert Repo.get!(SigningKey, 1).public_key == public
  end

  test "opting in enables delivery, problems and actions once and respects subsequent choices" do
    scope = user_scope_fixture()
    user = Notifications.start_delivery_alerts(scope)

    assert user.notification_preferences == %{
             "delivered" => true,
             "exception" => true,
             "recipient_action" => true
           }

    all_off = Map.new(Notifications.kinds(), fn {_, key} -> {key, false} end)
    user |> Ecto.Changeset.change(notification_preferences: all_off) |> Repo.update!()
    assert Notifications.start_delivery_alerts(scope).notification_preferences == all_off
  end

  test "a real encrypted test alert is sent only to the requesting member’s enrolled browser" do
    scope = user_scope_fixture()
    other = user_scope_fixture()
    {pk, sk} = :crypto.generate_key(:ecdh, :prime256v1)

    configure(:web_push_ex, :vapid,
      public_key: WebPushEx.encode(pk),
      private_key: WebPushEx.encode(sk),
      subject: "mailto:household@example.com"
    )

    {device_public, _} = :crypto.generate_key(:ecdh, :prime256v1)
    endpoint = "https://web.push.apple.com/parcelio-test"

    {:ok, device} =
      Notifications.register_device(scope, %{
        "endpoint" => endpoint,
        "keys" => %{
          "p256dh" => WebPushEx.encode(device_public),
          "auth" => WebPushEx.encode(:crypto.strong_rand_bytes(16))
        }
      })

    previous = Req.default_options()
    Req.default_options(plug: {Req.Test, __MODULE__})
    on_exit(fn -> Req.default_options(previous) end)

    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.method == "POST" and conn.host == "web.push.apple.com"
      assert ["vapid " <> _] = Plug.Conn.get_req_header(conn, "authorization")
      assert ["application/octet-stream"] = Plug.Conn.get_req_header(conn, "content-type")
      bytes = Req.Test.raw_body(conn)

      assert <<_salt::binary-size(16), _record_size::32, 65, 4, _key::binary-size(64),
               _ciphertext::binary>> = bytes

      assert byte_size(bytes) > 86
      assert :binary.match(bytes, "Delivery alerts work") == :nomatch
      Plug.Conn.send_resp(conn, 201, "")
    end)

    assert :error == Notifications.test_browser(other, endpoint)
    assert :ok == Notifications.test_browser(scope, endpoint)
    Req.Test.stub(__MODULE__, fn conn -> Plug.Conn.send_resp(conn, 410, "") end)
    assert :gone == Notifications.send_reminder(scope, device, %{body: "Check your refund"})
    assert [] == Notifications.list_devices(scope)
  end

  defp configure(app, key, value) do
    old = Application.fetch_env(app, key)
    Application.put_env(app, key, value)

    on_exit(fn ->
      case old do
        :error -> Application.delete_env(app, key)
        {:ok, previous} -> Application.put_env(app, key, previous)
      end
    end)
  end
end
