defmodule ParcelioWeb.ParcelLive.IndexTest do
  use ParcelioWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Parcelio.{Repo, Tracking}
  alias Parcelio.Tracking.Time

  setup :register_and_log_in_user

  test "a member can save a promised dispatch date then attach its parcel from the overview", %{
    conn: conn,
    scope: scope
  } do
    {:ok, view, _} = live(conn, ~p"/parcels/new")
    assert has_element?(view, "#entry-tracking:not([hidden]) #parcel_tracking_number")
    assert has_element?(view, "#entry-waiting[hidden]")
    view |> element("#entry-mode-waiting") |> render_click()
    assert has_element?(view, "#entry-waiting:not([hidden]) #waiting-order")
    assert has_element?(view, "#entry-mode-waiting[aria-pressed=true]")
    assert has_element?(view, "#entry-tracking[hidden]")

    view
    |> form("#waiting-order", work: %{name: "Headphones", date: "2026-12-04"})
    |> render_submit()

    [%{id: id}] = Parcelio.Tracking.FollowUps.list(scope)
    {:ok, overview, _} = live(conn, ~p"/")
    assert has_element?(overview, "#follow-up-list #follow-up-#{id} time[datetime='2026-12-04']")

    overview
    |> form("#follow-up-#{id} form[id^='work-attach-']", work: %{number: "POST00123"})
    |> render_submit()

    [parcel] = Tracking.list(scope, :active)
    assert_redirect(overview, ~p"/parcels/#{parcel.id}")
    assert [] == Parcelio.Tracking.FollowUps.list(scope)
  end

  test "ready parcels and recipient actions have distinct groups even on a small overview", %{
    conn: conn,
    scope: scope
  } do
    pickup =
      parcel(scope, "COLLECT01", %{
        stage: "ready_for_pickup",
        metadata: %{"expected_delivery" => "2020-01-02"}
      })

    {:ok, view, _} = live(conn, ~p"/")
    assert has_element?(view, "#shipment-group-pickup + #shipment-#{pickup.id}")
    refute has_element?(view, "#shipment-#{pickup.id} .shipment-alert")
    refute has_element?(view, "#shipment-#{pickup.id} .shipment-date")

    action =
      parcel(scope, "CUSTOMS01", %{
        stage: "customs",
        metadata: %{"recipient_action" => "documents"}
      })

    {:ok, view, _} = live(conn, ~p"/")
    assert has_element?(view, "#shipment-group-pickup + #shipment-#{pickup.id}")

    assert has_element?(
             view,
             "#shipment-group-action + #shipment-#{action.id} .shipment-alert",
             "Send customs documents"
           )

    refute has_element?(view, "#shipment-group-attention")
  end

  test "an exception expected today appears once under Needs attention", %{
    conn: conn,
    scope: scope
  } do
    today = Tracking.now() |> Time.localize() |> DateTime.to_date() |> Date.to_iso8601()

    late =
      parcel(scope, "DEMO-EXCEPTION", %{
        stage: "exception",
        metadata: %{"expected_delivery" => today}
      })

    on_time =
      parcel(scope, "DEMO-OUT", %{
        stage: "out_for_delivery",
        metadata: %{"expected_delivery" => today}
      })

    waiting = parcel(scope, "DEMO-WAIT", %{})

    {:ok, view, _} = live(conn, ~p"/")

    assert has_element?(view, "#shipment-group-attention + #shipment-#{late.id}")
    assert has_element?(view, "#shipment-group-today + #shipment-#{on_time.id}")
    assert has_element?(view, "#shipment-group-waiting + #shipment-#{waiting.id}")
    refute has_element?(view, "#shipment-group-upcoming")
    refute has_element?(view, "#shipment-#{waiting.id} .shipment-code")
    assert has_element?(view, "#shipment-#{waiting.id} .shipment-name", "DEMO-WAIT")
  end

  test "search and filter empty states differ, and opening Add parcel keeps the search", %{
    conn: conn,
    scope: scope
  } do
    shipment = parcel(scope, "DEMO-COFFEE", %{name: "Coffee beans", stage: "in_transit"})
    {:ok, view, _} = live(conn, ~p"/")

    view |> form("#shipment-filters", filter: %{query: "tea"}) |> render_change()
    assert has_element?(view, "#shipment-empty h2", "No shipments match your search")

    view
    |> form("#shipment-filters", filter: %{query: "coffee", stage: "exception"})
    |> render_change()

    assert has_element?(view, "#shipment-empty h2", "No shipments match these filters")

    view |> form("#shipment-filters", filter: %{query: "coffee", stage: ""}) |> render_change()
    view |> element("#add-parcel") |> render_click()
    assert_patch(view, ~p"/parcels/new")
    assert has_element?(view, "#new-parcel-form")
    assert has_element?(view, "#shipment-#{shipment.id}")

    view |> element("#new-parcel-form a", "Cancel") |> render_click()
    assert_patch(view, ~p"/")
    assert has_element?(view, ~s(#filter_query[value="coffee"]))
  end

  test "a duplicate tracking number remains in the add form with an inline error", %{
    conn: conn,
    scope: scope
  } do
    parcel(scope, "DEMO-DUPLICATE", %{})
    {:ok, view, _} = live(conn, ~p"/parcels/new")

    view
    |> form("#new-parcel-form", parcel: %{tracking_number: "DEMO-DUPLICATE"})
    |> render_submit()

    assert has_element?(view, "#parcel_tracking_number-errors", "is already in your shipments")
  end

  test "the first parcel can be added with a previously unused carrier from the directory", %{
    conn: conn,
    scope: scope
  } do
    assert Tracking.list(scope, :active) == []
    {:ok, view, _} = live(conn, ~p"/parcels/new")
    assert has_element?(view, "#parcel_carrier_override[role=combobox]")

    assert has_element?(
             view,
             "#parcel_carrier_override-picker[data-directory='/carriers/directory']"
           )

    refute has_element?(view, "#new-parcel-form details #parcel_carrier_override")
    refute has_element?(view, "#new-parcel-form select[name='parcel[carrier_override]']")
    refute has_element?(view, "#parcel_carrier_override-options [role=option]")

    form(view, "#new-parcel-form", parcel: %{tracking_number: "CARRIERTEST01"})
    |> render_submit(%{"parcel" => %{"carrier_override" => "yamato"}})

    assert [%{carrier_override: "yamato"}] = Tracking.list(scope, :active)
  end

  test "an unknown carrier handoff keeps both tracking numbers available for correction", %{
    conn: conn
  } do
    {:ok, view, _} = live(conn, ~p"/parcels/new")

    view
    |> form("#new-parcel-form",
      parcel: %{tracking_number: "LOCAL-TRACKING", same_as: "ORIGINAL-TRACKING"}
    )
    |> render_submit()

    assert has_element?(view, "#parcel_tracking_number-errors")
    assert has_element?(view, "#parcel_tracking_number[value='LOCAL-TRACKING']")
    assert has_element?(view, "#new-parcel-form-original-number[value='ORIGINAL-TRACKING']")
  end

  defp parcel(scope, number, attrs) do
    {:ok, parcel} = Tracking.create(scope, %{tracking_number: number})
    parcel |> Ecto.Changeset.change(attrs) |> Repo.update!()
  end
end
