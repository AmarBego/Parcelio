defmodule Parcelio.DeliveryIntelligenceTest do
  use Parcelio.DataCase
  import Parcelio.AccountsFixtures

  alias Parcelio.{DeliveryIntelligence, Notifications, Tracking}
  alias Parcelio.DeliveryIntelligence.{Assessment, Client, HTTPS, Job, Settings, Usage, Work}
  alias Parcelio.Notifications.Notification
  alias Parcelio.Tracking.{Event, Snapshot, Time}

  @key "sk-private-test-value-not-a-real-key"

  setup do
    previous = Req.default_options()
    Req.default_options(plug: {Req.Test, __MODULE__})
    on_exit(fn -> Req.default_options(previous) end)
    %{scope: user_scope_fixture(), now: Tracking.now()}
  end

  test "disabled by default, with an encrypted shared credential and no cross-account reassessment",
       %{scope: scope, now: now} do
    parcel = shipment(scope, now)
    assert DeliveryIntelligence.settings(scope).config.mode == :disabled
    assert :idle = Work.run_next(now)
    assert {:error, :assessment_disabled} = DeliveryIntelligence.request(scope, parcel.id, now)

    assert {:error, :not_found} =
             DeliveryIntelligence.request(user_scope_fixture(), parcel.id, now)

    assert {:ok, safe} = DeliveryIntelligence.save_key(scope, @key)
    assert safe.key_ciphertext == nil
    encrypted = Parcelio.DeliveryIntelligence.SharedProvider.get()
    assert String.starts_with?(encrypted.key_ciphertext, "v1:")
    refute encrypted.key_ciphertext =~ @key
    refute inspect(encrypted) =~ encrypted.key_ciphertext
    assert {:ok, @key} = Settings.open(encrypted)

    assert {:error, :credential_unreadable} =
             Settings.open(%{encrypted | user_id: scope.user.id + 1})

    assert {:error, :credential_unreadable} =
             Settings.open(%{encrypted | key_ciphertext: "v1:XCP.corrupted"})

    assert {:ok, _} = DeliveryIntelligence.save_key(scope, @key)

    assert Parcelio.DeliveryIntelligence.SharedProvider.get().key_ciphertext !=
             encrypted.key_ciphertext

    assert {:ok, _} = DeliveryIntelligence.remove_key(scope)
    assert Parcelio.DeliveryIntelligence.SharedProvider.get().key_ciphertext == nil
  end

  test "missed estimates are resolved locally and duplicate refreshes retain one assessment", %{
    scope: scope,
    now: now
  } do
    parcel = shipment(scope, now, -1)
    assert {:ok, _} = DeliveryIntelligence.save_settings(scope, %{"mode" => "local"}, now)
    assert :worked = Work.run_next(now)

    assert %Assessment{verdict: "estimate_missed", source: "local", snapshot_id: snapshot} =
             DeliveryIntelligence.latest(parcel.id)

    assert is_integer(snapshot)
    assert Usage.stats(Repo.get!(Settings, scope.user.id), now).daily == 0
    DeliveryIntelligence.tracking_changed(parcel)
    assert :worked = Work.run_next(DateTime.add(now, 2, :second))
    assert Repo.aggregate(Assessment, :count) == 1

    next = parcel |> change(metadata: %{"expected_delivery" => date(now, 1)}) |> Repo.update!()
    old = DeliveryIntelligence.presentation(scope, next, now)
    refute old.assessment.fresh?
    DeliveryIntelligence.tracking_changed(next)
    assert :worked = Work.run_next(DateTime.add(now, 3, :second))
    assert Repo.aggregate(Assessment, :count) == 2
    assert Repo.one(from a in Assessment, where: a.verdict == "estimate_missed").outdated_at
    assert Tracking.get(scope, parcel.id).metadata["expected_delivery"] == date(now, 1)
  end

  test "strict Responses requests omit private values and account for testing and reasoning tokens",
       %{scope: scope, now: now} do
    parcel = shipment(scope, now)

    stub_openai(fn input ->
      case input["carrier"] do
        "Example Carrier" ->
          safe_result("estimate_missed", ["deadline_passed"])

        _ ->
          assert input["status"] == "in_transit"
          assert input["recent_events"] == [%{"status" => "accepted", "minutes_ago" => 60}]
          refute Jason.encode!(input) =~ "SECRET"
          refute Jason.encode!(input) =~ parcel.tracking_number
          safe_result("potential_delay", ["delivery_stage_not_reached"])
      end
    end)

    setup_ai(scope, now)
    assert :ok = DeliveryIntelligence.request(scope, parcel.id, now)
    assert :worked = Work.run_next(now)

    assert %Assessment{source: "openai", verdict: "potential_delay", request_id: request_id} =
             DeliveryIntelligence.latest(parcel.id)

    ledger = Repo.get!(Usage, request_id)
    assert ledger.reasoning_tokens == 20
    assert ledger.cost_nanos == Usage.cost(ledger.pricing, 200, 50, 60)
    assert ledger.response_id == "resp_123"
    config = Repo.get!(Settings, scope.user.id)
    assert %{daily: 2, monthly: 2, successes: 1, reasoning_tokens: 40} = Usage.stats(config, now)

    assert {:error, :manual_cooldown} = DeliveryIntelligence.request(scope, parcel.id, now)
  end

  test "Claude requires separate consent and sends a structured Messages request", %{
    scope: scope,
    now: now
  } do
    parcel = shipment(scope, now)
    assert {:ok, _} = DeliveryIntelligence.save_key(scope, @key)

    assert {:ok, _} =
             DeliveryIntelligence.save_settings(scope, %{"mode" => "ai", "consent" => true}, now)

    assert {:ok, %{mode: :ai, provider: :claude}} =
             DeliveryIntelligence.save_connection(scope, %{"provider" => "claude"}, now)

    assert {:error, :key_missing} = DeliveryIntelligence.test_connection(scope, now)

    assert {:error, changeset} =
             DeliveryIntelligence.save_settings(scope, %{"mode" => "ai", "consent" => true}, now)

    assert errors_on(changeset).claude_consent

    claude_key = "sk-ant-synthetic-test-credential"
    assert {:ok, _} = DeliveryIntelligence.save_key(scope, claude_key)

    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.host == "api.anthropic.com"
      assert conn.request_path == "/v1/messages"
      assert Plug.Conn.get_req_header(conn, "x-api-key") == [claude_key]
      assert Plug.Conn.get_req_header(conn, "authorization") == []
      assert get_in(conn.body_params, ["output_config", "format", "type"]) == "json_schema"
      assert [%{"role" => "user", "content" => content}] = conn.body_params["messages"]
      refute content =~ "SECRET"
      refute content =~ parcel.tracking_number

      Req.Test.json(conn, %{
        "id" => "msg_fixture",
        "stop_reason" => "end_turn",
        "content" => [
          %{"type" => "thinking", "thinking" => ""},
          %{"type" => "text", "text" => Jason.encode!(provider_result(content))}
        ],
        "usage" => %{
          "input_tokens" => 200,
          "cache_read_input_tokens" => 50,
          "output_tokens" => 60
        }
      })
    end)

    assert {:ok, _} =
             DeliveryIntelligence.save_settings(
               scope,
               %{"mode" => "ai", "claude_consent" => true},
               now
             )

    assert :ok = DeliveryIntelligence.test_connection(scope, now)
    assert :worked = Work.run_next(now)
    assert :ok = DeliveryIntelligence.request(scope, parcel.id, now)
    assert :worked = Work.run_next(now)
    assert %{source: "claude", request_id: id} = DeliveryIntelligence.latest(parcel.id)
    assert %{provider: "claude", input_tokens: 250, cached_tokens: 50} = Repo.get!(Usage, id)

    assert {:ok, %{provider: :openai, consent: false, claude_consent: true}} =
             DeliveryIntelligence.save_connection(scope, %{"provider" => "openai"}, now)

    assert {:ok, @key} = Settings.open(DeliveryIntelligence.configuration(scope.user.id))
    refute DeliveryIntelligence.settings(scope, now).tested?
  end

  test "compatible endpoints support keyless requests and bind consent and keys to the URL",
       %{scope: scope, now: now} do
    parcel = shipment(scope, now)

    attrs = %{
      "provider" => "compatible",
      "compatible_url" => "http://localhost:11434/v1/chat/completions/",
      "model" => "local/example"
    }

    assert {:ok, %{compatible_url: "http://localhost:11434/v1"}} =
             DeliveryIntelligence.save_connection(scope, attrs, now)

    assert {:error, :pricing_missing} = DeliveryIntelligence.test_connection(scope, now)

    assert {:ok, _} =
             DeliveryIntelligence.save_settings(
               scope,
               %{
                 "mode" => "ai",
                 "compatible_consent" => true,
                 "input_price" => "0",
                 "cached_price" => "0",
                 "output_price" => "0"
               },
               now
             )

    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.host == "localhost"
      assert conn.request_path == "/v1/chat/completions"
      assert Plug.Conn.get_req_header(conn, "authorization") == []
      assert get_in(conn.body_params, ["response_format", "json_schema", "strict"])
      assert [_, %{"role" => "user", "content" => content}] = conn.body_params["messages"]
      refute content =~ "SECRET"

      Req.Test.json(conn, %{
        "id" => "chatcmpl-fixture",
        "choices" => [
          %{
            "finish_reason" => "stop",
            "message" => %{"content" => Jason.encode!(provider_result(content))}
          }
        ],
        "usage" => %{"prompt_tokens" => 200, "completion_tokens" => 60}
      })
    end)

    assert :ok = DeliveryIntelligence.test_connection(scope, now)
    assert :worked = Work.run_next(now)
    assert :ok = DeliveryIntelligence.request(scope, parcel.id, now)
    assert :worked = Work.run_next(now)
    assert %{source: "compatible", request_id: id} = DeliveryIntelligence.latest(parcel.id)
    assert %{provider: "compatible", cost_nanos: 0} = Repo.get!(Usage, id)

    assert {:ok, _} = DeliveryIntelligence.save_key(scope, "local-secret")
    config = DeliveryIntelligence.configuration(scope.user.id)
    target = Settings.target(config)

    assert {:ok, %{mode: :ai, compatible_consent: false}} =
             DeliveryIntelligence.save_connection(
               scope,
               %{attrs | "compatible_url" => "https://inference.example.test/v1"},
               now
             )

    refute DeliveryIntelligence.settings(scope, now).key_configured?

    assert {:error, :configuration_changed} =
             DeliveryIntelligence.save_key(scope, "old-target", target)

    assert {:error, _} =
             DeliveryIntelligence.save_settings(
               scope,
               %{"compatible_consent" => true, "consent_target" => target},
               now
             )
  end

  test "compatible URL validation allows local services and rejects unsafe endpoints" do
    assert {:ok, "http://[::1]:11434/v1"} = HTTPS.compatible_base("http://[::1]:11434/v1/")

    for url <- [
          "file:///etc/passwd",
          "http://8.8.8.8/v1",
          "https://169.254.169.254/v1",
          "https://[::ffff:169.254.169.254]/v1",
          "https://name:password@example.test/v1",
          "https://example.test/v1?token=pass",
          "https://example.test/v1/../other"
        ] do
      assert {:error, :invalid_endpoint} = HTTPS.compatible_base(url)
    end
  end

  test "in-flight stale results remain history and never replace carrier data", %{
    scope: scope,
    now: now
  } do
    parcel = shipment(scope, now)

    stub_openai(fn input ->
      if input["carrier"] == "Example Carrier" do
        safe_result("estimate_missed", ["deadline_passed"])
      else
        parcel |> change(stage: "ready_for_pickup", status: "in_transit") |> Repo.update!()
        safe_result("potential_delay", ["delivery_stage_not_reached"])
      end
    end)

    setup_ai(scope, now)
    assert :ok = DeliveryIntelligence.request(scope, parcel.id, now)
    assert :worked = Work.run_next(now)
    assert %{outdated_at: %DateTime{}, source: "openai"} = DeliveryIntelligence.latest(parcel.id)
    assert Tracking.get(scope, parcel.id).stage == "ready_for_pickup"
  end

  test "manual reassessment uses AI after switching from Local, including twice in one hour", %{
    scope: scope,
    now: now
  } do
    now = DateTime.new!(Date.add(DateTime.to_date(now), 1), ~T[12:00:00])
    parcel = shipment(scope, now, -1)
    assert {:ok, _} = DeliveryIntelligence.save_settings(scope, %{"mode" => "local"}, now)
    assert :worked = Work.run_next(now)
    assert %{source: "local", verdict: "estimate_missed"} = DeliveryIntelligence.latest(parcel.id)

    stub_openai(fn input ->
      assert input["estimate_expired"]
      safe_result("estimate_missed", ["deadline_passed"])
    end)

    setup_ai(scope, now)

    ids =
      for requested_at <- [now, DateTime.add(now, 120, :second)] do
        assert :ok = DeliveryIntelligence.request(scope, parcel.id, requested_at)
        assert :worked = Work.run_next(requested_at)

        assert %{source: "openai", trigger: "manual", id: id} =
                 DeliveryIntelligence.latest(parcel.id)

        id
      end

    assert Enum.uniq(ids) == ids
    assert Usage.stats(DeliveryIntelligence.configuration(scope.user.id), now).daily == 3
  end

  test "routine local checks retain a fresh AI assessment for the same tracking facts", %{
    scope: scope,
    now: now
  } do
    parcel = shipment(scope, now, -1)
    stub_openai(fn _ -> safe_result("estimate_missed", ["deadline_passed"]) end)
    setup_ai(scope, now)

    assert :ok = DeliveryIntelligence.request(scope, parcel.id, now)
    assert :worked = Work.run_next(now)
    assert %{source: "openai", id: id} = DeliveryIntelligence.latest(parcel.id)

    DeliveryIntelligence.tracking_changed(parcel)
    next = DateTime.add(Tracking.now(), 1, :second)
    assert :worked = Work.run_next(next)
    assert %{id: ^id} = DeliveryIntelligence.latest(parcel.id)
  end

  test "one durable lease consumes the morning slot and downtime only catches up the latest slot",
       %{scope: scope} do
    now = ~U[2026-12-01 12:00:00Z]
    parcel = shipment(scope, now)
    old = DateTime.add(now, -5, :day)
    assert {:ok, _} = DeliveryIntelligence.save_settings(scope, %{"mode" => "local"}, old)
    assert {:ok, {job, _, _}} = Work.claim(now)
    assert job.trigger == "morning"
    assert {:ok, nil} = Work.claim(now)
    assert :worked = Work.run_next(DateTime.add(now, 121, :second))
    saved = Repo.get!(Job, parcel.id)
    assert saved.last_slot == job.last_slot
    assert is_nil(saved.trigger)
    assert DateTime.after?(saved.run_at, now)
  end

  test "budget controls reserve before dispatch and count rejected requests", %{
    scope: scope,
    now: now
  } do
    assert {:ok, _} = DeliveryIntelligence.save_key(scope, @key)
    assert {:ok, _} = DeliveryIntelligence.save_settings(scope, %{"daily_limit" => 1}, now)
    config = DeliveryIntelligence.configuration(scope.user.id)
    assert {:ok, request} = Usage.reserve(config, "connection_test", "{}", now)
    assert request.reserved_nanos > 0
    assert {:error, :daily_limit} = Usage.reserve(config, "connection_test", "{}", now)
    assert %{cost_nanos: 0} = Usage.finish(request, {:error, :invalid_credentials}, %{}, now)
    assert %{daily: 1} = Usage.stats(config, now)

    assert {:ok, _} =
             DeliveryIntelligence.save_settings(
               scope,
               %{"daily_limit" => 50, "monthly_limit" => "0"},
               now
             )

    assert {:error, :monthly_limit} =
             Usage.reserve(
               DeliveryIntelligence.configuration(scope.user.id),
               "connection_test",
               "{}",
               now
             )
  end

  test "a charged slot survives lease expiration without dispatching twice", %{
    scope: scope,
    now: now
  } do
    parcel = shipment(scope, now)
    stub_openai(fn _ -> safe_result("estimate_missed", ["deadline_passed"]) end)
    setup_ai(scope, now)
    assert :ok = DeliveryIntelligence.request(scope, parcel.id, now)
    assert {:ok, {job, _, config}} = Work.claim(now)
    key = "#{parcel.id}:manual:#{DateTime.to_unix(job.manual_last_at)}:0"
    assert {:ok, _reservation} = Usage.reserve(config, "assessment", "{}", now, key)
    recovered_at = DateTime.add(now, 121, :second)

    assert {:error, :request_already_dispatched} =
             Usage.reserve(config, "assessment", "{}", recovered_at, key)

    Req.Test.stub(__MODULE__, fn _ ->
      flunk("a previously dispatched request cannot be repeated")
    end)

    assert :worked = Work.run_next(recovered_at)
    assert Usage.stats(config, recovered_at).daily == 2
    assert is_nil(DeliveryIntelligence.latest(parcel.id))
  end

  test "terminal parcels skip assessment and local checks survive key removal", %{
    scope: scope,
    now: now
  } do
    parcel = shipment(scope, now, -1)
    assert {:ok, _} = Tracking.archive(scope, parcel.id, true)
    stub_openai(fn _ -> safe_result("estimate_missed", ["deadline_passed"]) end)
    setup_ai(scope, now)
    assert {:ok, _} = DeliveryIntelligence.remove_key(scope)

    assert %{config: %{provider_selected: false}, active_mode: :local, tested?: false} =
             DeliveryIntelligence.settings(scope)

    assert {:error, changeset} = DeliveryIntelligence.save_settings(scope, %{"mode" => "ai"}, now)
    assert errors_on(changeset).mode
    assert :idle = Work.run_next(now)
    assert is_nil(DeliveryIntelligence.latest(parcel.id))

    assert {:ok, _} = Tracking.archive(scope, parcel.id, false)
    assert :worked = Work.run_next(DateTime.add(now, 2, :second))
    assert %{source: "local", verdict: "estimate_missed"} = DeliveryIntelligence.latest(parcel.id)
    assert Usage.stats(Repo.get!(Settings, scope.user.id), now).daily == 1

    parcel |> change(stage: "delivered", delivered_at: now) |> Repo.update!()
    assert {:error, :assessment_disabled} = DeliveryIntelligence.request(scope, parcel.id, now)
    assert :idle = Work.run_next(now)
  end

  test "incomplete, malformed, refused and timed out responses fail safely", %{
    scope: scope,
    now: now
  } do
    parcel = shipment(scope, now)
    config = DeliveryIntelligence.configuration(scope.user.id)
    facts = DeliveryIntelligence.facts(parcel, config, now)
    assert {:ok, body} = Client.prepare(config, facts)

    for {fixture, reason} <- [
          {%{"status" => "incomplete"}, :incomplete_assessment},
          {output([%{"type" => "refusal", "refusal" => @key}]), :invalid_assessment},
          {output([%{"type" => "output_text", "text" => "{bad json"}]), :invalid_assessment}
        ] do
      Req.Test.stub(__MODULE__, &Req.Test.json(&1, fixture))
      assert {{:error, ^reason}, _, nil} = Client.send_request(@key, body, facts)
    end

    Req.Test.stub(__MODULE__, &Req.Test.transport_error(&1, :timeout))
    assert {{:error, :api_timeout}, %{}, nil} = Client.send_request(@key, body, facts)
  end

  test "assessment alerts honor preferences and a single delivery period", %{
    scope: scope,
    now: now
  } do
    previous = Application.get_env(:web_push_ex, :vapid)
    {public, private} = :crypto.generate_key(:ecdh, :prime256v1)
    encode = &Base.url_encode64(&1, padding: false)

    Application.put_env(:web_push_ex, :vapid,
      public_key: encode.(public),
      private_key: encode.(private),
      subject: "mailto:push@example.test"
    )

    on_exit(fn -> Application.put_env(:web_push_ex, :vapid, previous) end)

    assert {:ok, _} =
             Notifications.register_device(scope, %{
               "endpoint" => "https://fcm.googleapis.com/fcm/send/delivery-test",
               "keys" => %{
                 "p256dh" => encode.(public),
                 "auth" => encode.(:crypto.strong_rand_bytes(16))
               }
             })

    parcel = shipment(scope, now, -1)
    assert {:ok, _} = DeliveryIntelligence.save_settings(scope, %{"mode" => "local"}, now)
    assert :worked = Work.run_next(now)
    assessment = DeliveryIntelligence.latest(parcel.id)
    assert Repo.aggregate(Notification, :count) == 0

    assert {:ok, _} = Notifications.save_preferences(scope, %{"delivery_intelligence" => "true"})

    assert {:ok, muted} =
             Tracking.update_notification_preferences(scope, parcel.id, %{
               "delivery_intelligence" => "off"
             })

    assert :ok = Notifications.enqueue_assessment(muted, assessment, now)
    assert Repo.aggregate(Notification, :count) == 0

    assert {:ok, enabled} =
             Tracking.update_notification_preferences(scope, parcel.id, %{
               "delivery_intelligence" => "on"
             })

    assert :ok = Notifications.enqueue_assessment(enabled, assessment, now)

    assert :ok =
             Notifications.enqueue_assessment(
               enabled,
               %{assessment | summary: "Different wording."},
               now
             )

    assert [%Notification{assessment_id: id}] = Repo.all(Notification)
    assert id == assessment.id
  end

  test "provider failures retain older assessments and honor a bounded retry", %{
    scope: scope,
    now: now
  } do
    parcel = shipment(scope, now)
    assert {:ok, _} = DeliveryIntelligence.save_settings(scope, %{"mode" => "local"}, now)
    assert :worked = Work.run_next(now)
    before = DeliveryIntelligence.latest(parcel.id)

    stub_openai(fn _ -> safe_result("estimate_missed", ["deadline_passed"]) end)
    setup_ai(scope, now)

    Req.Test.stub(__MODULE__, fn conn ->
      conn |> Plug.Conn.put_resp_header("retry-after", "90") |> Plug.Conn.send_resp(503, "")
    end)

    assert :ok = DeliveryIntelligence.request(scope, parcel.id, now)
    assert :worked = Work.run_next(now)
    job = Repo.get!(Job, parcel.id)
    assert job.attempts == 1
    assert DateTime.diff(job.run_at, now) >= 90
    assert :idle = Work.run_next(DateTime.add(now, 89, :second))
    assert :worked = Work.run_next(job.run_at)
    assert Repo.get!(Job, parcel.id).trigger == nil
    assert DeliveryIntelligence.latest(parcel.id).id == before.id
    assert Tracking.get(scope, parcel.id).stage == "in_transit"
  end

  defp shipment(scope, now, days \\ 0) do
    {:ok, parcel} =
      Tracking.create(scope, %{
        tracking_number: "SECRET12345678",
        name: "SECRET PARCEL",
        merchant: "SECRET MERCHANT",
        notes: "SECRET NOTES"
      })

    parcel =
      parcel
      |> change(
        carrier: "swiss-post",
        carrier_name: "SECRET FAKE CARRIER",
        stage: "in_transit",
        status: "in_transit",
        last_synced_at: now,
        metadata: %{
          "expected_delivery" => date(now, days),
          "destination_country" => "CH",
          "receiver_address" => "SECRET ADDRESS",
          "service_name" => "SECRET RAW SERVICE"
        }
      )
      |> Repo.update!()

    Repo.insert!(%Snapshot{
      parcel_id: parcel.id,
      response: %{"id" => "SECRET RAW RESPONSE"},
      successful: true
    })

    instant =
      now
      |> DateTime.add(-60, :minute)
      |> DateTime.to_unix(:microsecond)
      |> DateTime.from_unix!(:microsecond)

    Repo.insert!(%Event{
      parcel_id: parcel.id,
      fingerprint: "SECRET_SCAN_ID",
      stage: "accepted",
      occurred_at: instant,
      sort_time: DateTime.to_iso8601(instant),
      location: "SECRET EXACT LOCATION",
      description: "SECRET tracking event",
      data: %{"private" => "SECRET nested", "country_code" => "CH"}
    })

    parcel
  end

  defp date(now, days),
    do: now |> Time.localize() |> DateTime.to_date() |> Date.add(days) |> Date.to_iso8601()

  defp setup_ai(scope, now) do
    assert {:ok, _} = DeliveryIntelligence.save_key(scope, @key)

    assert {:ok, _} =
             DeliveryIntelligence.save_settings(scope, %{"mode" => "ai", "consent" => true}, now)

    assert :ok = DeliveryIntelligence.test_connection(scope, now)
    assert :worked = Work.run_next(now)
    assert DeliveryIntelligence.settings(scope, now).tested?
  end

  defp stub_openai(result) do
    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.request_path == "/v1/responses"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer " <> @key]

      body = conn.body_params
      assert body["store"] == false
      assert body["service_tier"] == "default"
      assert body["model"] == "gpt-6-luna"
      assert body["reasoning"] == %{"effort" => "low"}
      assert get_in(body, ["text", "format", "strict"])
      refute Map.has_key?(body, "tools")
      refute Map.has_key?(body, "previous_response_id")
      refute Jason.encode!(body) =~ @key

      Req.Test.json(conn, %{
        "status" => "completed",
        "id" => "resp_123",
        "output" => [
          %{
            "type" => "message",
            "role" => "assistant",
            "content" => [
              %{
                "type" => "output_text",
                "text" => Jason.encode!(result.(Jason.decode!(body["input"])))
              }
            ]
          }
        ],
        "usage" => %{
          "input_tokens" => 200,
          "input_tokens_details" => %{"cached_tokens" => 50},
          "output_tokens" => 60,
          "output_tokens_details" => %{"reasoning_tokens" => 20}
        }
      })
    end)
  end

  defp provider_result(content) do
    if Jason.decode!(content)["carrier"] == "Example Carrier",
      do: safe_result("estimate_missed", ["deadline_passed"]),
      else: safe_result("potential_delay", ["delivery_stage_not_reached"])
  end

  defp safe_result(verdict, codes),
    do: %{
      "verdict" => verdict,
      "reason_codes" => codes,
      "summary" => "The tracking evidence is limited.",
      "explanation" =>
        "The shipment has recorded progress. Carrier tracking remains authoritative."
    }

  defp output(blocks),
    do: %{
      "status" => "completed",
      "output" => [%{"type" => "message", "role" => "assistant", "content" => blocks}]
    }
end
