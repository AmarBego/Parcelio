defmodule ParcelioWeb.ParcelLive.ShowTest do
  use ParcelioWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Parcelio.{Repo, Tracking}
  alias Parcelio.Tracking.{Event, Time}

  setup :register_and_log_in_user

  test "pickup places directions, a concealed code and the shared claim above tracking", %{
    conn: conn,
    scope: scope
  } do
    parcel =
      parcel(scope, %{
        stage: "ready_for_pickup",
        visibility: :household,
        metadata: %{"pickup_point" => "Test & Main", "pickup_code" => "00123"}
      })

    {:ok, view, _} = live(conn, ~p"/parcels/#{parcel.id}")

    assert has_element?(
             view,
             "#parcel-pickup #pickup-directions[href*='Test%20%26%20Main'], #parcel-pickup #pickup-directions[href*='Test+%26+Main']"
           )

    assert has_element?(view, "#pickup-code:not([open]) .pickup-code", "00123")

    view
    |> form("#parcel-pickup #work-pickup-#{parcel.id}", work: %{date: "2027-01-03"})
    |> render_submit()

    assert has_element?(view, "#parcel-pickup .pickup-deadline time[datetime='2027-01-03']")
    view |> element("#claim-pickup") |> render_click()
    assert has_element?(view, "#release-pickup")
    view |> element("#release-pickup") |> render_click()
    assert has_element?(view, "#claim-pickup")
  end

  test "a delivered parcel keeps support details beside its status and returns beside its actions",
       %{conn: conn, scope: scope} do
    parcel = parcel(scope, %{name: "Reading lamp", status: "delivered", stage: "delivered"})
    {:ok, view, _} = live(conn, ~p"/parcels/#{parcel.id}")

    assert has_element?(view, "#parcel-tools #track-return summary")

    assert has_element?(
             view,
             "#parcel-tools #share-delivery-update #share-parcel-name:not([checked])"
           )

    refute has_element?(view, "#support-details")
    view |> element("#missing-delivery #report-missing") |> render_click()
    assert has_element?(view, "#parcel-record #support-details", parcel.tracking_number)
    view |> element("#resolve-missing") |> render_click()
    refute has_element?(view, "#support-details")
  end

  test "a household viewer can share an update and see the pickup deadline", %{scope: scope} do
    parcel =
      parcel(scope, %{
        visibility: :household,
        stage: "ready_for_pickup",
        metadata: %{"pickup_deadline" => "2027-01-03"}
      })

    viewer = Parcelio.AccountsFixtures.user_fixture(%{role: :member})
    {:ok, view, _} = build_conn() |> log_in_user(viewer) |> live(~p"/parcels/#{parcel.id}")

    assert has_element?(view, "#parcel-pickup .pickup-deadline time[datetime='2027-01-03']")
    assert has_element?(view, "#parcel-tools #share-delivery-update")
    refute has_element?(view, "#collection-deadline")
    refute has_element?(view, "#track-return")
    refute has_element?(view, "#request-receiver")
  end

  test "a missed estimate stays visible while a failed refresh preserves carrier scans", %{
    conn: conn,
    scope: scope
  } do
    now = Tracking.now()

    parcel =
      parcel(scope, %{
        stage: "in_transit",
        metadata: %{"expected_delivery" => "2020-01-08", "latest_location" => "Zürich"},
        last_synced_at: now,
        last_error: "Raw carrier failure",
        next_refresh_at: DateTime.add(now, 600)
      })

    event =
      Repo.insert!(%Event{
        parcel_id: parcel.id,
        fingerprint: "carrier-scan",
        description: "Carrier scan",
        carrier_time: "2020-01-08T15:38:12",
        sort_time: "2020-01-08T15:38:12",
        data: %{"original_description" => "Sorting and forwarding"}
      })

    {:ok, view, _} = live(conn, ~p"/parcels/#{parcel.id}")

    assert has_element?(view, "#delivery-headline", "Estimate missed")
    assert has_element?(view, "#carrier-estimate", "8 January 2020")
    assert has_element?(view, "#latest-confirmed-scan", "Sorting and forwarding")
    assert has_element?(view, "#latest-confirmed-scan", "carrier local time")
    assert has_element?(view, "#refresh-error", "Couldn’t update tracking")
    refute has_element?(view, "#refresh-error", "Raw carrier failure")
    assert has_element?(view, "#parcel-synchronization dd", "Raw carrier failure")

    assert has_element?(
             view,
             "#tracking-date-2020-01-08 + #events-#{event.id} .scan-title",
             "Sorting and forwarding"
           )

    assert has_element?(view, "#events-#{event.id} .carrier-clock", "Carrier time")
    assert has_element?(view, "#shipment-details-title")
  end

  test "the relative estimate is separate from the exact calendar date", %{
    conn: conn,
    scope: scope
  } do
    tomorrow = Tracking.now() |> Time.localize() |> DateTime.to_date() |> Date.add(1)

    parcel =
      parcel(scope, %{
        stage: "in_transit",
        metadata: %{
          "destination_timezone" => Time.display_zone(),
          "expected_delivery" => Date.to_iso8601(tomorrow)
        }
      })

    {:ok, view, _} = live(conn, ~p"/parcels/#{parcel.id}")

    assert has_element?(view, "#delivery-expectation .expectation-date", ~r/^Tomorrow$/)

    assert has_element?(
             view,
             "#delivery-expectation .expectation-exact",
             Calendar.strftime(tomorrow, "%A, %-d %B")
           )

    assert has_element?(view, "#delivery-expectation .expectation-carrier", "Carrier estimate")
  end

  test "a growing timeline keeps the recent scans visible and earlier scans available", %{
    conn: conn,
    scope: scope
  } do
    parcel = parcel(scope, %{})

    scans =
      for minute <- 0..13 do
        scan(parcel, minute)
      end

    [first | _] = scans
    {:ok, view, _} = live(conn, ~p"/parcels/#{parcel.id}")

    assert has_element?(view, "#tracking-events #events-#{first.id}")
    refute has_element?(view, "#earlier-tracking")

    latest = scan(parcel, 14)
    send(view.pid, {:parcel_changed, parcel.id})

    assert has_element?(view, "#tracking-events #events-#{latest.id}.latest-scan")
    assert has_element?(view, "#earlier-tracking:not([open]) summary", "Earlier updates (5)")
    assert has_element?(view, "#earlier-tracking-events #events-#{first.id}")
    refute has_element?(view, "#tracking-events #events-#{first.id}")
  end

  test "a queued refresh keeps the last carrier information visible", %{conn: conn, scope: scope} do
    now = Tracking.now()
    parcel = parcel(scope, %{stage: "in_transit", last_synced_at: now})
    {:ok, view, _} = live(conn, ~p"/parcels/#{parcel.id}")

    view |> element("#refresh-parcel") |> render_click()

    assert has_element?(view, ~s(#refresh-parcel[aria-disabled="true"]))
    assert has_element?(view, "#refresh-status", "Refresh scheduled")
    assert has_element?(view, "#delivery-expectation .shipment-status", "On its way")
  end

  test "delivered detail uses the recorded date and retains the list origin during editing", %{
    conn: conn,
    scope: scope
  } do
    now = Tracking.now()

    parcel =
      parcel(scope, %{
        status: "delivered",
        delivered_at: now,
        metadata: %{"expected_delivery" => "2020-01-08"}
      })

    {:ok, view, _} = live(conn, ~p"/parcels/#{parcel.id}?from=active")

    assert has_element?(view, ~s(#back-to-shipments[href="/"]))
    assert has_element?(view, "#delivery-expectation-title", "Delivered")
    assert has_element?(view, "#delivery-expectation .expectation-exact", Time.display(now))
    refute has_element?(view, "#delivery-expectation", "2020")

    view |> element("#edit-parcel") |> render_click()
    assert_patch(view, ~p"/parcels/#{parcel.id}/edit?from=active")

    view |> form("#edit-parcel-form", parcel: %{name: "Bicycle lights"}) |> render_submit()
    assert_patch(view, ~p"/parcels/#{parcel.id}?from=active")
    assert has_element?(view, "#parcel-title", "Bicycle lights")
  end

  test "the edit picker preserves a retired carrier ID, accepts a suggestion and can return to detection",
       %{conn: conn, scope: scope} do
    parcel =
      parcel(scope, %{
        carrier_override: "retired-carrier",
        carrier_candidates: %{"choices" => ["swiss-post"]}
      })

    {:ok, view, _} = live(conn, ~p"/parcels/#{parcel.id}/edit")
    assert has_element?(view, "#parcel_carrier_override[value=retired-carrier]")
    assert has_element?(view, "#pick-carrier-swiss-post", "Swiss Post")

    view
    |> form("#edit-parcel-form")
    |> render_change(%{"parcel" => %{"carrier_override" => "swiss-post"}})

    assert has_element?(
             view,
             "#parcel_carrier_override-picker[data-value=swiss-post][data-label='Swiss Post']"
           )

    view |> form("#edit-parcel-form") |> render_submit(%{"parcel" => %{"carrier_override" => ""}})
    assert is_nil(Tracking.get(scope, parcel.id).carrier_override)
  end

  test "archived parcels retain their record with a restore action and no refresh", %{
    conn: conn,
    scope: scope
  } do
    parcel = parcel(scope, %{archived_at: Tracking.now(), stage: "in_transit"})
    {:ok, view, _} = live(conn, ~p"/parcels/#{parcel.id}?from=archived")

    refute has_element?(view, "#refresh-parcel")
    assert has_element?(view, "#archive-parcel", "Restore from archive")
    assert has_element?(view, "#delivery-expectation .shipment-status", "On its way")

    view |> element("#archive-parcel") |> render_click()
    assert has_element?(view, "#refresh-parcel")
    assert has_element?(view, ~s(#back-to-shipments[href="/archived"]))
  end

  defp scan(parcel, minute) do
    at = NaiveDateTime.add(~N[2026-11-10 11:00:00], minute, :minute)
    time = NaiveDateTime.to_iso8601(at)

    Repo.insert!(%Event{
      parcel_id: parcel.id,
      fingerprint: "scan-#{minute}",
      description: "Carrier update #{minute}",
      carrier_time: time,
      sort_time: time,
      data: %{}
    })
  end

  defp parcel(scope, attrs) do
    {:ok, parcel} = Tracking.create(scope, %{tracking_number: "DEMO-DETAIL"})
    parcel |> Ecto.Changeset.change(attrs) |> Repo.update!()
  end
end
