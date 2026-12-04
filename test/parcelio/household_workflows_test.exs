defmodule Parcelio.HouseholdWorkflowsTest do
  use Parcelio.DataCase
  import Parcelio.AccountsFixtures
  alias Parcelio.{Repo, Tracking}
  alias Parcelio.Accounts.Scope
  alias Parcelio.Notifications.FollowUpAlerts
  alias Parcelio.Tracking.{Event, FollowUps, ReturnReceipts}

  defp member, do: Scope.for_user(user_fixture(%{role: :member}))
  defp day(offset), do: FollowUps.today() |> Date.add(offset) |> Date.to_iso8601()

  defp parcel(scope, number, attrs \\ %{}) do
    {:ok, p} = Tracking.create(scope, Map.put(attrs, "tracking_number", number))
    p
  end

  defp carrier_update(p, attrs) do
    p = p |> Ecto.Changeset.change(attrs) |> Repo.update!()
    Tracking.broadcast(p)
    p
  end

  test "dispatch reminders start after the promised date and stop as soon as a tracking number is attached" do
    owner = member()
    other = member()
    {:ok, waiting} = FollowUps.waiting(owner, "Headphones", day(-1))
    {:ok, _} = FollowUps.waiting(owner, "Books", day(0))
    FollowUpAlerts.run()
    FollowUpAlerts.run()

    assert %{alerts: [%{body: "Follow up with the shop about Headphones."}]} =
             FollowUpAlerts.feed(owner, 0)

    assert FollowUpAlerts.feed(other, 0).alerts == []
    assert {:error, _} = FollowUps.attach(other, waiting.id, "DISPATCH01")
    assert {:ok, p} = FollowUps.attach(owner, waiting.id, "DISPATCH01")
    assert p.name == "Headphones"
    assert {:error, _} = FollowUps.attach(owner, waiting.id, "DISPATCH02")
    assert [%{title: "Books"}] = FollowUps.list(owner)
    assert FollowUpAlerts.feed(owner, 0).alerts == []
  end

  test "a surprise request shows only the sender and the agreed date to its selected recipient" do
    owner = member()
    helper = member()
    other = member()
    p = parcel(owner, "PRIVATE01", %{"name" => "Surprise florist"})
    assert [_, _] = FollowUps.members(owner)
    assert {:ok, request} = FollowUps.request_receiver(owner, p.id, helper.user.id, day(2))
    assert [%{parcel_id: nil, owner: false, recipient: true} = entry] = FollowUps.list(helper)
    assert entry.title == "A parcel for " <> Parcelio.Accounts.User.display_name(owner.user)
    assert FollowUps.list(other) == []

    carrier_update(p,
      metadata: %{
        "expected_delivery_from" => day(1),
        "expected_delivery" => day(2),
        "merchant" => "Surprise florist"
      }
    )

    assert {:ok, _} = FollowUps.request_receiver(owner, p.id, helper.user.id, day(2), true)
    assert [%{receive_window: window}] = FollowUps.list(helper)
    assert is_binary(window)
    refute window =~ "florist"
    assert Tracking.get(helper, p.id) == nil
    assert {:error, _} = FollowUps.respond(other, request.id, "home")
    FollowUpAlerts.run()
    assert [alert] = FollowUpAlerts.feed(helper, 0).alerts
    refute alert.body =~ p.name
    refute alert.body =~ p.tracking_number
    assert {:ok, _} = FollowUps.respond(helper, request.id, "home")
    assert FollowUpAlerts.feed(helper, 0).alerts == []
    assert [%{state: "home"}] = FollowUps.list(owner)
    assert {:ok, _} = FollowUps.respond(helper, request.id, "received")
    assert [%{state: "received"}] = FollowUps.list(owner)
    assert {:ok, _} = Tracking.update(owner, p.id, %{"visibility" => "household"})
    assert FollowUps.list(owner) == []
  end

  test "collection deadlines follow carrier updates, the manual date and the current claimant" do
    owner = member()
    helper = member()
    p = parcel(owner, "COLLECT01", %{"visibility" => "household"})

    p =
      carrier_update(p,
        stage: "ready_for_pickup",
        metadata: %{"collect_by" => day(3), "pickup_code" => "00727"}
      )

    assert %{code: "00727", deadline: deadline} = Tracking.pickup_details(owner, p)
    assert Date.to_iso8601(deadline) == day(3)
    carrier_update(p, metadata: %{"collect_by" => day(1)})
    FollowUpAlerts.run()
    assert [original] = FollowUpAlerts.feed(owner, 0).alerts
    assert {:ok, _} = Tracking.set_pickup_claim(helper, p.id, true)
    FollowUpAlerts.run()
    assert FollowUpAlerts.message(owner, original.id) == nil
    assert [_] = FollowUpAlerts.feed(helper, 0).alerts
    assert {:error, _} = FollowUps.pickup_date(helper, p.id, day(4))
    assert {:ok, _} = FollowUps.pickup_date(owner, p.id, day(4))
    assert FollowUpAlerts.feed(helper, 0).alerts == []
    carrier_update(p, status: "delivered")
    assert [] = FollowUps.list(helper)
    assert [] = FollowUps.list(owner)
  end

  test "returns retain their evidence independently of the first delivery scan and remind only after delivery" do
    owner = member()
    other = member()
    purchase = parcel(owner, "BOUGHT01")
    {:ok, r} = FollowUps.returned(owner, purchase.id, "RETURN01", nil, day(-1))
    assert [%{id: return_id}] = ReturnReceipts.choices(owner)
    assert return_id == r.id
    assert [] = ReturnReceipts.choices(other)
    jpeg = <<255, 216, 255, 224, 0, 2, 255, 217>>
    assert {:error, _} = ReturnReceipts.save(other, r.id, Base.encode64(jpeg), day(-2))
    assert {:error, _} = ReturnReceipts.save(owner, purchase.id, Base.encode64(jpeg), day(-2))
    assert {:error, _} = ReturnReceipts.save(owner, r.id, "YQ==", day(-2))
    assert {:ok, r} = ReturnReceipts.save(owner, r.id, Base.encode64(jpeg), day(-2))
    assert r.handed_over_on == Date.from_iso8601!(day(-2))
    assert [] == Tracking.events(owner, r.id)
    assert jpeg == ReturnReceipts.read(owner, r.id)
    {:ok, _} = Tracking.update(owner, r.id, %{"visibility" => "household"})
    assert nil == ReturnReceipts.read(other, r.id)
    FollowUpAlerts.run()
    assert [] == FollowUpAlerts.feed(owner, 0).alerts
    carrier_update(r, status: "delivered")
    FollowUpAlerts.run()
    assert [_] = FollowUpAlerts.feed(owner, 0).alerts
    assert [%{id: id, kind: "refund", state: "pending"}] = FollowUps.list(owner)
    assert {:ok, _} = FollowUps.close(owner, id)
    assert [] == FollowUpAlerts.feed(owner, 0).alerts
  end

  test "a split order rolls back on duplicates and counts only boxes visible to each member" do
    owner = member()
    viewer = member()
    parcel(owner, "TAKEN001")
    attrs = %{"tracking_number" => "BOX00001", "visibility" => "household", "name" => "Shelves"}

    assert {:error, _} =
             Tracking.create(owner, Map.put(attrs, "extra_numbers", ["BOX00002", "TAKEN001"]))

    assert [] == Tracking.match_numbers(owner, ["BOX00001", "BOX00002"])

    assert {:ok, p} =
             Tracking.create(owner, Map.put(attrs, "extra_numbers", ["BOX00002", "BOX00003"]))

    [hidden] = Tracking.match_numbers(owner, ["BOX00002"])
    {:ok, hidden} = Tracking.update(owner, hidden.id, %{"visibility" => "private"})
    carrier_update(hidden, status: "delivered")
    assert Tracking.get(owner, p.id).order_progress == "1 of 3 delivered"
    assert Tracking.get(viewer, p.id).order_progress == "0 of 2 delivered"
    assert [] == Tracking.match_numbers(viewer, ["BOX00002"])
  end

  test "two carrier legs share one visible timeline and a missing parcel returns to the active list" do
    owner = member()
    viewer = member()
    p = parcel(owner, "CARRIER01", %{"visibility" => "household"})

    {:ok, _} =
      Tracking.create(owner, %{"same_as" => "CARRIER01", "tracking_number" => "LOCAL002"})

    [leg] = Tracking.legs(owner, p.id)

    for {row, name} <- [{p, "Origin Post"}, {leg, "Local Post"}] do
      carrier_update(row, carrier_name: name)

      Repo.insert!(%Event{
        parcel_id: row.id,
        fingerprint: name,
        description: "Scan",
        data: %{},
        sort_time: "2026-12-02"
      })
    end

    carrier_update(leg, status: "delivered")
    assert [%{id: id}] = Tracking.match_numbers(viewer, ["local-002"])
    assert id == p.id

    assert Enum.map(Tracking.events(viewer, p.id), & &1.source_carrier) == [
             "Local Post",
             "Origin Post"
           ]

    assert [%{id: ^id, status: "delivered"}] = Tracking.list(viewer, :delivered)
    assert {:ok, _} = Tracking.report_missing(viewer, p.id, true)
    assert [%{id: ^id, missing_since: %DateTime{}}] = Tracking.list(viewer, :active)
    assert {:ok, _} = Tracking.report_missing(owner, p.id, false)
    assert [] = Tracking.list(viewer, :active)
    assert {:ok, _} = Tracking.update(owner, p.id, %{"visibility" => "private"})
    assert Tracking.events(viewer, p.id) == []
    assert Tracking.match_numbers(viewer, ["LOCAL002"]) == []
  end
end
