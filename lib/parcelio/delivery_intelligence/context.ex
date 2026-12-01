defmodule Parcelio.DeliveryIntelligence.Context do
  @moduledoc "Computes local facts and builds the only shipment payload sent to OpenAI."

  alias Parcelio.Tracking.Time, as: ParcelTime

  @stages ~w(pending registered accepted in_transit out_for_delivery delivered customs failed_attempt ready_for_pickup returned exception cancelled)
  @recent 6
  @services %{
    "postpac economy" => "domestic_economy",
    "postpac priority" => "domestic_priority",
    "swiss-express «mond»" => "domestic_express",
    "ups standard" => "standard",
    "ups express" => "express",
    "dhl express worldwide" => "international_express"
  }

  defstruct [
    :payload,
    :hash,
    :estimate,
    :deadline,
    :expired?,
    :meaningful?,
    :today?,
    :distance,
    :last_scan_age,
    :minutes_remaining
  ]

  def recent_limit, do: @recent

  @doc "An illustrative payload built entirely from fictional shipment data."
  def example_payload do
    accepted_at = ~U[2026-11-30 14:30:00Z]

    parcel = %{
      stage: "in_transit",
      status: "in_transit",
      last_synced_at: ~U[2026-12-01 14:25:00Z],
      metadata: %{
        "expected_delivery" => "2026-12-01",
        "service_name" => "PostPac Priority",
        "destination_country" => "CH",
        "destination_point" => %{"latitude" => 46.6, "longitude" => 7.7}
      }
    }

    events = [
      %{
        stage: "in_transit",
        occurred_at: ~U[2026-12-01 13:45:00Z],
        fingerprint: "example-transit",
        data: %{"country_code" => "CH", "point" => %{"latitude" => 47.0, "longitude" => 8.0}}
      },
      %{stage: "accepted", occurred_at: accepted_at, fingerprint: "example-acceptance", data: %{}}
    ]

    facts =
      build(
        parcel,
        events,
        [],
        %{zone: "Europe/Zurich", carrier: "Swiss Post", accepted_at: accepted_at},
        ~U[2026-12-01 14:30:00Z]
      )

    facts.payload
  end

  def build(parcel, events, estimates, evidence, now) do
    local = DateTime.shift_zone!(now, evidence.zone)
    metadata = parcel.metadata
    reliable_zone? = Map.get(evidence, :zone_reliable?, true)

    {estimate, deadline, date} =
      estimate(
        metadata["expected_delivery_from"],
        metadata["expected_delivery"],
        local,
        reliable_zone?
      )

    latest = List.first(events)
    scan_age = age(latest && latest.occurred_at, now)
    stage = stage(parcel.stage || parcel.status)
    customs = customs(metadata)
    exception = delivery_exception(stage, parcel.status)
    distance = distance_km(point(latest), coordinates(metadata["destination_point"]))
    remaining = if deadline, do: DateTime.diff(deadline, now, :minute)

    payload = %{
      "current_time" => local |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
      "timezone" => local.time_zone,
      "carrier" => evidence.carrier,
      "service" => service(metadata),
      "status" => stage,
      "expected_delivery" => estimate,
      "minutes_remaining" => remaining,
      "estimate_expired" => expired?(deadline, now),
      "shipment_age_minutes" => age(evidence.accepted_at, now),
      "last_scan_age_minutes" => scan_age,
      "tracking_data_age_minutes" => age(parcel.last_synced_at, now),
      "last_scan_distance_to_destination_km" => distance,
      "last_scan_in_destination_country" => same_country(latest, metadata),
      "customs_pending" => customs,
      "delivery_exception" => exception,
      "estimate_changes" => length(estimates),
      "estimate_postponements" => postponements(estimates, local, reliable_zone?),
      "delivery_calendar" => calendar(metadata["delivery_calendar"]),
      "comparable_history" => nil,
      "recent_events" => Enum.map(Enum.take(events, @recent), &event_payload(&1, now))
    }

    signature =
      payload
      |> Map.drop(
        ~w(current_time tracking_data_age_minutes last_scan_age_minutes shipment_age_minutes minutes_remaining recent_events estimate_expired comparable_history)
      )
      |> Map.put("recent_scans", Enum.map(events, & &1.fingerprint))
      |> Map.put("confirmed_status", stage(parcel.status))
      |> Map.put("stage_since", ParcelTime.instant(metadata["polling_stage_since"]))

    %__MODULE__{
      payload: payload,
      hash: signature |> :erlang.term_to_binary([:deterministic]) |> hash(),
      estimate: estimate,
      deadline: deadline,
      expired?: expired?(deadline, now),
      meaningful?:
        stage not in [nil, "unknown", "pending"] or
          Enum.any?(events, &(stage(&1.stage) not in [nil, "unknown", "pending"])),
      today?: date == DateTime.to_date(local),
      distance: distance,
      last_scan_age: scan_age,
      minutes_remaining: remaining
    }
  end

  def service(%{"service_name" => name}) when is_binary(name),
    do: Map.get(@services, String.downcase(String.trim(name)))

  def service(_), do: nil

  def stage(nil), do: nil
  def stage(stage) when stage in @stages, do: stage
  def stage(_), do: "unknown"

  def estimate(from, to, local, reliable_zone? \\ true) do
    zone = local.time_zone

    {opens, ends} =
      if reliable_zone? do
        ParcelTime.timed_window(from, to, zone)
      else
        ParcelTime.timed_window(with_offset(from), with_offset(to), zone)
      end

    date = if ends, do: DateTime.to_date(ends), else: estimate_date(to, zone)
    timed? = not is_nil(ends)

    if date do
      deadline =
        ends ||
          ParcelTime.at_local_time(
            NaiveDateTime.new!(Date.add(date, 1), ~T[00:00:00]),
            zone,
            :later
          )

      {%{
         "date" => Date.to_iso8601(date),
         "window_start" =>
           if((timed? and opens) && opens != ends, do: DateTime.to_iso8601(opens)),
         "window_end" => if(timed?, do: DateTime.to_iso8601(ends)),
         "start_date" => date_string(iso_date(from))
       }, DateTime.shift_zone!(deadline, "Etc/UTC"), date}
    else
      {nil, nil, nil}
    end
  end

  defp with_offset(value) when is_binary(value) do
    if Regex.match?(~r/[T ]\d\d:\d\d.*(?:Z|[+-]\d\d:?\d\d)$/, value), do: value
  end

  defp with_offset(_), do: nil

  defp estimate_date(value, zone) do
    {_, clock} = ParcelTime.timed_window(nil, value, zone)
    if clock, do: DateTime.to_date(clock), else: iso_date(value)
  end

  defp iso_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp iso_date(_), do: nil
  defp date_string(nil), do: nil
  defp date_string(date), do: Date.to_iso8601(date)

  defp expired?(nil, _), do: false
  defp expired?(deadline, now), do: DateTime.compare(now, deadline) != :lt

  defp age(nil, _), do: nil

  defp age(time, now) do
    if DateTime.compare(time, now) != :gt, do: DateTime.diff(now, time, :minute)
  end

  defp event_payload(event, now),
    do: %{
      "status" => stage(event.stage) || "unknown",
      "minutes_ago" => age(event.occurred_at, now)
    }

  defp customs(%{"recipient_action" => action}) when action in ["duties", "documents", "tax_id"],
    do: true

  defp customs(%{"customs_pending" => value}) when is_boolean(value), do: value
  defp customs(_), do: nil

  defp delivery_exception(stage, raw_status) do
    cond do
      raw_status == "exception" or stage in ~w(exception failed_attempt) ->
        true

      stage in ~w(pending registered accepted in_transit out_for_delivery ready_for_pickup) ->
        false

      true ->
        nil
    end
  end

  defp same_country(nil, _), do: nil

  defp same_country(event, metadata) do
    with scan when not is_nil(scan) <- country(event.data["country_code"]),
         destination when not is_nil(destination) <- country(metadata["destination_country"]) do
      scan == destination
    else
      _ -> nil
    end
  end

  defp country(value) when is_binary(value) and byte_size(value) == 2 do
    if Regex.match?(~r/^[A-Z]{2}$/, value), do: value
  end

  defp country(_), do: nil

  defp calendar(%{} = calendar) do
    days =
      Map.new(~w(saturday sunday), fn day ->
        value = calendar[day]
        {day, if(is_boolean(value), do: value)}
      end)

    if Enum.any?(days, fn {_day, value} -> is_boolean(value) end), do: days
  end

  defp calendar(_), do: nil

  defp point(nil), do: nil
  defp point(event), do: coordinates(event.data["point"])

  defp coordinates(%{"latitude" => lat, "longitude" => lng})
       when is_number(lat) and is_number(lng) and lat >= -90 and lat <= 90 and lng >= -180 and
              lng <= 180,
       do: {lat, lng}

  defp coordinates(_), do: nil

  @doc "Great-circle separation rounded to the nearest 10 km."
  def distance_km({lat1, lng1}, {lat2, lng2}) do
    rad = :math.pi() / 180

    a =
      :math.sin((lat2 - lat1) * rad / 2) ** 2 +
        :math.cos(lat1 * rad) * :math.cos(lat2 * rad) *
          :math.sin((lng2 - lng1) * rad / 2) ** 2

    round(2 * 6_371 * :math.asin(:math.sqrt(min(1.0, max(0.0, a)))) / 10) * 10
  end

  def distance_km(_, _), do: nil

  defp postponements(estimates, local, reliable_zone?) do
    estimates
    |> Enum.reverse()
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.count(fn
      [%{estimate: %{"to" => from}}, %{estimate: %{"to" => to}}] ->
        with {_, %DateTime{} = earlier, _} <- estimate(nil, from, local, reliable_zone?),
             {_, %DateTime{} = later, _} <- estimate(nil, to, local, reliable_zone?) do
          DateTime.after?(later, earlier)
        else
          _ -> false
        end

      _ ->
        false
    end)
  end

  def hash(binary), do: :crypto.hash(:sha256, binary) |> Base.encode16(case: :lower)
end
