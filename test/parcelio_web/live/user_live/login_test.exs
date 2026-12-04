defmodule ParcelioWeb.UserLive.LoginTest do
  use ParcelioWeb.ConnCase
  import Phoenix.LiveViewTest

  test "shows the local password form", %{conn: conn} do
    Parcelio.AccountsFixtures.user_fixture()
    {:ok, view, _html} = live(conn, ~p"/users/log-in")
    assert has_element?(view, "#login-form #user_email[type=email]")
    assert has_element?(view, "#login-form #user_password[type=password]")
    assert has_element?(view, "#login-recovery:not([open]) > summary")
  end

  test "registration is unavailable", %{conn: conn} do
    assert get(conn, "/users/register").status == 404
  end
end
