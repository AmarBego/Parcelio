defmodule ParcelioWeb.DeliveryIntelligenceTest do
  use ParcelioWeb.ConnCase
  import Phoenix.LiveViewTest

  alias Parcelio.{DeliveryIntelligence, Repo, Tracking}
  alias Parcelio.DeliveryIntelligence.Work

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
