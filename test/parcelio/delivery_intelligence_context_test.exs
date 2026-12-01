defmodule Parcelio.DeliveryIntelligenceContextTest do
  use ExUnit.Case, async: true

  alias Parcelio.DeliveryIntelligence.{Assessment, Client, Context, Settings, Work}
  alias Parcelio.Tracking.{Event, Parcel}

  @time ~U[2026-12-01 22:00:00Z]

  test "a date-only estimate remains current through 23:00 and expires at local midnight" do
    facts = facts("2026-12-01", @time)
    assert facts.payload["current_time"] == "2026-12-01T23:00:00+01:00"
    assert facts.deadline == ~U[2026-12-01 23:00:00Z]
    refute facts.expired?
    assert Assessment.local(facts, :ai) == :ambiguous

    expired = facts("2026-12-01", ~U[2026-12-01 23:00:00Z])
    assert expired.expired?

    assert %{"verdict" => "estimate_missed", "reason_codes" => ["deadline_passed"]} =
             Assessment.local(expired, :ai)
  end

  test "explicit offsets, compact windows and destination calendar dates are preserved" do
    assert facts("2026-12-01T22:00:00+01:00", @time).expired?
    facts = facts("2026-12-01 22:15–23:30", @time)
    assert facts.deadline == ~U[2026-12-01 22:30:00Z]
    assert facts.minutes_remaining == 30

    washington = facts("2026-12-01", ~U[2026-12-02 01:00:00Z], zone: "America/New_York")
    refute washington.expired?
    assert washington.deadline == ~U[2026-12-02 05:00:00Z]
  end

  test "late-day acceptance-only tracking reaches OpenAI with the likely-delay guidance" do
    scan = %Event{
      stage: "accepted",
      occurred_at: ~U[2026-11-30 17:51:00Z],
      fingerprint: "acceptance",
      data: %{}
    }

    facts =
      facts("2026-12-01", ~U[2026-12-01 16:00:00Z], stage: scan.stage, events: [scan])

    assert {:ok, body} = Client.prepare(%Settings{max_input_bytes: 4_096}, facts)
    request = Jason.decode!(body)

    assert %{
             "current_time" => "2026-12-01T17:00:00+01:00",
             "estimate_expired" => false,
             "expected_delivery" => %{"date" => "2026-12-01", "window_end" => nil},
             "minutes_remaining" => 420,
             "recent_events" => [%{"status" => "accepted", "minutes_ago" => 1329}]
           } = Jason.decode!(request["input"])

    assert request["instructions"] =~ "ago is likely_delayed"
  end

  test "DST gaps run at the next valid time, folds have one stable scheduled key" do
    parcel = %Parcel{metadata: %{"destination_timezone" => "Europe/Zurich"}}
    config = %Settings{morning_time: ~T[02:30:00], evening_enabled: false}

    gap = Work.slots(parcel, config, ~U[2026-03-29 12:00:00Z])
    assert %{at: ~U[2026-03-29 01:00:00Z]} = Enum.find(gap, &(&1.key == "2026-03-29:morning"))

    fold = Work.slots(parcel, config, ~U[2026-10-25 12:00:00Z])

    assert [%{at: ~U[2026-10-25 00:30:00Z]}] =
             Enum.filter(fold, &(&1.key == "2026-10-25:morning"))

    deadline = facts("2026-10-25T02:30:00", ~U[2026-10-25 00:45:00Z])
    assert deadline.deadline == ~U[2026-10-25 01:30:00Z]
    refute deadline.expired?
  end

  test "carrier wall clocks without a reliable zone cannot establish an early deadline" do
    facts = facts("2026-12-01 21:00–22:00", @time, reliable_zone?: false)
    assert facts.estimate["date"] == "2026-12-01"
    assert facts.estimate["window_end"] == nil
    refute facts.expired?
    assert facts("2026-12-01T22:00:00+01:00", @time, reliable_zone?: false).expired?
  end

  test "scan age, distance, and genuine unknown customs are represented separately" do
    old = DateTime.add(@time, -600, :minute)

    event = %Event{
      stage: "in_transit",
      occurred_at: old,
      fingerprint: "internal",
      description: "RAW SCAN AND ADDRESS",
      location: "PRECISE LOCATION",
      data: %{
        "point" => %{"latitude" => 0, "longitude" => 0, "nested" => "PRIVATE"},
        "country_code" => "DE"
      }
    }

    facts =
      facts("2026-12-01", @time,
        events: [event],
        metadata: %{
          "destination_point" => %{"latitude" => 0, "longitude" => 4.5},
          "destination_country" => "CH",
          "service_name" => "private merchandise"
        }
      )

    assert facts.last_scan_age == 600
    assert facts.distance == 500
    assert facts.payload["customs_pending"] == nil
    assert facts.payload["last_scan_in_destination_country"] == false
    assert facts.payload["service"] == nil
    assert facts.payload["recent_events"] == [%{"status" => "in_transit", "minutes_ago" => 600}]
    assert Assessment.local(facts, :ai) == :ambiguous

    request = Jason.encode!(facts.payload)

    for secret <- [
          "RAW SCAN",
          "PRECISE LOCATION",
          "PRIVATE",
          "latitude",
          "longitude",
          "private merchandise",
          "internal"
        ] do
      refute request =~ secret
    end

    assert facts("2026-12-01", @time, events: [event]).distance == nil
  end

  test "ordinary final-stage progress and missing evidence resolve locally" do
    recent = %Event{
      stage: "out_for_delivery",
      occurred_at: DateTime.add(@time, -10, :minute),
      data: %{},
      fingerprint: "x"
    }

    assert %{"verdict" => "on_track"} =
             Assessment.local(
               facts("2026-12-01", @time, stage: recent.stage, events: [recent]),
               :ai
             )

    assert %{"verdict" => "insufficient_data"} =
             Assessment.local(
               facts("2026-12-01", @time, stage: "free text with private details"),
               :ai
             )

    assert %{"verdict" => "insufficient_data"} =
             Assessment.local(facts(nil, @time), :ai)
  end

  test "a recent distant scan and outstanding customs leave interpretation to the assessment" do
    scan = %Event{
      stage: "customs",
      occurred_at: DateTime.add(@time, -10, :minute),
      data: %{"point" => %{"latitude" => 0, "longitude" => 0}},
      fingerprint: "customs-event"
    }

    facts =
      facts("2026-12-02T01:00:00+01:00", @time,
        stage: "customs",
        events: [scan],
        metadata: %{
          "customs_pending" => true,
          "destination_point" => %{"latitude" => 0, "longitude" => 4.5}
        }
      )

    assert facts.distance == 500
    assert facts.last_scan_age == 10
    assert facts.minutes_remaining == 120
    assert Assessment.local(facts, :ai) == :ambiguous

    assert {:ok, _} =
             Assessment.validate(
               %{
                 "verdict" => "potential_delay",
                 "reason_codes" => ["customs_pending", "insufficient_transit_time"],
                 "summary" => "The current estimate may be delayed.",
                 "explanation" =>
                   "Customs is pending and the latest scan was approximately 500 km away. The explicit window ends in two hours."
               },
               facts
             )
  end

  test "validates closed enums, lengths, shape, and deterministic claims" do
    facts = facts("2026-12-01", @time)

    accepted = %{
      "verdict" => "uncertain",
      "reason_codes" => ["missing_information"],
      "summary" => "The estimate remains uncertain.",
      "explanation" => "The latest scan shows the parcel is still in transit."
    }

    assert {:ok, ^accepted} = Assessment.validate(accepted, facts)

    for patch <- [
          %{"verdict" => "untrusted_atom_text"},
          %{"reason_codes" => ["delivery_guaranteed"]},
          %{"reason_codes" => []},
          %{"reason_codes" => ["customs_pending"]},
          %{"reason_codes" => ["deadline_passed"], "verdict" => "estimate_missed"},
          %{"summary" => String.duplicate("a", 181)},
          %{"summary" => "One. Two."},
          %{"summary" => "<b>markup</b>"},
          %{"summary" => "85% likely."},
          %{"explanation" => "One. Two. Three. Four."},
          %{"extra" => 1}
        ] do
      assert {:error, :invalid_assessment} =
               Assessment.validate(Map.merge(accepted, patch), facts)
    end

    assert {:error, :invalid_assessment} =
             Assessment.validate(Map.delete(accepted, "summary"), facts)
  end

  test "notification decisions use verdict transitions and the estimate only" do
    a = %Assessment{verdict: "on_track", estimate: %{"date" => "2026-12-01"}}
    risk = %{a | verdict: "potential_delay", summary: "Possible delay."}
    missed = %{a | verdict: "estimate_missed"}

    refute Assessment.alert?(nil, a)
    assert Assessment.alert?(a, risk)
    refute Assessment.alert?(risk, %{risk | summary: "Different wording."})
    assert Assessment.alert?(risk, a)
    assert Assessment.alert?(nil, missed)
    refute Assessment.alert?(missed, missed)
    assert Assessment.alert?(missed, %{missed | estimate: %{"date" => "2026-12-02"}})
  end

  defp facts(estimate, now, options \\ []) do
    parcel = %Parcel{
      last_synced_at: DateTime.add(now, -5, :minute),
      stage: Keyword.get(options, :stage, "in_transit"),
      metadata: Map.put(Keyword.get(options, :metadata, %{}), "expected_delivery", estimate)
    }

    Context.build(
      parcel,
      Keyword.get(options, :events, []),
      [],
      %{
        zone: Keyword.get(options, :zone, "Europe/Zurich"),
        zone_reliable?: Keyword.get(options, :reliable_zone?, true),
        history: %{"arbitrary" => "SECRET nested history"},
        accepted_at: nil,
        carrier: "Swiss Post"
      },
      now
    )
  end
end
