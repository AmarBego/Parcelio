defmodule Parcelio.Tracking.Time do
  @moduledoc "Carrier timestamps and display in the configured local timezone."

  @zone_database Tz.TimeZoneDatabase

  @zone_table :tz
              |> :code.priv_dir()
              |> Path.join("tzdata*/zone1970.tab")
              |> Path.wildcard()
              |> List.last()
  @external_resource @zone_table

  @country_zones @zone_table
                 |> File.stream!()
                 |> Stream.reject(&String.starts_with?(&1, "#"))
                 |> Enum.reduce(%{}, fn line, zones ->
                   [countries, _coordinates, zone | _] = String.split(String.trim(line), "\t")

                   Enum.reduce(String.split(countries, ","), zones, fn country, zones ->
                     Map.update(zones, country, [zone], &[zone | &1])
                   end)
                 end)

  def instant(text) when is_binary(text) do
    case DateTime.from_iso8601(text) do
      {:ok, time, _offset} -> time
      _ -> nil
    end
  end

  def instant(_), do: nil

  def display_zone, do: "Europe/Zurich"

  def destination_zone(metadata, carrier_zone, fallback \\ display_zone()),
    do: elem(destination_zone_info(metadata, carrier_zone, fallback), 0)

  def destination_zone_info(metadata, carrier_zone, fallback) do
    country_zones = Map.get(@country_zones, metadata["destination_country"], [])
    reported = metadata["timezone"]

    cond do
      valid_zone?(metadata["destination_timezone"]) -> {metadata["destination_timezone"], true}
      reported in country_zones -> {reported, true}
      carrier_zone in country_zones -> {carrier_zone, true}
      match?([_], country_zones) -> {hd(country_zones), true}
      country_zones == [] and valid_zone?(reported) -> {reported, false}
      country_zones == [] and valid_zone?(carrier_zone) -> {carrier_zone, false}
      true -> {fallback, false}
    end
  end

  defp valid_zone?(zone) when is_binary(zone),
    do: match?({:ok, _}, DateTime.shift_zone(~U[2026-01-01 00:00:00Z], zone, Tz.TimeZoneDatabase))

  defp valid_zone?(_), do: false

  def localize(datetime), do: DateTime.shift_zone!(datetime, display_zone())

  def display(nil), do: nil

  def display(%DateTime{} = datetime) do
    datetime |> localize() |> Calendar.strftime("%d %b %Y, %H:%M %Z")
  end

  def display(value) when is_binary(value) do
    case instant(value) do
      %DateTime{} = instant -> display(instant)
      nil -> display_wall_clock(value)
    end
  end

  def display_wall_clock(value) do
    case Date.from_iso8601(value) do
      {:ok, date} ->
        Calendar.strftime(date, "%d %b %Y")

      _ ->
        case NaiveDateTime.from_iso8601(value) do
          {:ok, clock} -> Calendar.strftime(clock, "%d %b %Y, %H:%M") <> " (carrier local time)"
          _ -> value
        end
    end
  end

  def event_key(_time, %DateTime{} = instant),
    do: instant |> DateTime.to_naive() |> NaiveDateTime.to_iso8601()

  # Approximate ordering of a wall clock only. The event retains its original
  # string and has no UTC occurrence time unless the carrier gave an offset.
  def event_key(time, nil) when is_binary(time) do
    with {:ok, clock} <- NaiveDateTime.from_iso8601(time),
         {:ok, zoned} <- DateTime.from_naive(clock, display_zone()) do
      zoned
      |> DateTime.shift_zone!("Etc/UTC")
      |> DateTime.to_naive()
      |> NaiveDateTime.to_iso8601()
    else
      _ -> String.replace(time, " ", "T", global: false)
    end
  end

  def event_key(_, _), do: nil

  def timed_window(from, to, zone) do
    case compact_window(to, zone) do
      {_, _} = window ->
        window

      nil ->
        ends = timed_estimate(to, zone, :later)
        {timed_estimate(from, zone) || ends, ends}
    end
  end

  defp compact_window(value, zone) when is_binary(value) do
    case Regex.run(~r/^(\d{4}-\d\d-\d\d)[ T](\d\d:\d\d)[–-](\d\d:\d\d)$/u, value) do
      [_, date, from, to] ->
        with %DateTime{} = opens <- timed_estimate("#{date}T#{from}", zone),
             %DateTime{} = ends <- timed_estimate("#{date}T#{to}", zone, :later),
             false <- DateTime.before?(ends, opens) do
          {opens, ends}
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp compact_window(_, _), do: nil

  def timed_estimate(value, zone, fold \\ :earlier)

  def timed_estimate(value, zone, fold) when is_binary(value) do
    value = String.replace(value, ~r/([T ]\d\d:\d\d)(?=Z|[+-]\d\d:?\d\d|$)/, "\\1:00")

    case instant(value) do
      %DateTime{} = instant ->
        DateTime.shift_zone!(instant, zone, @zone_database)

      nil ->
        case NaiveDateTime.from_iso8601(value) do
          {:ok, clock} -> at_local_time(clock, zone, fold)
          _ -> nil
        end
    end
  end

  def timed_estimate(_, _, _), do: nil

  def at_local_time(clock, zone, fold \\ :earlier) do
    case DateTime.from_naive(clock, zone, @zone_database) do
      {:ok, time} -> time
      {:ambiguous, earlier, later} -> if(fold == :later, do: later, else: earlier)
      {:gap, _before, after_gap} -> after_gap
    end
  end
end
