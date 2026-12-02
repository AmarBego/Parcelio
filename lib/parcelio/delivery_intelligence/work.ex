defmodule Parcelio.DeliveryIntelligence.Work do
  @moduledoc "Durable assessment execution in the existing supervised task scheduler."

  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]
  require Logger

  alias Parcelio.{DeliveryIntelligence, Notifications, Repo, Tracking}
  alias Parcelio.Accounts.{Scope, User}

  alias Parcelio.DeliveryIntelligence.{
    Assessment,
    Client,
    Context,
    Job,
    Settings,
    SharedProvider,
    Usage
  }

  alias Parcelio.Tracking.{Parcel, PollingPolicy, Schedule, Scheduler, Snapshot, Time}

  @terminal ~w(delivered returned cancelled canceled)
  @external ~w(manual morning evening)
  @retryable [:api_rate_limit, :api_timeout, :api_unavailable]
  @connection_errors [
    :invalid_endpoint,
    :invalid_credentials,
    :unsupported_configuration,
    :api_billing,
    :credential_unreadable
  ]
  @lease 120

  def run_next(now \\ Tracking.now()) do
    case claim(now) do
      {:ok, {:test, config}} -> run_test(config, now)
      {:ok, {job, parcel, config}} -> run_job(job, parcel, config, now)
      _ -> :idle
    end
  end

  def claim(now) do
    Repo.transact(
      fn ->
        test =
          Repo.one(
            from s in SharedProvider.query(),
              join: u in User,
              on: u.id == s.test_user_id and u.status == :active and u.role == :administrator,
              where: s.test_at <= ^now,
              where: is_nil(s.test_lease_until) or s.test_lease_until <= ^now,
              limit: 1
          )

        if test do
          with {:ok, _} <-
                 test
                 |> change(test_at: nil, test_lease_until: DateTime.add(now, @lease, :second))
                 |> Repo.update(),
               do: {:ok, {:test, DeliveryIntelligence.configuration(test.test_user_id)}}
        else
          claim_parcel(now)
        end
      end,
      mode: :immediate
    )
  end

  defp claim_parcel(now) do
    candidate =
      Repo.one(
        from p in Parcel,
          join: s in Settings,
          on: s.user_id == p.user_id,
          join: u in assoc(p, :user),
          where: u.status == :active,
          left_join: j in Job,
          on: j.parcel_id == p.id,
          where: s.mode != :disabled and is_nil(p.archived_at) and is_nil(p.delivered_at),
          where:
            (is_nil(p.stage) or p.stage not in @terminal) and
              (is_nil(p.status) or p.status not in @terminal),
          where: is_nil(j.parcel_id) or j.run_at <= ^now,
          where: is_nil(j.lease_until) or j.lease_until <= ^now,
          order_by: [desc_nulls_last: j.manual_at, asc_nulls_first: j.run_at, asc: p.id],
          select: {p, s, j},
          limit: 1
      )

    case candidate do
      nil ->
        {:ok, nil}

      {parcel, profile, job} ->
        config = DeliveryIntelligence.assessment_configuration(profile.user_id)
        job = job || %Job{parcel_id: parcel.id}
        attrs = select_work(job, parcel, config, now)
        token = :crypto.strong_rand_bytes(16)

        with {:ok, job} <-
               job
               |> change(
                 attrs ++ [lease_token: token, lease_until: DateTime.add(now, @lease, :second)]
               )
               |> Repo.insert_or_update(),
             do: {:ok, {job, parcel, config}}
    end
  end

  defp select_work(job, parcel, config, now) do
    due = due_slot(job, parcel, config, now)

    cond do
      (is_nil(job.trigger) and job.manual_at) && config.manual_enabled ->
        [trigger: "manual", period: nil, manual_at: nil, dirty: false]

      due && job.trigger != "manual" ->
        [
          trigger: due.trigger,
          period: due.key,
          last_slot: due.key,
          last_slot_at: due.at,
          manual_at: nil,
          dirty: false,
          attempts: 0,
          refresh_wait_at: nil
        ]

      job.trigger ->
        []

      true ->
        [trigger: "local", period: nil, manual_at: nil, dirty: false]
    end
  end

  defp run_test(config, now) do
    synthetic = %Parcel{
      metadata: %{"expected_delivery" => "2026-11-30"},
      stage: "in_transit",
      last_synced_at: ~U[2026-12-01 06:55:00Z]
    }

    facts =
      Context.build(
        synthetic,
        [],
        [],
        %{
          zone: "Europe/Zurich",
          carrier: "Example Carrier",
          accepted_at: ~U[2026-11-30 06:00:00Z]
        },
        ~U[2026-12-01 07:00:00Z]
      )

    reply = external(config, "connection_test", facts, now)

    Repo.transact(
      fn ->
        update_connection(config, reply, true, Tracking.now())
        {:ok, :worked}
      end,
      mode: :immediate
    )

    DeliveryIntelligence.broadcast_provider()
    :worked
  end

  defp run_job(job, parcel, config, now) do
    state =
      if DeliveryIntelligence.terminal?(parcel) or
           (job.trigger == "manual" and not config.manual_enabled),
         do: :ready,
         else: refresh_state(job, parcel, now)

    case state do
      :ready ->
        assess(job, parcel, config, now)

      {:wait, started_at} ->
        from(j in Job, where: j.parcel_id == ^job.parcel_id and j.lease_token == ^job.lease_token)
        |> Repo.update_all(
          set: [
            refresh_wait_at: started_at,
            run_at: DateTime.add(now, 15, :second),
            lease_until: nil,
            lease_token: nil
          ]
        )

        :worked
    end
  end

  defp refresh_state(%Job{trigger: trigger}, _, _) when trigger not in @external, do: :ready

  defp refresh_state(%Job{refresh_wait_at: waiting}, parcel, now) when not is_nil(waiting) do
    synced? = parcel.last_synced_at && DateTime.compare(parcel.last_synced_at, waiting) != :lt

    attempted? =
      parcel.last_attempt_at && DateTime.compare(parcel.last_attempt_at, waiting) != :lt

    if synced? || attempted? || DateTime.diff(now, waiting, :second) >= 90,
      do: :ready,
      else: {:wait, waiting}
  end

  defp refresh_state(_job, parcel, now) do
    stale? =
      is_nil(parcel.last_synced_at) or DateTime.diff(now, parcel.last_synced_at, :minute) >= 15

    cond do
      not stale? ->
        :ready

      Tracking.refreshing?(parcel) ->
        {:wait, now}

      parcel.last_error && is_nil(parcel.next_refresh_at) ->
        :ready

      DeliveryIntelligence.future?(Schedule.available_at(parcel), now) ->
        :ready

      true ->
        scope = Scope.for_user(Repo.get(User, parcel.user_id))

        case Tracking.schedule_refresh(scope, parcel.id) do
          {:ok, parcel} ->
            if DeliveryIntelligence.future?(Schedule.scheduled_at(parcel), now),
              do: :ready,
              else: {:wait, now}

          _ ->
            :ready
        end
    end
  end

  defp assess(job, parcel, config, now) do
    case capture(parcel.id, config, now) do
      {:ok, {parcel, facts, snapshot_id}} ->
        reply =
          if DeliveryIntelligence.terminal?(parcel) or
               (job.trigger == "manual" and not config.manual_enabled) do
            :skip
          else
            classify(job, parcel, config, facts, now)
          end

        finish(job, config, facts, snapshot_id, reply, now)

      {:error, :configuration_changed} ->
        finish(job, config, nil, nil, :skip, now)

      {:error, :not_found} ->
        :worked
    end
  end

  defp capture(parcel_id, config, now) do
    Repo.transact(fn ->
      with %Parcel{user_id: owner} = parcel when owner == config.user_id <-
             Repo.get(Parcel, parcel_id),
           %User{status: :active} <- Repo.get(User, owner),
           %{revision: revision, provider_revision: provider_revision}
           when revision == config.revision and provider_revision == config.provider_revision <-
             DeliveryIntelligence.assessment_configuration(config.user_id) do
        snapshot_id =
          Repo.one(
            from s in Snapshot,
              where: s.parcel_id == ^parcel.id and s.successful,
              order_by: [desc: s.id],
              limit: 1,
              select: s.id
          )

        {:ok, {parcel, DeliveryIntelligence.facts(parcel, config, now), snapshot_id}}
      else
        nil -> {:error, :not_found}
        _ -> {:error, :configuration_changed}
      end
    end)
  end

  defp classify(%Job{trigger: "manual"} = job, parcel, %Settings{mode: :ai} = config, facts, now),
    do: assess_external(job, parcel, config, facts, now)

  defp classify(job, parcel, config, facts, now) do
    case Assessment.local(facts, config.mode) do
      %{"verdict" => verdict} = result ->
        period = "fact:" <> verdict

        if (config.mode == :ai and fresh_ai_assessment?(parcel, facts, now)) or
             exists?(parcel.id, facts.hash, period, "local"),
           do: :skip,
           else: {:assessment, result, "local", period, nil}

      :ambiguous ->
        assess_external(job, parcel, config, facts, now)
    end
  end

  defp fresh_ai_assessment?(parcel, facts, now) do
    case DeliveryIntelligence.latest(parcel.id) do
      %Assessment{source: source} = assessment when source != "local" ->
        DeliveryIntelligence.fresh?(assessment, parcel, facts, now)

      _ ->
        false
    end
  end

  defp assess_external(job, parcel, config, facts, now) do
    period = assessment_period(job)
    source = Atom.to_string(config.provider)

    cond do
      config.mode != :ai or job.trigger not in @external ->
        :skip

      job.trigger != "manual" and far_future?(facts) and unchanged?(parcel.id, facts.hash) ->
        :skip

      exists?(parcel.id, facts.hash, period, source) ->
        :skip

      true ->
        facts = DeliveryIntelligence.add_history(facts, parcel)
        dispatch_key = "#{job.parcel_id}:#{period}:#{job.attempts}"

        case external(
               config,
               "assessment",
               facts,
               now,
               dispatch_key,
               {parcel.id, job.lease_token}
             ) do
          {:sent, {:ok, result}, request, _retry} ->
            {:assessment, result, source, period, {request, facts}}

          {:error, :request_already_dispatched} ->
            :skip

          reply ->
            reply
        end
    end
  end

  defp far_future?(%Context{estimate: %{"date" => date}, payload: payload}) do
    with {:ok, date} <- Date.from_iso8601(date),
         {:ok, today} <- Date.from_iso8601(String.slice(payload["current_time"], 0, 10)) do
      Date.diff(date, today) > 2
    else
      _ -> false
    end
  end

  defp far_future?(_), do: false

  defp unchanged?(parcel_id, hash),
    do: match?(%Assessment{context_hash: ^hash}, DeliveryIntelligence.latest(parcel_id))

  defp assessment_period(%Job{trigger: "manual", manual_last_at: requested_at}),
    do: "manual:#{DateTime.to_unix(requested_at)}"

  defp assessment_period(job), do: job.period

  defp exists?(parcel_id, hash, period, source),
    do:
      Repo.exists?(
        from a in Assessment,
          where:
            a.parcel_id == ^parcel_id and
              a.context_hash == ^hash and a.period == ^period and a.source == ^source,
          where: a.source != "local" or is_nil(a.outdated_at)
      )

  defp external(config, kind, facts, now, dispatch_key \\ nil, claim \\ nil) do
    with :ok <- Usage.available(config, kind, now),
         {:ok, body} <- Client.prepare(config, facts),
         {:ok, key} <- Settings.open(config),
         {:ok, request} <- Usage.reserve(config, kind, body, now, dispatch_key, claim) do
      {result, usage, retry} =
        case Usage.authorized(config, kind, claim) do
          :ok -> Client.send_request(config, key, body, facts)
          {:error, reason} -> {{:error, reason}, %{}, nil}
        end

      request = Usage.finish(request, result, usage, Tracking.now())
      {:sent, result, request, retry}
    end
  end

  defp finish(job, config, facts, snapshot_id, reply, now) do
    # Receipt can be later than the context time. Never claim freshness after a deadline.
    committed_at = PollingPolicy.later(Tracking.now(), now)

    result =
      Repo.transact(
        fn ->
          with %Job{lease_token: token} = current_job when token == job.lease_token <-
                 Repo.get(Job, job.parcel_id),
               %Parcel{user_id: owner} = current when owner == config.user_id <-
                 Repo.get(Parcel, job.parcel_id),
               %User{status: :active} <- Repo.get(User, owner) do
            latest_config = DeliveryIntelligence.assessment_configuration(config.user_id)
            current_facts = DeliveryIntelligence.facts(current, latest_config, committed_at)
            invalidate(current, current_facts, committed_at)

            if latest_config.revision == config.revision and
                 latest_config.provider_revision == config.provider_revision and
                 latest_config.mode != :disabled do
              persist_reply(
                current,
                current_job,
                config,
                facts,
                current_facts,
                snapshot_id,
                reply,
                now,
                committed_at
              )
            else
              clear_job(current_job, current, latest_config, current_facts, nil, committed_at)
            end

            {:ok, current}
          else
            _ -> {:ok, nil}
          end
        end,
        mode: :immediate
      )

    case result do
      {:ok, %Parcel{} = current} ->
        Tracking.broadcast(current)
        Notifications.wake_browsers(current)

      _ ->
        :ok
    end

    DeliveryIntelligence.broadcast(config.user_id)
    Scheduler.wake_notifications()
    :worked
  end

  defp persist_reply(
         parcel,
         job,
         config,
         facts,
         current_facts,
         snapshot_id,
         {:assessment, result, source, period, request_data},
         assessed_at,
         now
       ) do
    {request, supplied} = request_data || {nil, facts}
    cutoff = if facts.expired?, do: nil, else: facts.deadline

    outdated? =
      DeliveryIntelligence.terminal?(parcel) or facts.hash != current_facts.hash or
        (not is_nil(cutoff) and not DeliveryIntelligence.future?(cutoff, now))

    previous =
      Repo.one(
        from a in Assessment,
          where: a.parcel_id == ^parcel.id,
          where: is_nil(a.outdated_at) or a.outdated_at != a.inserted_at,
          order_by: [desc: a.id],
          limit: 1
      )

    assessment =
      Repo.insert!(%Assessment{
        parcel_id: parcel.id,
        snapshot_id: snapshot_id,
        request_id: request && request.id,
        trigger: job.trigger,
        source: source,
        verdict: result["verdict"],
        reason_codes: %{"values" => result["reason_codes"]},
        summary: result["summary"],
        explanation: result["explanation"],
        estimate: facts.estimate,
        context: supplied.payload,
        context_hash: facts.hash,
        period: period,
        version: if(source == "local", do: "local-v1", else: Client.version()),
        fresh_until: cutoff,
        outdated_at: if(outdated?, do: assessed_at),
        inserted_at: assessed_at
      })

    if not outdated? and Assessment.alert?(previous, assessment),
      do: Notifications.enqueue_assessment(parcel, assessment, now)

    if request, do: update_connection(config, {:sent, {:ok, result}, request, nil}, false, now)
    clear_job(job, parcel, config, current_facts, nil, now)
  end

  defp persist_reply(
         parcel,
         job,
         config,
         _facts,
         current_facts,
         _snapshot_id,
         reply,
         _assessed_at,
         now
       ) do
    update_connection(config, reply, false, now)

    error =
      case reply do
        {:sent, {:error, reason}, _, _} -> reason
        {:error, reason} -> reason
        _ -> nil
      end

    if error in @retryable and job.attempts == 0 and not DeliveryIntelligence.terminal?(parcel) do
      delay =
        case reply do
          {:sent, _, _, retry} -> max(30, retry || 0)
          _ -> 30
        end

      if delay <= 1_800 do
        job
        |> change(
          attempts: 1,
          run_at: DateTime.add(now, delay, :second),
          last_error: Atom.to_string(error),
          lease_token: nil,
          lease_until: nil
        )
        |> Repo.update!()
      else
        clear_job(job, parcel, config, current_facts, error, now)
      end
    else
      clear_job(job, parcel, config, current_facts, error, now)
    end
  end

  defp update_connection(config, reply, test?, now) do
    case reply do
      {:sent, {:ok, _}, _, _} ->
        put_connection(
          config,
          [
            verified_at: if(test?, do: now, else: config.verified_at || now),
            connection_error: nil,
            retry_at: nil
          ],
          test?
        )

      {:sent, {:error, reason}, _, retry} ->
        Logger.warning("Delivery Intelligence request failed (#{reason})")
        delay = if reason in @retryable, do: max(retry || 0, 30)
        changes = [connection_error: Atom.to_string(reason)]

        changes =
          if reason in @connection_errors or test?,
            do: Keyword.put(changes, :verified_at, nil),
            else: changes

        changes =
          if delay,
            do: Keyword.put(changes, :retry_at, DateTime.add(now, delay, :second)),
            else: changes

        put_connection(config, changes, test?)

      {:error, reason} when test? or reason == :credential_unreadable ->
        changes = [connection_error: Atom.to_string(reason)]

        changes =
          if reason == :credential_unreadable,
            do: Keyword.put(changes, :verified_at, nil),
            else: changes

        put_connection(config, changes, test?)

      _ ->
        :ok
    end
  end

  defp put_connection(config, changes, test?) do
    changes = if test?, do: Keyword.put(changes, :test_lease_until, nil), else: changes

    SharedProvider.status_update(config, changes)
  end

  defp invalidate(parcel, facts, now) do
    terminal = DeliveryIntelligence.terminal?(parcel)

    from(a in Assessment,
      where: a.parcel_id == ^parcel.id and is_nil(a.outdated_at),
      where: ^terminal or a.context_hash != ^facts.hash or a.fresh_until <= ^now
    )
    |> Repo.update_all(set: [outdated_at: now])
  end

  defp clear_job(job, parcel, config, facts, error, now) do
    next =
      unless config.mode == :disabled or DeliveryIntelligence.terminal?(parcel) do
        deadline = if DeliveryIntelligence.future?(facts.deadline, now), do: facts.deadline
        following = next_slot(parcel, config, now)
        earliest(if(job.dirty or job.manual_at, do: now), earliest(deadline, following))
      end

    job
    |> change(
      trigger: nil,
      period: nil,
      run_at: next,
      attempts: 0,
      refresh_wait_at: nil,
      lease_until: nil,
      lease_token: nil,
      last_error: if(error, do: Atom.to_string(error))
    )
    |> Repo.update!()
  end

  defp earliest(nil, date), do: date
  defp earliest(date, nil), do: date
  defp earliest(a, b), do: if(DateTime.before?(a, b), do: a, else: b)

  defp due_slot(job, parcel, config, now) do
    slots(parcel, config, now)
    |> Enum.filter(fn slot ->
      not DateTime.after?(slot.at, now) and slot.key != job.last_slot and
        (is_nil(job.last_slot_at) or DateTime.after?(slot.at, job.last_slot_at)) and
        (is_nil(config.schedule_since) or not DateTime.before?(slot.at, config.schedule_since))
    end)
    |> List.last()
  end

  defp next_slot(parcel, config, now),
    do:
      Enum.find_value(slots(parcel, config, now), fn slot ->
        if DateTime.after?(slot.at, now), do: slot.at
      end)

  @doc "Stable local window keys with an explicit fold choice and gap recovery."
  def slots(parcel, config, now) do
    zone = DeliveryIntelligence.zone(parcel, config)
    day = now |> DateTime.shift_zone!(zone) |> DateTime.to_date()

    hours = [
      {config.morning_enabled, config.morning_time, "morning"},
      {config.evening_enabled, config.evening_time, "evening"}
    ]

    for offset <- -1..1, {true, time, trigger} <- hours do
      date = Date.add(day, offset)

      at =
        date
        |> NaiveDateTime.new!(time)
        |> Time.at_local_time(zone)
        |> DateTime.shift_zone!("Etc/UTC")

      %{key: "#{date}:#{trigger}", at: at, trigger: trigger}
    end
    |> Enum.sort_by(&{DateTime.to_unix(&1.at), &1.trigger})
  end
end
