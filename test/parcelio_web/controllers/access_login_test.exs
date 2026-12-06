defmodule ParcelioWeb.AccessLoginTest do
  use ParcelioWeb.ConnCase
  import Parcelio.AccountsFixtures
  import Phoenix.LiveViewTest, only: [live: 2, has_element?: 2]
  alias Parcelio.Accounts
  alias Parcelio.Accounts.Access
  alias ParcelioWeb.AuthAdmission

  test "configured Access is available from sign-in and has its own password field in Account", %{
    conn: conn
  } do
    user = user_fixture()
    previous = Application.fetch_env(:parcelio, :access_identity)
    on_exit(fn -> restore(:access_identity, previous) end)

    Application.put_env(
      :parcelio,
      :access_identity,
      {"parcelio-test.cloudflareaccess.com", String.duplicate("1", 64)}
    )

    {:ok, login, _} = live(conn, ~p"/users/log-in")
    assert has_element?(login, "#access-login[action='/auth/access'] button[type='submit']")

    {:ok, account, _} = conn |> log_in_user(user) |> live(~p"/settings/account")

    assert has_element?(
             account,
             "#access-identity-form[action='/auth/access/link'] #access-identity_password[name='identity[password]']"
           )
  end

  test "a previously linked Access assertion opens the account, respects logout and cannot replace required OIDC" do
    scope = user_scope_fixture()
    issuer = "https://parcelio-test.cloudflareaccess.com"
    aud = String.duplicate("1", 64)
    identity = {issuer, "private-id"}
    token = Accounts.generate_user_session_token(scope.user)
    {:ok, _} = Access.change_link(scope, token, valid_user_password(), identity)
    key = JOSE.JWK.generate_key({:rsa, 2048})
    {_, public} = JOSE.JWK.to_public_map(key)
    previous = :sys.get_state(Access)

    :sys.replace_state(Access, fn _ ->
      now = System.monotonic_time(:second)

      %{
        issuer: issuer,
        expires_at: now + 300,
        refresh_after: now + 300,
        result: {:ok, [Map.put(public, "kid", "public-key")]}
      }
    end)

    previous_settings = Application.fetch_env(:parcelio, :access_identity)
    previous_policy = Application.fetch_env(:parcelio, :oidc_required_emails)

    on_exit(fn ->
      :sys.replace_state(Access, fn _ -> previous end)
      restore(:access_identity, previous_settings)
      restore(:oidc_required_emails, previous_policy)
    end)

    Application.put_env(:parcelio, :access_identity, {"parcelio-test.cloudflareaccess.com", aud})
    now = System.system_time(:second)

    {_, signed} =
      key
      |> JOSE.JWT.sign(%{"alg" => "RS256", "kid" => "public-key"}, %{
        "iss" => issuer,
        "sub" => "private-id",
        "type" => "app",
        "email" => "external@example.com",
        "aud" => [aud],
        "iat" => now,
        "exp" => now + 60
      })
      |> JOSE.JWS.compact()

    assertion = fn conn -> put_req_header(conn, "cf-access-jwt-assertion", signed) end

    slots =
      for _ <- 1..3 do
        {:ok, ref} = AuthAdmission.checkout(:provider, {127, 0, 0, 1}, nil)
        ref
      end

    try do
      waiting = build_conn() |> assertion.() |> get(~p"/users/log-in")

      form =
        waiting |> html_response(200) |> LazyHTML.from_document() |> LazyHTML.query("#login-form")

      assert LazyHTML.attribute(form, "action") == [~p"/users/log-in"]
      refute get_session(waiting, :user_token)
    after
      Enum.each(slots, &AuthAdmission.release/1)
    end

    signed_in = build_conn() |> assertion.() |> get(~p"/users/log-in")
    assert redirected_to(signed_in) == ~p"/"
    {logged, _} = Accounts.get_user_by_session_token(get_session(signed_in, :user_token))
    assert logged.id == scope.user.id and logged.auth_method == "access"
    signed_out = signed_in |> recycle() |> delete(~p"/users/log-out")
    login = signed_out |> recycle() |> assertion.() |> get(~p"/users/log-in")
    assert login.status == 200
    assert is_nil(get_session(login, :user_token))
    Application.put_env(:parcelio, :oidc_required_emails, [scope.user.email])
    protected = build_conn() |> assertion.() |> get(~p"/users/log-in")
    assert protected.status == 200
    assert is_nil(get_session(protected, :user_token))
  end

  defp restore(key, :error), do: Application.delete_env(:parcelio, key)
  defp restore(key, {:ok, value}), do: Application.put_env(:parcelio, key, value)
end
