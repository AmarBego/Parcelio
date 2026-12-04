defmodule Parcelio.Tracking.Refresh do
  @moduledoc "Database-backed refresh claims and transactional tracking updates."

  import Ecto.Query
  import Ecto.Changeset, only: [apply_changes: 1, change: 2]
  alias Parcelio.{DeliveryIntelligence, Notifications, Repo, Tracking}
  alias Parcelio.Accounts.User

  alias Parcelio.Tracking.{
    Cooldown,
    Engine,
    Event,
    Parcel,
    PollingPolicy,
    Schedule,
    Scheduler,
    Snapshot,
    Time
  }

  @metadata_fields ~w(weight_kg dimensions_text service_name import_charges destination_country
    destination_country_name destination_timezone destination_point customs_pending delivery_calendar delivered_at pickup_point pickup_code pickup_deadline pickup_until collect_by collection_deadline last_update expected_delivery
    expected_delivery_from planned_events timezone)
  @exception_stages ~w(exception failed_attempt returned)

  def claim_next(now \\ Tracking.now()) do
    Repo.transact(
      fn ->
        if waiting?(Cooldown.retry_at(), now) do
          {:ok, nil}
        else
          claim_due(now)
        end
      end,
      mode: :immediate
    )
  end

  defp claim_due(now) do
    parcel =
      Repo.one(
        from p in Parcel,
          join: u in assoc(p, :user),
          where: u.status == :active,
          left_join: c in Cooldown,
          on: c.source == fragment("'carrier:' || coalesce(?, ?)", p.carrier_override, p.carrier),
          where: is_nil(c.retry_at) or c.retry_at <= ^now,
          where: is_nil(p.archived_at) and p.next_refresh_at <= ^now,
          where: is_nil(p.refresh_after) or p.refresh_after <= ^now,
          where: is_nil(p.lease_until) or p.lease_until <= ^now,
          order_by: [asc: p.next_refresh_at, asc: p.id],
          limit: 1
      )

    case parcel do
      nil ->
        {:ok, nil}

      parcel ->
        parcel
        |> change(
          lease_token: :crypto.strong_rand_bytes(16),
          lease_until: DateTime.add(now, 150, :second)
        )
        |> Repo.update()
    end
  end

  def run(%Parcel{lease_token: nil}), do: {:ok, nil}

  def run(%Parcel{} = parcel) do
    active =
      Repo.exists?(
        from p in Parcel,
          join: u in assoc(p, :user),
          where:
            p.id == ^parcel.id and p.lease_token == ^parcel.lease_token and u.status == :active
      )

    if active, do: perform(parcel), else: {:ok, nil}
  end

  defp perform(parcel) do
    Tracking.broadcast(parcel)
    now = Tracking.now()

    outcome =
      case blocked_until(parcel, nil, now) do
        nil -> Engine.lookup(parcel, &blocked_until(parcel, &1, Tracking.now()))
        date -> {:defer, date}
      end

    complete(parcel, outcome)
  end

  defp blocked_until(parcel, carrier, now) do
    date = Schedule.available_at(parcel, carrier)
    if waiting?(date, now), do: date
  end

  defp waiting?(nil, _now), do: false
  defp waiting?(date, now), do: DateTime.after?(date, now)

  def complete(%Parcel{} = claimed, outcome, now \\ Tracking.now()) do
    result =
      Repo.transact(
        fn ->
          Cooldown.record(outcome, now)

          case Repo.get(Parcel, claimed.id) do
            %Parcel{lease_token: token} = parcel
            when token == claimed.lease_token and is_binary(token) ->
              apply_outcome(parcel, outcome, now)

            _ ->
              {:ok, nil}
          end
        end,
        mode: :immediate
      )

    case result do
      {:ok, %Parcel{} = parcel} ->
        Tracking.broadcast(parcel)

        if match?({:ok, _, _}, outcome) do
          Scheduler.wake_notifications()
          Notifications.wake_browsers(parcel)
          DeliveryIntelligence.tracking_changed(parcel)
        end

      _ ->
        :ok
    end

    result
  end

  defp apply_outcome(
         parcel,
         {:ok, %{"carrier" => carrier, "result" => result} = body, status},
         now
       ) do
    events = save_events(parcel, carrier, result["events"], now)
    same_carrier = is_nil(parcel.carrier) or parcel.carrier == carrier
    previous = if same_carrier, do: parcel.metadata, else: %{}
    old_estimate = estimate(parcel.metadata)
    metadata = merge_metadata(previous, result)
    new_estimate = estimate(metadata)

    estimate_changed =
      old_estimate != new_estimate and
        (new_estimate != nil or result["expected_delivery_withdrawn"] == true)

    reported_status = first_present([result["status"]])
    reported_stage = first_present([result["current_stage"], reported_status])
    stage = reported_stage || if(same_carrier, do: parcel.stage)
    status_value = reported_status || if(same_carrier, do: parcel.status)
    stored_text = if same_carrier and stage == parcel.stage, do: parcel.status_text
    status_text = first_present([result["last_status_text"], stored_text])
    newest = first_scan(result["events"])
    older = same_carrier and older?(result["last_update"], previous["last_update"])

    {stage, status_value, status_text} =
      cond do
        older ->
          {parcel.stage, parcel.status, parcel.status_text}

        parcel.status == "delivered" and same_carrier and stage != "delivered" ->
          {"delivered", "delivered", parcel.status_text}

        stage == "delivered" or status_value == "delivered" ->
          {"delivered", "delivered", status_text}

        true ->
          {stage, status_value, status_text}
      end

    metadata =
      if older do
        previous
      else
        metadata
        |> Map.put(
          "partial",
          result["summary_only"] == true or result["history_truncated"] == true
        )
        |> merge_current_event(result["events"], newest, stage != parcel.stage)
        |> remember_stage_time(previous, parcel, stage, now)
      end

    estimate_changed = estimate_changed and not older

    snapshot =
      Repo.insert!(%Snapshot{
        parcel_id: parcel.id,
        response: body,
        http_status: status,
        successful: true,
        estimate: if(estimate_changed, do: new_estimate),
        estimate_changed: estimate_changed,
        inserted_at: now
      })

    delay =
      Enum.max([
        Engine.success_floor_seconds(carrier, stage),
        Engine.success_floor_seconds(carrier, result["current_stage"]),
        Engine.attempt_retry_seconds(body)
      ])

    refresh_after = DateTime.add(now, delay, :second)

    delivered_at =
      if status_value == "delivered" do
        case Time.instant(metadata["delivered_at"]) do
          %DateTime{} = timestamp -> DateTime.truncate(timestamp, :second)
          nil -> if(same_carrier, do: parcel.delivered_at)
        end
      end

    attrs = [
      carrier: carrier,
      carrier_name: Engine.carrier_name(carrier),
      carrier_url:
        Engine.carrier_url(carrier, result["canonical_tracking_number"] || parcel.tracking_number),
      stage: stage,
      status: status_value,
      status_text: status_text,
      metadata: metadata,
      delivered_at: delivered_at,
      last_synced_at: now,
      last_attempt_at: now,
      last_error: nil,
      carrier_candidates: %{},
      failures: 0,
      refresh_after: refresh_after,
      refresh_requested: false,
      lease_token: nil,
      lease_until: nil
    ]

    if is_nil(parcel.archived_at) and parcel.last_synced_at do
      kinds = notification_kinds(parcel, stage, status_value, metadata, events, estimate_changed)
      Notifications.enqueue(parcel, snapshot, kinds, now)
    end

    changeset = change(parcel, attrs)

    changeset =
      if same_carrier and Parcel.ready_for_pickup?(apply_changes(changeset)),
        do: changeset,
        else: change(changeset, pickup_by_id: nil)

    mode = Schedule.mode(Repo.get!(User, parcel.user_id))
    schedule = Schedule.automatic(apply_changes(changeset), mode, now)

    changeset |> change(schedule) |> Repo.update()
  end

  defp apply_outcome(parcel, {:defer, date}, _now) do
    next_refresh_at =
      if is_nil(parcel.archived_at) and
           (parcel.refresh_requested or not PollingPolicy.terminal?(parcel)),
         do: date

    parcel
    |> change(next_refresh_at: next_refresh_at, lease_until: nil, lease_token: nil)
    |> Repo.update()
  end

  defp apply_outcome(parcel, {:error, error}, now) do
    if is_map(error[:body]) do
      Repo.insert!(%Snapshot{
        parcel_id: parcel.id,
        response: error.body,
        http_status: error[:status],
        successful: false,
        inserted_at: now
      })
    end

    failures = parcel.failures + 1
    carrier = parcel.carrier_override || error[:carrier] || parcel.carrier
    needs_input? = error[:needs_input] == true

    delay =
      if needs_input? do
        error.retry
      else
        Enum.max([
          error.retry,
          Engine.failure_floor_seconds(carrier, parcel.stage),
          PollingPolicy.backoff_seconds(failures)
        ])
      end

    retry_at = DateTime.add(now, delay, :second)
    active? = not PollingPolicy.terminal?(parcel) and not needs_input?

    next_refresh_at =
      if active? do
        now
        |> PollingPolicy.advance(delay, parcel.id)
        |> PollingPolicy.later(Cooldown.retry_at(carrier))
      end

    parcel
    |> change(
      carrier_candidates: %{"choices" => error[:candidates] || []},
      last_error: error.message,
      last_attempt_at: now,
      failures: failures,
      refresh_after: retry_at,
      polling_interval_seconds: if(active?, do: delay),
      next_refresh_at: next_refresh_at,
      refresh_requested: false,
      lease_until: nil,
      lease_token: nil
    )
    |> Repo.update()
  end

  defp remember_stage_time(metadata, previous, parcel, stage, now) do
    since =
      if stage == parcel.stage do
        Time.instant(previous["polling_stage_since"] || previous["last_update"]) ||
          parcel.last_synced_at
      else
        Time.instant(metadata["last_update"])
      end

    Map.put(
      metadata,
      "polling_stage_since",
      DateTime.to_iso8601(since || Time.instant(metadata["last_update"]) || now)
    )
  end

  defp save_events(parcel, carrier, values, now) when is_list(values) do
    values
    |> Enum.filter(&is_map/1)
    |> Enum.with_index()
    |> Enum.map(fn {value, index} -> event_attrs(parcel, carrier, value, index, now) end)
    |> Enum.uniq_by(& &1.fingerprint)
    |> Enum.chunk_every(100)
    |> Enum.flat_map(fn rows ->
      {_, inserted} =
        Repo.insert_all(Event, rows,
          on_conflict: :nothing,
          conflict_target: [:parcel_id, :fingerprint],
          returning: [:id]
        )

      inserted
    end)
  end

  defp save_events(_parcel, _carrier, _values, _now), do: []

  defp event_attrs(parcel, carrier, value, index, now) do
    carrier_time = value["local_time"] || value["time"]

    known_instant =
      cond do
        value["time_zone_basis"] && value["local_time"] -> nil
        Map.has_key?(value, "instant") -> Time.instant(value["instant"])
        true -> Time.instant(value["time"])
      end

    occurred_at =
      if known_instant,
        do: DateTime.from_unix!(DateTime.to_unix(known_instant, :microsecond), :microsecond)

    fingerprint_time =
      cond do
        value["local_time"] -> value["local_time"]
        known_instant -> DateTime.to_iso8601(known_instant)
        true -> carrier_time
      end

    identity = {
      value["reporting_carrier"] || carrier,
      fingerprint_time,
      value["provider_code"],
      value["original_description"] || value["description"],
      value["location"]
    }

    %{
      parcel_id: parcel.id,
      fingerprint:
        :crypto.hash(:sha256, :erlang.term_to_binary(identity)) |> Base.encode16(case: :lower),
      occurred_at: occurred_at,
      carrier_time: carrier_time,
      sort_time: Time.event_key(carrier_time, known_instant),
      tie_order: value["tie_order"] || -index,
      description: value["description"],
      location: value["location"],
      stage: value["stage"],
      recipient_action: value["recipient_action"],
      data: value,
      inserted_at: now
    }
  end

  # Missing fields in partial replies leave the last reported parcel details intact.
  defp merge_metadata(previous, result) do
    values =
      result
      |> Map.take(@metadata_fields)
      |> Map.reject(fn {_key, value} -> value in [nil, ""] end)

    previous =
      if values["expected_delivery"] &&
           values["expected_delivery"] != previous["expected_delivery"],
         do: Map.delete(previous, "expected_delivery_from"),
         else: previous

    updated = Map.merge(previous, values)

    if result["expected_delivery_withdrawn"] == true and is_nil(values["expected_delivery"]) do
      Map.drop(updated, ["expected_delivery", "expected_delivery_from"])
    else
      updated
    end
  end

  defp estimate(metadata) do
    case metadata["expected_delivery"] do
      date when is_binary(date) -> %{"to" => date, "from" => metadata["expected_delivery_from"]}
      _ -> nil
    end
  end

  defp first_scan([%{} = event | _]), do: event
  defp first_scan(_), do: nil

  defp merge_current_event(metadata, _, nil, true), do: Map.delete(metadata, "recipient_action")
  defp merge_current_event(metadata, _, nil, false), do: metadata

  defp merge_current_event(metadata, events, newest, _stage_changed?) do
    action =
      Enum.find_value(
        Enum.take_while(events, fn event ->
          is_map(event) and
            (event["instant"] || event["time"]) == (newest["instant"] || newest["time"])
        end),
        & &1["recipient_action"]
      )

    metadata
    |> Map.put("recipient_action", action)
    |> put_location(newest["location"])
  end

  defp put_location(metadata, location) when is_binary(location) and location != "",
    do: Map.put(metadata, "latest_location", location)

  defp put_location(metadata, _), do: metadata

  defp older?(incoming, stored) do
    with %DateTime{} = incoming <- Time.instant(incoming),
         %DateTime{} = stored <- Time.instant(stored) do
      DateTime.before?(incoming, stored)
    else
      _ -> false
    end
  end

  defp notification_kinds(parcel, stage, status_value, metadata, events, estimate_changed) do
    [
      {"events", events != []},
      {"out_for_delivery", stage == "out_for_delivery" and stage != parcel.stage},
      {"delivered", stage == "delivered" and parcel.status != "delivered"},
      {"exception",
       (status_value == "exception" and parcel.status != "exception") or
         (stage in @exception_stages and stage != parcel.stage)},
      {"estimate", estimate_changed},
      {"recipient_action",
       metadata["recipient_action"] != nil and
         metadata["recipient_action"] != parcel.metadata["recipient_action"]}
    ]
    |> Enum.flat_map(fn {kind, occurred?} -> if occurred?, do: [kind], else: [] end)
  end

  defp first_present(values), do: Enum.find(values, &(&1 not in [nil, "", "unknown"]))
end
