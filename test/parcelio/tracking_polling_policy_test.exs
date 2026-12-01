defmodule Parcelio.Tracking.PollingPolicyTest do
  use ExUnit.Case, async: true

  alias Parcelio.Tracking.{PollingPolicy, Time}

  @day ~U[2026-12-01 12:00:00Z]

  test "uses the requested stage cadences during local daytime" do
    for {stage, minutes} <- [
          {"registered", 120},
          {"accepted", 30},
          {"in_transit", 30},
          {"out_for_delivery", 2},
          {"exception", 15},
          {"failed_attempt", 15},
          {"ready_for_pickup", 30}
        ] do
      assert desired(%{stage: stage}) == minutes * 60, stage
    end
  end

  test "prioritizes today and tomorrow in the destination time zone" do
    assert desired(%{estimate_to: "2026-12-01"}) == 5 * 60
    assert desired(%{estimate_to: "2026-12-02"}) == 20 * 60

    now = ~U[2026-12-02 01:00:00Z]
    assert desired(%{estimate_to: "2026-12-01", zone: "America/Los_Angeles"}, now) == 5 * 60
    assert desired(%{estimate_to: "2026-12-01", zone: "Asia/Tokyo"}, now) == 30 * 60
  end

  test "slows overnight, but wakes around a known window" do
    early = ~U[2026-12-01 05:00:00Z]
    assert desired(%{estimate_to: "2026-12-01"}, early) == 60 * 60

    window = %{estimate_to: "2026-12-01 07:00–09:00"}
    assert desired(window, early) == 30 * 60
    assert desired(window, ~U[2026-12-01 05:40:00Z]) == 5 * 60
  end

  test "accelerates for offset-based slots and slows again when they expire" do
    window = %{
      estimate_from: "2026-12-01T15:00:00+01:00",
      estimate_to: "2026-12-01T16:00:00+01:00"
    }

    assert desired(window) == 20 * 60
    assert desired(window, ~U[2026-12-01 13:40:00Z]) == 5 * 60
    assert desired(window, ~U[2026-12-01 16:30:00Z]) == 30 * 60
  end

  test "stale estimates and out-for-delivery scans lose their faster cadence" do
    assert desired(%{estimate_to: "2026-11-30", stage: "out_for_delivery"}) == 30 * 60

    assert desired(%{stage: "out_for_delivery", stage_since: DateTime.add(@day, -25, :hour)}) ==
             30 * 60

    assert desired(%{stage: "out_for_delivery", stage_since: DateTime.add(@day, -2, :hour)}) ==
             2 * 60
  end

  test "both modes stop for delivered, returned and archived parcels" do
    for attrs <- [%{status: "delivered"}, %{stage: "returned"}, %{archived_at: @day}],
        mode <- [:adaptive, :fixed] do
      assert desired(attrs, @day, mode) == nil
    end

    assert desired(%{stage: "out_for_delivery"}, ~U[2026-12-01 02:00:00Z], :fixed) == 3_600
  end

  test "uses capped exponential retry delays and bounded reproducible jitter" do
    assert Enum.map([1, 2, 3, 4, 20], &PollingPolicy.backoff_seconds/1) ==
             [300, 600, 1_200, 2_400, 86_400]

    dates = Enum.map(1..10, &PollingPolicy.advance(@day, 120, &1))
    assert Enum.all?(dates, &(DateTime.diff(&1, @day) in 120..132))
    assert length(Enum.uniq(dates)) > 1
    assert PollingPolicy.advance(@day, 120, 1) == hd(dates)

    upstream = DateTime.add(@day, 40, :minute)
    assert PollingPolicy.next_check(120, @day, upstream, 1) == %{interval: 120, next_at: upstream}
  end

  test "uses destination country time zones instead of an unrelated carrier's local time" do
    assert Time.destination_zone(
             %{"destination_country" => "JP", "timezone" => "Europe/Zurich"},
             nil
           ) == "Asia/Tokyo"

    assert Time.destination_zone(
             %{"destination_country" => "US", "timezone" => "America/Los_Angeles"},
             nil
           ) == "America/Los_Angeles"

    assert Time.destination_zone(%{"destination_timezone" => "America/New_York"}, "Europe/Zurich") ==
             "America/New_York"
  end

  defp desired(overrides, now \\ @day, mode \\ :adaptive) do
    defaults = %{
      stage: "in_transit",
      status: "in_transit",
      archived_at: nil,
      zone: "Europe/Zurich",
      estimate_from: nil,
      estimate_to: nil,
      stage_since: nil
    }

    defaults |> Map.merge(overrides) |> PollingPolicy.desired_interval(now, mode, 3_600)
  end
end
