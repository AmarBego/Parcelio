defmodule ParcelioWeb.UserSessionControllerTest do
  use ParcelioWeb.ConnCase
  import Parcelio.AccountsFixtures

  test "valid credentials create a session", %{conn: conn} do
    user = user_fixture()

    conn =
      post(conn, ~p"/users/log-in", %{
        user: %{email: user.email, password: valid_user_password(), remember_me: "true"}
      })

    assert redirected_to(conn) == ~p"/"
    assert get_session(conn, :user_token)

    assert Enum.any?(get_resp_header(conn, "set-cookie"), fn cookie ->
             String.starts_with?(cookie, "_parcelio_web_user_remember_me=") and
               String.contains?(cookie, "HttpOnly")
           end)
  end

  test "incorrect credentials redirect without creating a session", %{conn: conn} do
    user = user_fixture()
    conn = post(conn, ~p"/users/log-in", %{user: %{email: user.email, password: "incorrect"}})
    assert redirected_to(conn) == ~p"/users/log-in"
    refute get_session(conn, :user_token)
  end

  test "password changes require the current password and rotate the session", %{conn: conn} do
    user = user_fixture()
    conn = log_in_user(conn, user)
    old_token = get_session(conn, :user_token)

    rejected =
      post(conn, ~p"/users/update-password", %{
        user: %{
          current_password: "invalid",
          password: "A replacement test password",
          password_confirmation: "A replacement test password"
        }
      })

    assert redirected_to(rejected) == ~p"/settings/account/password"
    assert Parcelio.Accounts.get_user_by_session_token(old_token)

    updated =
      post(conn, ~p"/users/update-password", %{
        user: %{
          current_password: valid_user_password(),
          password: "A replacement test password",
          password_confirmation: "A replacement test password"
        }
      })

    assert redirected_to(updated) == ~p"/settings/account"
    assert get_session(updated, :user_token) != old_token
    refute Parcelio.Accounts.get_user_by_session_token(old_token)
  end
end
