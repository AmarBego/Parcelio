defmodule Parcelio.Tracking.PollingPolicy do
  @moduledoc "Pure scheduling rules for routine parcel checks and failed attempts."

  alias Parcelio.Tracking.Time, as: ParcelTime

  @minute 60
  @hour 60 * @minute
  @day 24 * @hour
  @window_lead 30 * @minute
  @window_grace @hour
  @terminal ~w(delivered returned)
  @exceptions ~w(exception failed_attempt)
  @zone_database Tz.TimeZoneDatabase

  def terminal?(parcel) do
    not is_nil(parcel.archived_at) or parcel.stage in @terminal or parcel.status in @terminal
  end

  @doc """
  Returns the desired interval in seconds before upstream limits and jitter.

  The input contains the current stage and status, a destination time zone,
  and any known estimate bounds or timestamp for the current stage.
  """
  def desired_interval(parcel, now, mode, fixed_seconds) when mode in [:adaptive, :fixed] do
    cond do
      terminal?(parcel) -> nil
      mode == :fixed -> fixed_seconds
      true -> adaptive_interval(parcel, now)
    end
  end

  def next_check(nil, _anchor, _not_before, _seed), do: %{interval: nil, next_at: nil}

  def next_check(interval, anchor, not_before, seed) when interval > 0 do
    date = advance(anchor, interval, seed)
    %{interval: interval, next_at: later(date, not_before)}
  end

  @doc "Returns the delay between retry attempts before any upstream wait."
  def backoff_seconds(failures) when failures > 0 do
    min(@day, 5 * @minute * Integer.pow(2, min(failures - 1, 9)))
  end

  def advance(anchor, seconds, seed) do
    jitter_budget = min(30, div(seconds, 10))
    jitter = :erlang.phash2({seed, DateTime.to_unix(anchor)}, jitter_budget + 1)
    DateTime.add(anchor, seconds + jitter, :second)
  end

  def later(left, nil), do: left
  def later(nil, right), do: right
  def later(left, right), do: if(DateTime.after?(left, right), do: left, else: right)

  defp adaptive_interval(parcel, now) do
    local_now = DateTime.shift_zone!(now, parcel.zone, @zone_database)
    {phase, opens} = estimate_phase(parcel.estimate_from, parcel.estimate_to, local_now)

    parcel
    |> stage_interval(phase, now)
    |> overnight_interval(phase, local_now)
    |> check_before_window(opens, local_now)
  end

  defp stage_interval(parcel, phase, now) do
    cond do
      parcel.stage == "out_for_delivery" or parcel.status == "out_for_delivery" ->
        if phase == :overdue or stale_stage?(parcel.stage_since, now),
          do: 30 * @minute,
          else: 2 * @minute

      parcel.stage in @exceptions or parcel.status == "exception" ->
        if phase == :overdue, do: 30 * @minute, else: 15 * @minute

      parcel.stage == "ready_for_pickup" or parcel.status == "ready_for_pickup" ->
        30 * @minute

      phase in [:today, :near_window] ->
        5 * @minute

      phase in [:tomorrow, :before_window] ->
        20 * @minute

      (parcel.stage || parcel.status) in [
        nil,
        "unknown",
        "pending",
        "registered",
        "label_created"
      ] ->
        2 * @hour

      true ->
        30 * @minute
    end
  end

  defp stale_stage?(nil, _now), do: false
  defp stale_stage?(since, now), do: DateTime.diff(now, since, :second) >= @day

  defp overnight_interval(interval, :near_window, _local_now), do: interval

  defp overnight_interval(interval, _phase, local_now) do
    if local_now.hour >= 22 or local_now.hour < 7 do
      day = DateTime.to_date(local_now)
      morning = if local_now.hour >= 22, do: Date.add(day, 1), else: day

      boundary =
        ParcelTime.at_local_time(NaiveDateTime.new!(morning, ~T[07:00:00]), local_now.time_zone)

      max(interval, min(2 * @hour, DateTime.diff(boundary, local_now, :second)))
    else
      interval
    end
  end

  defp check_before_window(interval, nil, _now), do: interval

  defp check_before_window(interval, opens, now) do
    until_lead = DateTime.diff(opens, now, :second) - @window_lead
    if until_lead > 0, do: min(interval, max(2 * @minute, until_lead)), else: interval
  end

  defp estimate_phase(from, to, local_now) do
    zone = local_now.time_zone

    {opens, ends} = ParcelTime.timed_window(from, to, zone)

    cond do
      ends && DateTime.diff(local_now, ends, :second) > @window_grace ->
        {:overdue, nil}

      opens && ends && DateTime.diff(ends, opens, :second) in 0..@day ->
        phase =
          if DateTime.diff(opens, local_now, :second) <= @window_lead do
            :near_window
          else
            case date_phase(
                   DateTime.to_date(opens),
                   DateTime.to_date(ends),
                   DateTime.to_date(local_now)
                 ) do
              :today -> :before_window
              phase -> phase
            end
          end

        {phase, opens}

      true ->
        {date_phase(
           estimate_date(from, zone),
           estimate_date(to, zone),
           DateTime.to_date(local_now)
         ), nil}
    end
  end

  defp date_phase(_from, nil, _today), do: :none

  defp date_phase(from, to, today) do
    cond do
      Date.before?(to, today) -> :overdue
      Date.diff(from || to, today) == 1 -> :tomorrow
      Date.after?(from || to, today) -> :none
      true -> :today
    end
  end

  defp estimate_date(value, zone) when is_binary(value) do
    case ParcelTime.timed_estimate(value, zone) do
      %DateTime{} = time ->
        DateTime.to_date(time)

      nil ->
        case Date.from_iso8601(String.slice(value, 0, 10)) do
          {:ok, date} -> date
          _ -> nil
        end
    end
  end

  defp estimate_date(_, _), do: nil
end
