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
