defmodule ParcelioWeb.UserLive.MaintenanceTest do
  use ParcelioWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Parcelio.AccountsFixtures

  alias Parcelio.{Accounts.Scope, Maintenance}

  test "members cannot see or use maintenance controls", %{conn: conn} do
    member = user_fixture(%{role: :member})
    conn = log_in_user(conn, member)
    assert {:ok, view, _} = live(conn, ~p"/settings")
    refute has_element?(view, "#settings-nav-maintenance")
    refute has_element?(view, "#settings-overview-maintenance")
    assert {:error, {:redirect, %{to: "/settings"}}} = live(conn, ~p"/settings/maintenance")
    assert {:error, :forbidden} = Maintenance.request(Scope.for_user(member), "backup")

    assert {:error, :forbidden} =
             Maintenance.update_preferences(Scope.for_user(member), %{daily: 2})
  end

  @tag :tmp_dir
  test "administrators can configure retention and scheduling", %{conn: conn, tmp_dir: dir} do
    previous = Application.get_env(:parcelio, :backup_path)
    Application.put_env(:parcelio, :backup_path, dir)
    on_exit(fn -> Application.put_env(:parcelio, :backup_path, previous) end)

    conn = log_in_user(conn, user_fixture())
    assert {:ok, view, _} = live(conn, ~p"/settings/maintenance")
    assert has_element?(view, "#backup-now")
    assert has_element?(view, "#no-recovery-points")

    view
    |> form("#backup-settings-form", backup: %{automatic: false, daily: 3})
    |> render_submit()

    assert %{automatic: false, daily: 3} = Maintenance.preferences()
    assert has_element?(view, "#backup_automatic:not([checked])")
  end
end
