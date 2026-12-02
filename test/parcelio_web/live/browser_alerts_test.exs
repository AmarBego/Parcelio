defmodule ParcelioWeb.BrowserAlertsTest do
  use ParcelioWeb.ConnCase

  import Phoenix.LiveViewTest
  import Parcelio.AccountsFixtures

  alias Parcelio.{Notifications, Repo, Tracking}
  alias Parcelio.Tracking.{Refresh, Snapshot}

  test "a signed-in open tab receives new selected alerts without a push subscription", context do
    %{conn: conn, scope: scope} = register_and_log_in_user(context)
    assert {:ok, _} = Notifications.save_preferences(scope, %{"delivered" => "true"})

    {:ok, parcel} =
      Tracking.create(scope, %{tracking_number: "WEBALERTS01", name: "Hiking boots"})

    now = Tracking.now()
    {:ok, first} = Refresh.claim_next(now)
    assert first.id == parcel.id
    assert {:ok, parcel} = complete(first, "in_transit", now)
    record_alert(parcel, "delivered")

    {:ok, settings, _html} = live(conn, ~p"/settings/devices")
    assert has_element?(settings, "#toggle-browser-alerts")
    assert has_element?(settings, "#browser-alerts[phx-hook='BrowserAlerts']")
    assert Notifications.list_devices(scope) == []

    {:ok, viewer, _html} = live(conn, ~p"/")
    listen(viewer, true)
    Notifications.wake_browsers(parcel)
    refute_push_event(viewer, "browser-alerts", %{})

    {:ok, second} = Refresh.claim_next(parcel.next_refresh_at)
    assert {:ok, parcel} = complete(second, "delivered", parcel.next_refresh_at)
    parcel_id = parcel.id

    assert_push_event(viewer, "browser-alerts", %{
      alerts: [%{parcel_id: ^parcel_id, title: "Hiking boots", body: "Delivered · Swiss Post"}]
    })

    refute_push_event(settings, "browser-alerts", %{})

    listen(viewer, false)
    record_alert(parcel, "delivered")
    Notifications.wake_browsers(parcel)
    refute_push_event(viewer, "browser-alerts", %{})
  end

  test "open tabs respect current parcel ownership and follow permissions", %{conn: conn} do
    owner = user_scope_fixture()
    follower = user_scope_fixture()
    outsider = user_scope_fixture()

    for scope <- [owner, follower, outsider],
        do: Notifications.save_preferences(scope, %{"delivered" => "true"})

    {:ok, parcel} =
      Tracking.create(owner, %{
        tracking_number: "WEBALERTS02",
        visibility: :household,
        name: "Shared books"
      })

    {:ok, _} = Tracking.follow(follower, parcel.id, true)
    {:ok, follower_view, _html} = live(log_in_user(conn, follower.user), ~p"/")
    {:ok, outsider_view, _html} = live(log_in_user(conn, outsider.user), ~p"/")
    listen(follower_view, true)
    listen(outsider_view, true)

    record_alert(parcel, "delivered")
    Notifications.wake_browsers(parcel)
    assert_push_event(follower_view, "browser-alerts", %{alerts: [%{title: "Shared books"}]})
    refute_push_event(outsider_view, "browser-alerts", %{})

    record_alert(parcel, "delivered")
    assert {:ok, _} = Tracking.update(owner, parcel.id, %{visibility: :private})
    # A notification was queued while the parcel was shared, but delivery happens now.
    send(follower_view.pid, :browser_alerts_available)
    refute_push_event(follower_view, "browser-alerts", %{})
  end

  test "anonymous users cannot open the alert settings", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(conn, ~p"/settings/devices")
  end

  defp listen(view, enabled),
    do:
      view
      |> element("#browser-alerts")
      |> render_hook("browser-alerts:listen", %{enabled: enabled})

  defp record_alert(parcel, kind) do
    snapshot = Repo.insert!(%Snapshot{parcel_id: parcel.id, response: %{}, successful: true})
    :ok = Notifications.enqueue(parcel, snapshot, [kind], Tracking.now())
  end

  defp complete(claimed, status, now) do
    body = %{"carrier" => "swiss-post", "result" => %{"status" => status, "events" => []}}
    Refresh.complete(claimed, {:ok, body, 200}, now)
  end
end
