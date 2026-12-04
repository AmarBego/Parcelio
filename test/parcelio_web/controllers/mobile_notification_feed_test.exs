defmodule ParcelioWeb.MobileNotificationFeedTest do
  use ParcelioWeb.ConnCase

  import Parcelio.AccountsFixtures

  alias Parcelio.{Notifications, Repo, Tracking}
  alias Parcelio.Accounts.MobileDevices
  alias Parcelio.Notifications.Delivery
  alias Parcelio.Tracking.Snapshot

  setup do
    previous = Application.get_env(:web_push_ex, :vapid)
    Application.delete_env(:web_push_ex, :vapid)
    on_exit(fn -> Application.put_env(:web_push_ex, :vapid, previous) end)
    :ok
  end

  test "requires a device and validates the cursor before reading alerts" do
    assert %{"error" => "device_unauthorized"} =
             build_conn() |> get(~p"/api/v1/notifications") |> json_response(401)

    scope = user_scope_fixture()
    token = pair(scope)

    for invalid <- ["-1", "nope", "9223372036854775808"] do
      assert %{"error" => "invalid_cursor"} =
               api(token) |> get(~p"/api/v1/notifications?after=#{invalid}") |> json_response(400)
    end

    assert %{"cursor" => 0, "alerts" => []} = feed(token)
    assert [%{id: id}] = MobileDevices.list(scope)
    assert :ok = MobileDevices.revoke(scope, id)

    assert %{"error" => "device_unauthorized"} =
             api(token) |> get(~p"/api/v1/notifications") |> json_response(401)
  end

  test "records alerts without VAPID, starts at the latest cursor and coalesces updates per parcel" do
    scope = user_scope_fixture()
    token = pair(scope)

    assert {:ok, _} =
             Notifications.save_preferences(scope, %{"events" => "true", "delivered" => "true"})

    {:ok, parcel} =
      Tracking.create(scope, %{
        tracking_number: "POLLTEST001",
        name: "Hiking boots",
        merchant: "Alpine Outfitters",
        carrier_override: "swiss-post"
      })

    {:ok, another} =
      Tracking.create(scope, %{tracking_number: "POLLTEST002", merchant: "Bookshop"})

    {:ok, expired} = Tracking.create(scope, %{tracking_number: "POLLTEST003"})
    old = DateTime.add(Tracking.now(), -25, :hour)
    queue(expired, "events", old)
    queue(parcel, "events")

    assert %{"cursor" => start, "alerts" => []} = feed(token)
    assert start > 0
    assert %{"cursor" => ^start, "alerts" => []} = feed(token, start)

    queue(parcel, "events")
    queue(another, "events")
    queue(parcel, "delivered")

    conn = api(token) |> get(~p"/api/v1/notifications?after=#{start}")
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    assert %{"cursor" => latest, "alerts" => [other, delivered]} = json_response(conn, 200)
    assert other["parcel_id"] == another.id
    assert other["title"] == "Bookshop"

    assert delivered == %{
             "id" => latest,
             "parcel_id" => parcel.id,
             "title" => "Hiking boots",
             "body" => "Delivered · Alpine Outfitters · Swiss Post"
           }

    assert %{"cursor" => ^latest, "alerts" => []} = feed(token, latest)
    assert Repo.aggregate(Delivery, :count) == 0
    refute Notifications.enabled?()

    assert %{"alerts" => [%{"body" => "New tracking scans"}, ^delivered]} =
             feed(token, 0)
  end

  test "uses the carrier for an unnamed shipment without including its tracking number" do
    scope = user_scope_fixture()
    token = pair(scope)
    assert {:ok, _} = Notifications.save_preferences(scope, %{"delivered" => "true"})

    {:ok, parcel} =
      Tracking.create(scope, %{
        tracking_number: "POLLTEST004",
        carrier_override: "swiss-post"
      })

    queue(parcel, "delivered")

    assert %{"alerts" => [%{"title" => "Swiss Post", "body" => "Delivered"}]} = feed(token, 0)
  end

  test "checks current follow status, parcel visibility, and preferences at pickup" do
    owner = user_scope_fixture()
    follower = user_scope_fixture()
    other = user_scope_fixture()
    owner_token = pair(owner)
    follower_token = pair(follower)
    other_token = pair(other)

    for scope <- [owner, follower],
        do: Notifications.save_preferences(scope, %{"events" => "true"})

    {:ok, shared} =
      Tracking.create(owner, %{tracking_number: "POLLSHARE01", visibility: :household})

    assert {:ok, _} = Tracking.follow(follower, shared.id, true)
    queue(shared, "events")
    assert %{"alerts" => [%{"parcel_id" => id}]} = feed(follower_token, 0)
    assert id == shared.id
    assert %{"alerts" => []} = feed(other_token, 0)

    assert {:ok, _} = Notifications.save_preferences(follower, %{"events" => "false"})
    assert %{"alerts" => []} = feed(follower_token, 0)

    assert {:ok, _} = Notifications.save_preferences(follower, %{"events" => "true"})
    assert {:ok, nil} = Tracking.follow(follower, shared.id, false)
    assert %{"alerts" => []} = feed(follower_token, 0)

    assert {:ok, _} = Tracking.follow(follower, shared.id, true)
    assert {:ok, _} = Tracking.update(owner, shared.id, %{visibility: :private})
    assert %{"alerts" => []} = feed(follower_token, 0)
    assert %{"alerts" => [%{"parcel_id" => ^id}]} = feed(owner_token, 0)

    assert {:ok, _} = Tracking.archive(owner, shared.id, true)
    assert %{"alerts" => []} = feed(owner_token, 0)
  end

  defp queue(parcel, kind, now \\ Tracking.now()) do
    snapshot = Repo.insert!(%Snapshot{parcel_id: parcel.id, response: %{}, successful: true})
    :ok = Notifications.enqueue(parcel, snapshot, [kind], now)
  end

  defp pair(scope) do
    verifier = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    challenge = Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)

    {:ok, code} =
      MobileDevices.approve(
        scope,
        challenge,
        Parcelio.Accounts.generate_user_session_token(scope.user)
      )

    {:ok, token} = MobileDevices.exchange(code, verifier)
    token
  end

  defp api(token), do: build_conn() |> put_req_header("x-parcelio-device-token", token)
  defp feed(token), do: api(token) |> get(~p"/api/v1/notifications") |> json_response(200)

  defp feed(token, after_id),
    do: api(token) |> get(~p"/api/v1/notifications?after=#{after_id}") |> json_response(200)
end
