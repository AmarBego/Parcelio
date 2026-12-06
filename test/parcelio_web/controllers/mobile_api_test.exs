defmodule ParcelioWeb.MobileAPITest do
  use ParcelioWeb.ConnCase

  import Parcelio.AccountsFixtures
  alias Parcelio.{Accounts, Notifications, Repo, Tracking}
  alias Parcelio.Accounts.{MobileDevices, UserToken}
  alias Parcelio.Notifications.Subscription

  test "compatibility metadata is available before pairing without exposing account data" do
    conn =
      build_conn() |> put_req_header("accept", "application/json") |> get(~p"/api/compatibility")

    version = to_string(Application.spec(:parcelio, :vsn))

    assert json_response(conn, 200) == %{
             "server_version" => version,
             "api_versions" => [1],
             "features" => %{
               "android_push" => 1,
               "android_alert_polling" => 1,
               "parcel_lookup" => 1,
               "return_receipts" => 1,
               "household_follow_ups" => 1,
               "split_orders" => 1,
               "shared_pickup" => 1
             },
             "minimum_android_build" => nil,
             "recommended_android_build" => nil
           }

    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    assert get_resp_header(conn, "set-cookie") == []

    assert %{"error" => "device_unauthorized"} =
             build_conn() |> get(~p"/api/v1/session") |> json_response(401)
  end

  test "browser approval binds a short-lived one-use code to the Android app" do
    user = user_fixture()
    browser = log_in_user(build_conn(), user)
    {verifier, challenge} = proof()
    state = nonce()

    assert redirected_to(
             get(build_conn(), ~p"/mobile/authorize?#{%{challenge: challenge, state: state}}")
           ) ==
             ~p"/users/log-in"

    html =
      browser
      |> post(~p"/mobile/authorize", %{pairing: %{challenge: challenge, state: state}})
      |> html_response(200)
      |> LazyHTML.from_document()

    [link] = html |> LazyHTML.query("#return-to-android") |> LazyHTML.attribute("href")
    uri = URI.parse(link)
    assert uri.scheme == "io.github.amarbego.parcelio"
    assert uri.path == "/pair"
    assert %{"code" => code, "state" => ^state} = URI.decode_query(uri.query)

    assert %{"error" => "invalid_pairing"} =
             exchange(code, nonce()) |> json_response(401)

    conn = exchange(code, verifier)
    assert %{"token" => token} = json_response(conn, 201)
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    refute Repo.get_by(UserToken, token: token)
    refute Repo.get_by(UserToken, token: code)

    assert %{"error" => "invalid_pairing"} = exchange(code, verifier) |> json_response(401)
    {:ok, _user} = Accounts.save_accent(Accounts.Scope.for_user(user), "#6954cd")

    assert %{"display_name" => _, "accent_color" => "#6954cd"} =
             api(token) |> get(~p"/api/v1/session") |> json_response(200)

    assert response(api(token) |> delete(~p"/api/v1/session"), 204) == ""

    assert %{"error" => "device_unauthorized"} =
             api(token) |> get(~p"/api/v1/session") |> json_response(401)
  end

  test "pairing credentials belong in the JSON body and a rejected request leaves the grant usable" do
    scope = Accounts.Scope.for_user(user_fixture())
    {verifier, challenge} = proof()
    session = Accounts.generate_user_session_token(scope.user)
    {:ok, code} = MobileDevices.approve(scope, challenge, session)
    body = Jason.encode!(%{code: code, verifier: verifier})

    for query <- [%{code: "redacted"}, %{verifier: "redacted"}] do
      conn = build_conn() |> put_req_header("content-type", "application/json")
      response = post(conn, ~p"/api/v1/session/exchange?#{query}", body)
      assert %{"error" => "invalid_pairing"} = json_response(response, 401)
    end

    conn = build_conn() |> put_req_header("content-type", "application/json")
    assert %{"token" => _} = post(conn, ~p"/api/v1/session/exchange", body) |> json_response(201)
  end

  test "an older browser session must confirm the account password before approval" do
    user = user_fixture()
    old = DateTime.add(DateTime.utc_now(:second), -11, :minute)
    browser = log_in_user(build_conn(), user, token_authenticated_at: old)
    {_, challenge} = proof()
    params = %{challenge: challenge, state: nonce()}

    assert browser
           |> post(~p"/mobile/authorize", %{pairing: params})
           |> html_response(422)
           |> LazyHTML.from_document()
           |> LazyHTML.query("#approve-android-pairing input[type=password]")
           |> LazyHTML.attribute("autocomplete") == ["current-password"]

    assert browser
           |> post(~p"/mobile/authorize", %{
             pairing: Map.put(params, :password, valid_user_password())
           })
           |> html_response(200)
           |> LazyHTML.from_document()
           |> LazyHTML.query("#return-to-android")
           |> LazyHTML.attribute("href") != []
  end

  test "pickup details stay on the authorized detail response and household claims are first come" do
    owner = Accounts.Scope.for_user(user_fixture())
    member = Accounts.Scope.for_user(user_fixture(%{role: :member}))
    owner_token = paired_token(owner)
    member_token = paired_token(member)

    {:ok, parcel} =
      Tracking.create(owner, %{tracking_number: "TESTPICKUP", visibility: :household})

    parcel
    |> Ecto.Changeset.change(
      stage: "ready_for_pickup",
      metadata: %{"pickup_point" => "Test locker", "pickup_code" => "00123"}
    )
    |> Repo.update!()

    claim = ~p"/api/v1/parcels/#{parcel.id}/pickup-claim"
    detail = ~p"/api/v1/parcels/#{parcel.id}"
    assert response(put(api(member_token), claim), 204) == ""
    assert response(put(api(member_token), claim), 204) == ""
    assert json_response(put(api(owner_token), claim), 409)["error"] == "pickup_taken"
    assert json_response(delete(api(owner_token), claim), 409)["error"] == "pickup_taken"

    assert %{"pickup" => %{"claimed_by_me" => true, "code" => "00123"}} =
             json_response(get(api(member_token), detail), 200)

    refute get(api(member_token), ~p"/api/v1/parcels").resp_body =~ "00123"
    assert response(delete(api(member_token), claim), 204) == ""
    assert response(put(api(owner_token), claim), 204) == ""

    formerly_shared = Tracking.get(member, parcel.id)

    assert {:ok, %{pickup_by_id: nil}} =
             Tracking.update(owner, parcel.id, %{visibility: :private})

    refute Tracking.pickup_details(member, formerly_shared)
    assert json_response(get(api(member_token), detail), 404)["error"] == "parcel_not_found"
    assert json_response(put(api(member_token), claim), 404)["error"] == "parcel_not_found"
    assert json_response(put(api(owner_token), claim), 409)["error"] == "pickup_unavailable"
  end

  test "device access preserves ownership and household visibility" do
    alice = Accounts.Scope.for_user(user_fixture())
    bob = Accounts.Scope.for_user(user_fixture(%{role: :member}))
    token = paired_token(bob)

    {:ok, private} = Tracking.create(alice, %{tracking_number: "MOBILEPRIV01"})

    {:ok, shared} =
      Tracking.create(alice, %{tracking_number: "MOBILESHARE01", visibility: :household})

    browser_as_api = log_in_user(build_conn(), bob.user) |> get(~p"/api/v1/parcels")
    assert %{"error" => "device_unauthorized"} = json_response(browser_as_api, 401)

    assert %{"parcels" => [%{"id" => shared_id, "owned" => false}]} =
             api(token) |> get(~p"/api/v1/parcels") |> json_response(200)

    assert shared_id == shared.id

    assert %{"parcel" => %{"id" => ^shared_id}, "events" => []} =
             api(token) |> get(~p"/api/v1/parcels/#{shared.id}") |> json_response(200)

    assert %{"error" => "parcel_not_found"} =
             api(token) |> get(~p"/api/v1/parcels/#{private.id}") |> json_response(404)

    assert %{"error" => "parcel_not_found"} =
             api(token) |> post(~p"/api/v1/parcels/#{shared.id}/refresh") |> json_response(404)

    conn =
      post(api(token), ~p"/api/v1/parcels", %{
        parcel: %{tracking_number: "MOBILENEW01", user_id: alice.user.id}
      })

    assert %{"parcel" => %{"id" => id, "owned" => true, "visibility" => "private"}} =
             json_response(conn, 201)

    assert Tracking.get_owned(bob, id)
    refute Tracking.get(alice, id)
    assert response(api(token) |> post(~p"/api/v1/parcels/#{id}/refresh"), 202) == ""

    assert %{"parcel" => %{"refresh_pending" => true, "refresh_due_at" => due}} =
             api(token) |> get(~p"/api/v1/parcels/#{id}") |> json_response(200)

    assert is_binary(due)
  end

  test "authenticated parcel uploads keep the API body limit independently of public sign-in" do
    payload =
      Jason.encode!(%{parcel: %{tracking_number: "MOBILEBODY01"}}) <>
        String.duplicate(" ", 17_000)

    send_body = fn conn ->
      conn
      |> put_req_header("content-type", "application/json")
      |> post(~p"/api/v1/parcels", payload)
    end

    assert %{"error" => "device_unauthorized"} =
             build_conn() |> send_body.() |> json_response(401)

    token = paired_token(user_scope_fixture())

    assert %{"parcel" => %{"tracking_number" => "MOBILEBODY01"}} =
             api(token) |> send_body.() |> json_response(201)
  end

  test "the inbox and detail share the site's delivery estimate" do
    scope = user_scope_fixture()
    token = paired_token(scope)
    {:ok, parcel} = Tracking.create(scope, %{tracking_number: "MOBILEETA01"})
    tomorrow = Date.utc_today() |> Date.add(1) |> Date.to_iso8601()

    parcel
    |> Ecto.Changeset.change(
      metadata: %{
        "expected_delivery" => tomorrow,
        "destination_timezone" => "Etc/UTC"
      }
    )
    |> Repo.update!()

    assert %{
             "parcels" => [
               %{
                 "delivery_label" => "Tomorrow",
                 "delivery_date" => ^tomorrow,
                 "overview_group" => "upcoming",
                 "delivery_notice" => nil
               } = summary
             ]
           } =
             api(token) |> get(~p"/api/v1/parcels") |> json_response(200)

    assert %{"parcel" => ^summary} =
             api(token) |> get(~p"/api/v1/parcels/#{parcel.id}") |> json_response(200)

    parcel
    |> Ecto.Changeset.change(metadata: %{"expected_delivery" => "2020-01-01"})
    |> Repo.update!()

    assert %{
             "parcel" => %{
               "overview_group" => "attention",
               "delivery_notice" => %{"label" => "Estimate missed", "source" => "carrier"}
             }
           } =
             api(token) |> get(~p"/api/v1/parcels/#{parcel.id}") |> json_response(200)
  end

  test "another member cannot revoke a device and existing account revocation invalidates it" do
    scope = user_scope_fixture()
    other = user_fixture(%{role: :member})
    token = paired_token(scope)
    assert [%{id: id}] = MobileDevices.list(scope)

    browser = log_in_user(build_conn(), other)
    conn = post(browser, ~p"/settings/devices/android/#{id}/revoke")
    assert redirected_to(conn) == ~p"/settings/devices/android"
    assert {:ok, ^id, _} = MobileDevices.authenticate(token)

    Accounts.revoke_credentials(scope.user.id)
    assert :error = MobileDevices.authenticate(token)
  end

  test "push registrations rotate on the same device and disappear when its session is revoked" do
    previous = Application.get_env(:web_push_ex, :vapid)
    {public, private} = :crypto.generate_key(:ecdh, :prime256v1)

    Application.put_env(:web_push_ex, :vapid,
      public_key: Base.url_encode64(public, padding: false),
      private_key: Base.url_encode64(private, padding: false),
      subject: "mailto:push@example.test"
    )

    on_exit(fn -> Application.put_env(:web_push_ex, :vapid, previous) end)
    scope = user_scope_fixture()
    token = paired_token(scope)
    other_device = paired_token(scope)
    path = ~p"/api/v1/notifications/subscription"
    attrs = subscription("https://fcm.googleapis.com/fcm/send/android-test")
    browser = subscription("https://web.push.apple.com/browser-test")
    assert {:ok, browser} = Notifications.register_device(scope, browser)

    assert response(put(api(token), path, attrs), 204) == ""

    assert %{"push_registered" => true} =
             api(token) |> get(~p"/api/v1/session") |> json_response(200)

    assert %{"error" => "push_already_registered"} =
             put(api(other_device), path, attrs) |> json_response(409)

    assert %{"error" => "invalid_push_subscription"} =
             put(api(token), path, %{attrs | "endpoint" => "https://127.0.0.1/blocked"})
             |> json_response(422)

    rotated = %{attrs | "endpoint" => "https://fcm.googleapis.com/fcm/send/android-rotated"}
    assert response(put(api(token), path, rotated), 204) == ""
    refute Repo.get_by(Subscription, endpoint: attrs["endpoint"])
    assert Repo.get_by(Subscription, endpoint: rotated["endpoint"])
    assert response(delete(api(other_device), path), 204) == ""
    assert Repo.get_by(Subscription, endpoint: rotated["endpoint"])

    assert response(delete(api(token), ~p"/api/v1/session"), 204) == ""
    refute Repo.get_by(Subscription, endpoint: rotated["endpoint"])
    assert Repo.get(Subscription, browser.id)
  end

  test "paired-device requests enforce the return owner for both uploads and downloads" do
    owner = user_scope_fixture()
    viewer = user_scope_fixture()
    token = paired_token(owner)
    stranger = paired_token(viewer)
    {:ok, purchase} = Tracking.create(owner, %{tracking_number: "PURCHASE01"})

    result =
      post(api(token), ~p"/api/v1/follow-ups/return", %{
        "work" => %{"id" => purchase.id, "number" => "RETURN0001"}
      })

    assert %{"parcel_id" => id} = json_response(result, 200)

    assert %{"returns" => [%{"id" => ^id}]} =
             json_response(get(api(token), ~p"/api/v1/returns"), 200)

    # An APP segment makes this larger than the unauthenticated JSON parser limit.
    jpeg = <<255, 216, 255, 225, 20_002::16>> <> :binary.copy(<<0>>, 20_000) <> <<255, 217>>
    encoded = Base.encode64(jpeg)
    payload = Jason.encode!(%{date: "2026-12-04", image: encoded})
    path = ~p"/api/v1/parcels/#{id}/receipt"

    assert json_response(
             put(
               build_conn() |> put_req_header("content-type", "application/json"),
               path,
               payload
             ),
             401
           )

    assert response(
             put(api(token) |> put_req_header("content-type", "application/json"), path, payload),
             204
           ) == ""

    assert %{"image" => ^encoded} = json_response(get(api(token), path), 200)
    {:ok, _} = Tracking.update(owner, id, %{visibility: :household})
    assert json_response(get(api(stranger), path), 404)

    assert json_response(
             put(
               api(stranger) |> put_req_header("content-type", "application/json"),
               path,
               payload
             ),
             404
           )

    assert %{"has_receipt" => false} =
             json_response(get(api(stranger), ~p"/api/v1/parcels/#{id}"), 200)

    download = get(log_in_user(build_conn(), owner.user), ~p"/parcels/#{id}/receipt")
    assert response(download, 200) == jpeg
    assert get_resp_header(download, "cache-control") == ["private, no-store"]

    assert response(get(log_in_user(build_conn(), viewer.user), ~p"/parcels/#{id}/receipt"), 404) ==
             ""
  end

  defp subscription(endpoint) do
    {public, _} = :crypto.generate_key(:ecdh, :prime256v1)

    %{
      "endpoint" => endpoint,
      "keys" => %{
        "p256dh" => Base.url_encode64(public, padding: false),
        "auth" => Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
      }
    }
  end

  defp api(token), do: build_conn() |> put_req_header("x-parcelio-device-token", token)

  defp exchange(code, verifier) do
    post(build_conn(), ~p"/api/v1/session/exchange", %{code: code, verifier: verifier})
  end

  defp paired_token(scope) do
    {verifier, challenge} = proof()

    {:ok, code} =
      MobileDevices.approve(
        scope,
        challenge,
        Parcelio.Accounts.generate_user_session_token(scope.user)
      )

    {:ok, token} = MobileDevices.exchange(code, verifier)
    token
  end

  defp proof do
    verifier = nonce()
    {verifier, :sha256 |> :crypto.hash(verifier) |> Base.url_encode64(padding: false)}
  end

  defp nonce, do: 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
end
