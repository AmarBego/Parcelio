defmodule Parcelio.NotificationsTest do
  use Parcelio.DataCase
  import Parcelio.AccountsFixtures

  alias Parcelio.{Notifications, Repo, Tracking}
  alias Parcelio.Notifications.{Delivery, Notification}
  alias Parcelio.Tracking.Refresh

  test "push endpoints belong to one account and reject unapproved hosts" do
    scope = user_scope_fixture()
    other = user_scope_fixture()
    attrs = subscription_attrs("https://fcm.googleapis.com/fcm/send/test-endpoint")

    assert {:error, :invalid_subscription} =
             Notifications.register_device(scope, %{
               attrs
               | "endpoint" => "https://127.0.0.1/private"
             })

    assert {:ok, device} = Notifications.register_device(scope, attrs)
    assert {:ok, updated} = Notifications.register_device(scope, Map.put(attrs, "label", "Phone"))
    assert updated.id == device.id
    assert {:error, :already_registered} = Notifications.register_device(other, attrs)
    assert {:error, :not_found} = Notifications.remove_device(other, device.id)
    assert {:ok, _} = Notifications.remove_device(scope, device.id)
  end

  test "enqueues one update per device when a scan repeats" do
    previous = Application.get_env(:web_push_ex, :vapid)
    {public, private} = :crypto.generate_key(:ecdh, :prime256v1)

    Application.put_env(:web_push_ex, :vapid,
      public_key: encode(public),
      private_key: encode(private),
      subject: "mailto:push@example.com"
    )

    on_exit(fn -> Application.put_env(:web_push_ex, :vapid, previous) end)

    scope = user_scope_fixture()

    assert {:ok, _} =
             Notifications.save_preferences(scope, %{"events" => "true", "delivered" => "true"})

    assert {:ok, _} =
             Notifications.register_device(
               scope,
               subscription_attrs("https://fcm.googleapis.com/fcm/send/test-one")
             )

    assert {:ok, _} =
             Notifications.register_device(
               scope,
               subscription_attrs("https://web.push.apple.com/test-two")
             )

    {:ok, _} = Tracking.create(scope, %{tracking_number: "TEST4321"})
    now = Tracking.now()
    {:ok, first} = Refresh.claim_next(now)
    assert {:ok, parcel} = complete(first, "in_transit", [], now)
    assert Repo.aggregate(Notification, :count) == 0

    {:ok, second} = Refresh.claim_next(parcel.next_refresh_at)

    scans = [
      %{"instant" => "2026-11-23T16:45:00Z", "description" => "Shipped", "stage" => "in_transit"}
    ]

    parent = self()

    probe =
      start_supervised!(
        {Task,
         fn ->
           receive do
             :notifications ->
               send(parent, {:notification_wake, Repo.aggregate(Notification, :count)})
           end
         end}
      )

    Process.register(probe, Parcelio.Tracking.Scheduler)
    Tracking.subscribe(scope)

    assert {:ok, parcel} = complete(second, "in_transit", scans, parcel.next_refresh_at)
    parcel_id = parcel.id
    assert_receive {:parcel_changed, ^parcel_id}
    assert_receive {:notification_wake, 1}
    assert Repo.aggregate(Notification, :count) == 1
    assert Repo.aggregate(Delivery, :count) == 2

    {:ok, third} = Refresh.claim_next(parcel.next_refresh_at)
    assert {:ok, _} = complete(third, "in_transit", scans, parcel.next_refresh_at)
    assert Repo.aggregate(Notification, :count) == 1
    assert Repo.aggregate(Delivery, :count) == 2

    previous_options = Req.default_options()
    on_exit(fn -> Req.default_options(previous_options) end)

    Req.default_options(adapter: __MODULE__)

    assert :delivered = Notifications.deliver_next()
    assert :delivered = Notifications.deliver_next()
    assert :idle = Notifications.deliver_next()
    assert Repo.aggregate(from(d in Delivery, where: not is_nil(d.sent_at)), :count) == 2
  end

  def run(request) do
    assert ["aes128gcm"] = Req.Request.get_header(request, "content-encoding")
    assert ["vapid t=" <> _jwt] = Req.Request.get_header(request, "authorization")
    assert is_binary(request.body)
    assert :binary.match(request.body, "Parcelio") == :nomatch
    {request, Req.Response.new(status: 201)}
  end

  test "one shared tracking result queues separate recipient alerts and private access cancels followers" do
    previous = Application.get_env(:web_push_ex, :vapid)
    {public, private} = :crypto.generate_key(:ecdh, :prime256v1)

    Application.put_env(:web_push_ex, :vapid,
      public_key: encode(public),
      private_key: encode(private),
      subject: "mailto:push@example.com"
    )

    on_exit(fn -> Application.put_env(:web_push_ex, :vapid, previous) end)

    owner = user_scope_fixture()
    follower = user_scope_fixture()
    unfollowed = user_scope_fixture()
    assert {:ok, _} = Notifications.save_preferences(owner, %{"events" => "true"})
    assert {:ok, _} = Notifications.save_preferences(follower, %{"events" => "false"})
    assert {:ok, _} = Notifications.save_preferences(unfollowed, %{"events" => "true"})

    for {name, scope} <- [{"owner", owner}, {"follower", follower}, {"unfollowed", unfollowed}] do
      assert {:ok, _} =
               Notifications.register_device(
                 scope,
                 subscription_attrs("https://fcm.googleapis.com/fcm/send/#{name}")
               )
    end

    assert {:ok, parcel} =
             Tracking.create(owner, %{tracking_number: "TESTSHARED42", visibility: :household})

    assert {:ok, _} = Tracking.follow(follower, parcel.id, true)
    assert {:ok, _} = Tracking.follow(unfollowed, parcel.id, true)
    assert {:ok, nil} = Tracking.follow(unfollowed, parcel.id, false)
    assert {:ok, _} = Tracking.save_follow_preferences(follower, parcel.id, %{"events" => "on"})

    now = Tracking.now()
    assert {:ok, claim} = Refresh.claim_next(now)
    assert {:ok, first} = complete(claim, "in_transit", [], now)
    assert {:ok, claim} = Refresh.claim_next(first.next_refresh_at)

    scans = [
      %{"description" => "Sorted", "stage" => "in_transit", "instant" => "2026-11-23T16:45:00Z"}
    ]

    assert {:ok, updated} = complete(claim, "in_transit", scans, first.next_refresh_at)
    assert length(Tracking.events(owner, updated.id)) == 1
    assert Tracking.events(owner, updated.id) == Tracking.events(follower, updated.id)

    recipients = Repo.all(Notification) |> MapSet.new(& &1.user_id)
    assert recipients == MapSet.new([owner.user.id, follower.user.id])
    assert Repo.aggregate(Delivery, :count) == 2

    snapshot =
      Repo.get!(Tracking.Snapshot, Repo.one!(from n in Notification, limit: 1).snapshot_id)

    assert :ok = Notifications.enqueue(updated, snapshot, ["events"], now)
    assert Repo.aggregate(Delivery, :count) == 2

    assert {:ok, _} = Tracking.update(owner, updated.id, %{visibility: :private})
    refute Tracking.following(follower, updated)
    assert Tracking.events(follower, updated.id) == []
    assert [] = Tracking.list(follower, :active)
    assert Repo.aggregate(Delivery, :count) == 1
  end

  defp subscription_attrs(endpoint) do
    {public, _private} = :crypto.generate_key(:ecdh, :prime256v1)

    %{
      "endpoint" => endpoint,
      "keys" => %{"p256dh" => encode(public), "auth" => encode(:crypto.strong_rand_bytes(16))}
    }
  end

  defp encode(value), do: Base.url_encode64(value, padding: false)

  defp complete(claim, status, events, timestamp) do
    body = %{"carrier" => "swiss-post", "result" => %{"status" => status, "events" => events}}
    Refresh.complete(claim, {:ok, body, 200}, timestamp)
  end
end
