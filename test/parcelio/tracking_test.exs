defmodule Parcelio.TrackingTest do
  use Parcelio.DataCase

  import Parcelio.AccountsFixtures
  alias Parcelio.{Repo, Tracking}
  alias Parcelio.Tracking.{Cooldown, Parcel, Refresh, Schedule, Snapshot}

  test "tracking numbers and search are scoped to the account" do
    scope = user_scope_fixture()
    other = user_scope_fixture()

    assert {:ok, parcel} =
             Tracking.create(scope, %{
               tracking_number: "99.12.345678.12345678",
               tags: "Books, Home"
             })

    assert {:ok, other_parcel} = Tracking.create(other, %{tracking_number: "991234567812345678"})
    assert {:error, changeset} = Tracking.create(scope, %{tracking_number: "991234567812345678"})
    assert errors_on(changeset).tracking_number
    assert [found] = Tracking.list(scope, :active, "9912345678")
    assert found.id == parcel.id
    assert [] == Tracking.list(scope, :archived, "9912345678")
    assert nil == Tracking.get(scope, other_parcel.id)
    assert {:error, :not_found} = Tracking.delete(scope, other_parcel.id)
  end

  test "delivery activity counts dated scans by local day for the owning account" do
    scope = user_scope_fixture()
    other = user_scope_fixture()
    now = ~U[2026-10-25 08:00:00Z]

    for {owner, number, delivered_at} <- [
          {scope, "ACTIVITY01", ~U[2026-10-24 23:20:00Z]},
          {scope, "ACTIVITY02", ~U[2026-10-18 22:20:00Z]},
          {scope, "ACTIVITY03", ~U[2026-10-18 21:59:00Z]},
          {scope, "ACTIVITY04", nil},
          {other, "ACTIVITY01", ~U[2026-10-25 07:00:00Z]}
        ] do
      {:ok, parcel} = Tracking.create(owner, %{tracking_number: number})

      parcel
      |> Ecto.Changeset.change(status: "delivered", delivered_at: delivered_at)
      |> Repo.update!()
    end

    days = Tracking.recent_deliveries(scope, now)
    assert length(days) == 7
    assert hd(days) == {~D[2026-10-19], 1}
    assert List.last(days) == {~D[2026-10-25], 1}
    assert Enum.sum(Enum.map(days, &elem(&1, 1))) == 2
  end

  test "persists original replies, deduplicates scans, and retains the last good answer after a failure" do
    scope = user_scope_fixture()
    {:ok, parcel} = Tracking.create(scope, %{tracking_number: "TEST1234"})
    now = Tracking.now()
    assert {:ok, %Parcel{} = first_claim} = Refresh.claim_next(now)
    assert {:ok, nil} = Refresh.claim_next(now)

    scan = %{
      "time" => "2026-10-18T11:40:00",
      "local_time" => "2026-10-18T11:40:00",
      "instant" => nil,
      "description" => "Sorting completed",
      "stage" => "in_transit"
    }

    data = %{
      "status" => "in_transit",
      "expected_delivery" => "2026-10-21",
      "events" => [scan]
    }

    assert {:ok, first} = complete(first_claim, data, now)
    interval = first.polling_interval_seconds
    assert DateTime.diff(first.next_refresh_at, now) in interval..(interval + 30)

    assert [%{occurred_at: nil, carrier_time: "2026-10-18T11:40:00"}] =
             Tracking.events(scope, parcel.id)

    assert [%{estimate: %{"to" => "2026-10-21"}}] = Tracking.estimates(scope, parcel.id)

    {:ok, second_claim} = Refresh.claim_next(first.next_refresh_at)

    assert {:ok, second} =
             complete(
               second_claim,
               Map.put(data, "expected_delivery_withdrawn", true)
               |> Map.delete("expected_delivery"),
               first.next_refresh_at
             )

    assert length(Tracking.events(scope, parcel.id)) == 1

    assert [%{estimate: nil}, %{estimate: %{"to" => "2026-10-21"}}] =
             Tracking.estimates(scope, parcel.id)

    {:ok, third_claim} = Refresh.claim_next(second.next_refresh_at)

    failure = %{
      message: "Carrier asked us to wait.",
      retry: 600,
      body: %{"hint" => %{"retryAfterMs" => 600_000}},
      status: 429
    }

    assert {:ok, failed} =
             Refresh.complete(third_claim, {:error, failure}, second.next_refresh_at)

    assert failed.last_synced_at == second.last_synced_at
    assert failed.status == "in_transit"
    assert failed.last_error == failure.message
    assert failed.refresh_after == DateTime.add(second.next_refresh_at, 600, :second)
    assert DateTime.diff(failed.next_refresh_at, failed.refresh_after) in 0..30

    assert [{true, first_reply}, {true, _}, {false, failed_reply}] =
             Repo.all(
               from s in Snapshot,
                 where: s.parcel_id == ^parcel.id,
                 order_by: s.id,
                 select: {s.successful, s.response}
             )

    assert first_reply["result"]["events"] == [scan]
    assert failed_reply == failure.body
  end

  test "confirmed delivery stops routine refresh and archive restoration preserves delivery" do
    scope = user_scope_fixture()
    {:ok, parcel} = Tracking.create(scope, %{tracking_number: "TEST5678"})
    {:ok, claim} = Refresh.claim_next()
    assert {:ok, delivered} = complete(claim, %{"status" => "delivered"}, Tracking.now())
    assert delivered.next_refresh_at == nil
    assert delivered.delivered_at == nil
    assert [result] = Tracking.list(scope, :delivered)
    assert result.id == parcel.id
    assert {:ok, _} = Tracking.archive(scope, parcel.id, true)
    assert {:error, :archived} = Tracking.schedule_refresh(scope, parcel.id)
    assert {:ok, restored} = Tracking.archive(scope, parcel.id, false)
    assert restored.next_refresh_at == nil
    assert {:ok, manually_scheduled} = Tracking.schedule_refresh(scope, parcel.id)
    assert manually_scheduled.next_refresh_at == restored.refresh_after
    assert :ok = Schedule.recalculate()
    assert Tracking.get(scope, parcel.id).next_refresh_at == restored.refresh_after
  end

  test "an expired lease can be reclaimed and its previous result is discarded" do
    scope = user_scope_fixture()
    {:ok, parcel} = Tracking.create(scope, %{tracking_number: "TEST3456"})
    {:ok, abandoned} = Refresh.claim_next()
    {:ok, current} = Refresh.claim_next(abandoned.lease_until)
    assert current.lease_token != abandoned.lease_token
    assert {:ok, nil} = complete(abandoned, %{"status" => "delivered"}, abandoned.lease_until)
    assert {:ok, _} = complete(current, %{"status" => "in_transit"}, abandoned.lease_until)
    assert Tracking.get(scope, parcel.id).status == "in_transit"
  end

  test "recalculates household schedules and keeps the upstream floor on manual requests" do
    scope = user_scope_fixture()
    other = Parcelio.Accounts.Scope.for_user(user_fixture(%{role: :member}))
    assert scope.user.polling_mode == :adaptive
    {:ok, parcel} = Tracking.create(scope, %{tracking_number: "TEST8818"})
    {:ok, claim} = Refresh.claim_next()
    now = Tracking.now()

    assert {:ok, synced} =
             complete(
               claim,
               %{"status" => "in_transit", "current_stage" => "out_for_delivery"},
               now
             )

    assert {:ok, %{polling_mode: :fixed}} = Tracking.set_polling_mode(scope, "fixed")
    fixed = Tracking.get(scope, parcel.id)
    assert fixed.polling_interval_seconds == 3_600
    assert DateTime.diff(fixed.next_refresh_at, now) in 3_600..3_630

    assert {:error, :forbidden} = Tracking.set_polling_mode(other, "adaptive")
    assert Tracking.get(scope, parcel.id).next_refresh_at == fixed.next_refresh_at

    synced = Repo.get!(Parcel, synced.id)
    assert {:ok, _} = synced |> Ecto.Changeset.change(next_refresh_at: now) |> Repo.update()
    assert :ok = Schedule.recalculate()
    assert Tracking.get(scope, parcel.id).next_refresh_at == fixed.next_refresh_at

    assert {:ok, manual} = Tracking.schedule_refresh(scope, parcel.id)
    assert manual.next_refresh_at == DateTime.add(now, 600, :second)
    assert {:ok, nil} = Refresh.claim_next(DateTime.add(now, 599, :second))
    assert :ok = Schedule.recalculate()
    assert Tracking.get(scope, parcel.id).next_refresh_at == manual.next_refresh_at
  end

  test "a rate-limited carrier waits across parcels, and a sidecar hold delays every parcel" do
    scope = user_scope_fixture()

    {:ok, first} =
      Tracking.create(scope, %{tracking_number: "TEST9911", carrier_override: "swiss-post"})

    {:ok, second} =
      Tracking.create(scope, %{tracking_number: "TEST9933", carrier_override: "swiss-post"})

    {:ok, other} = Tracking.create(scope, %{tracking_number: "TEST9944", carrier_override: "dhl"})
    now = Tracking.now()

    assert {:ok, %{id: id} = claim} = Refresh.claim_next(now)
    assert id == first.id

    limit = %{
      carrier: "swiss-post",
      status: 429,
      retry: 900,
      message: "Carrier limit",
      body: %{"hint" => %{"kind" => "rate_limited"}}
    }

    assert {:ok, failed} = Refresh.complete(claim, {:error, limit}, now)
    assert failed.refresh_after == DateTime.add(now, 900, :second)
    assert {:ok, _} = Tracking.delete(scope, first.id)
    assert Cooldown.retry_at("swiss-post") == failed.refresh_after

    assert {:ok, %{id: id} = claim} = Refresh.claim_next(now)
    assert id == other.id
    sidecar = %{limit | retry: 120, body: %{}} |> Map.put(:sidecar_limited, true)
    assert {:ok, _} = Refresh.complete(claim, {:error, sidecar}, now)
    {:ok, late} = Tracking.create(scope, %{tracking_number: "TEST9966", carrier_override: "ups"})

    assert {:ok, nil} = Refresh.claim_next(DateTime.add(now, 119, :second))
    assert {:ok, %{id: id}} = Refresh.claim_next(DateTime.add(now, 120, :second))
    assert id == late.id

    assert {:ok, manual} = Tracking.schedule_refresh(scope, second.id)
    assert manual.next_refresh_at == DateTime.add(now, 900, :second)
  end

  test "returned parcels stop even when the carrier status is an exception" do
    scope = user_scope_fixture()
    {:ok, parcel} = Tracking.create(scope, %{tracking_number: "TEST7711"})
    {:ok, claim} = Refresh.claim_next()

    assert {:ok, returned} =
             complete(
               claim,
               %{"current_stage" => "returned", "status" => "exception"},
               Tracking.now()
             )

    assert returned.next_refresh_at == nil
    assert returned.polling_interval_seconds == nil
    assert {:ok, _} = Tracking.archive(scope, parcel.id, true)
    assert {:ok, restored} = Tracking.archive(scope, parcel.id, false)
    assert restored.next_refresh_at == nil
  end

  defp complete(claim, result, timestamp) do
    body = %{
      "carrier" => "swiss-post",
      "result" => result,
      "source" => "swiss-post",
      "attempts" => []
    }

    Refresh.complete(claim, {:ok, body, 200}, timestamp)
  end
end
