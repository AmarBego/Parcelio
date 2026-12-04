defmodule ParcelioWeb.DeliveryIntelligenceTest do
  use ParcelioWeb.ConnCase
  import Phoenix.LiveViewTest

  alias Parcelio.{DeliveryIntelligence, Repo, Tracking}
  alias Parcelio.DeliveryIntelligence.Work

  test "only a current assessment can lead a future carrier estimate", context do
    %{conn: conn, scope: scope} = register_and_log_in_user(context)
    now = Tracking.now()
    tomorrow = DateTime.to_date(now) |> Date.add(1) |> Date.to_iso8601()
    {:ok, parcel} = Tracking.create(scope, %{tracking_number: "TEST-UNCERTAIN"})

    parcel
    |> Ecto.Changeset.change(
      metadata: %{"expected_delivery" => tomorrow, "destination_timezone" => "Etc/UTC"}
    )
    |> Repo.update!()

    {:ok, _} = DeliveryIntelligence.save_settings(scope, %{"mode" => "local"}, now)
    assert :worked = Work.run_next(Tracking.now())
    assessment = DeliveryIntelligence.latest(parcel.id)
    assessment |> Ecto.Changeset.change(verdict: "uncertain") |> Repo.update!()

    {:ok, view, _} = live(conn, ~p"/parcels/#{parcel.id}")
    assert has_element?(view, "#delivery-headline", "Delivery date uncertain")
    assert has_element?(view, "#carrier-estimate", "Carrier estimate · Tomorrow")
    refute has_element?(view, "#assessment-current .assessment-verdict")

    assessment |> Ecto.Changeset.change(fresh_until: DateTime.add(now, -1)) |> Repo.update!()
    send(view.pid, {:update_delivery_display, parcel.id})
    refute has_element?(view, "#delivery-headline")
    assert has_element?(view, "#delivery-expectation .expectation-date", "Tomorrow")
    assert has_element?(view, "#assessment-freshness")
  end

  test "shipment details show local history and escape stored assessment text", context do
    %{conn: conn, scope: scope} = register_and_log_in_user(context)
    now = Tracking.now()
    {:ok, parcel} = Tracking.create(scope, %{tracking_number: "TEST-DELIVERY123"})

    parcel
    |> Ecto.Changeset.change(metadata: %{"expected_delivery" => "2020-01-01"})
    |> Repo.update!()

    {:ok, view, _} = live(conn, ~p"/parcels/#{parcel.id}")
    refute has_element?(view, "#parcel-assessment")

    assert {:ok, _} = DeliveryIntelligence.save_settings(scope, %{"mode" => "local"}, now)
    assert :worked = Work.run_next(Tracking.now())

    parcel.id
    |> DeliveryIntelligence.latest()
    |> Ecto.Changeset.change(summary: "<img id=assessment-injected>Delivery estimate")
    |> Repo.update!()

    {:ok, view, _} = live(conn, ~p"/parcels/#{parcel.id}")
    assert has_element?(view, "#assessment-current p", "<img id=assessment-injected>")
    assert has_element?(view, "#assessment-history li")
    assert has_element?(view, "#reassess-parcel")
    refute has_element?(view, "#assessment-injected")
  end
end
