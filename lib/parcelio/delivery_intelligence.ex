defmodule Parcelio.DeliveryIntelligence do
  @moduledoc "Account-scoped Delivery Intelligence configuration and assessment history."

  import Ecto.Query
  import Ecto.Changeset
  alias Parcelio.{Accounts, Repo, Tracking}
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

  alias Parcelio.Tracking.{Engine, Event, Parcel, Scheduler, Snapshot, Time}

  @terminal ~w(delivered returned cancelled canceled)
  @alerts Assessment.warning_verdicts()

  def subscribe(%Scope{user: user}), do: Phoenix.PubSub.subscribe(Parcelio.PubSub, topic(user.id))

  def broadcast(user_id) do
    Phoenix.PubSub.broadcast(Parcelio.PubSub, topic(user_id), :delivery_intelligence_changed)
  end

  defp topic(user_id), do: "delivery-intelligence:#{user_id}"

  @personal_fields ~w(mode timezone morning_enabled evening_enabled morning_time evening_time manual_enabled)a

  def personal_configuration(user_id),
    do: Repo.get(Settings, user_id) || %Settings{user_id: user_id}

  def configuration(user_id) do
    SharedProvider.merge(personal_configuration(user_id), SharedProvider.get())
  end

  def assessment_configuration(user_id), do: effective_mode(configuration(user_id))

  defp effective_mode(config) do
    if config.mode == :ai and
         (not config.provider_selected or not Settings.consent?(config) or
            (Settings.key_required?(config) and not Settings.key_configured?(config))) do
      %{config | mode: :local}
    else
      config
    end
  end

  def settings(%Scope{user: user} = scope, now \\ Tracking.now()) do
    config = configuration(user.id)
    admin? = Accounts.administrator?(scope)

    %{
      config: Settings.redact(config),
      active_mode: effective_mode(config).mode,
      key_configured?: Settings.key_configured?(config),
      configured_keys:
        if(admin?,
          do:
            Map.new([:openai, :claude, :compatible], &{&1, Settings.key_configured?(config, &1)}),
          else: %{}
        ),
      usage: if(admin?, do: Usage.stats(config, now)),
      legacy_openai_key?:
        admin? and Settings.key_configured?(personal_configuration(user.id), :openai),
      tested?: not is_nil(config.verified_at),
      test_pending?: not is_nil(config.test_at) or future?(config.test_lease_until, now)
    }
  end

  def save_settings(%Scope{user: user} = scope, attrs, now \\ Tracking.now()) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
    shared_attrs = Map.take(attrs, Enum.map(SharedProvider.fields(), &Atom.to_string/1))

    result =
      Repo.transact(
        fn ->
          with %User{} = actor <- Accounts.active_user(scope),
               {:ok, provider} <- save_provider_settings(actor, shared_attrs),
               {:ok, _} <- save_personal_settings(user.id, attrs, provider, now) do
            {:ok, {configuration(user.id), shared_attrs != %{}}}
          else
            nil -> {:error, :forbidden}
            error -> error
          end
        end,
        mode: :immediate
      )

    case result do
      {:ok, {config, provider_changed?}} ->
        if provider_changed?, do: broadcast_provider()
        refresh_personal_work(config, now)
        {:ok, Settings.redact(config)}

      error ->
        redact_result(error)
    end
  end

  defp save_provider_settings(_actor, attrs) when map_size(attrs) == 0,
    do: {:ok, SharedProvider.get()}

  defp save_provider_settings(%User{role: :administrator}, attrs) do
    provider = SharedProvider.get()
    changeset = Settings.changeset(provider, attrs)

    cond do
      changeset.changes == %{} and changeset.valid? ->
        {:ok, provider}

      Enum.any?([:model, :effort, :max_input_bytes, :max_output_tokens], &changed?(changeset, &1)) ->
        SharedProvider.bump(changeset, provider)

      true ->
        changeset
        |> put_change(:revision, provider.revision + 1)
        |> SharedProvider.save(provider)
    end
  end

  defp save_provider_settings(_, _), do: {:error, :forbidden}

  defp save_personal_settings(user_id, attrs, provider, now) do
    profile = personal_configuration(user_id)
    config = SharedProvider.merge(profile, provider)
    field = Settings.consent_field(provider.provider)
    personal_attrs = Map.take(attrs, Enum.map([field | @personal_fields], &Atom.to_string/1))
    target = Settings.target(provider)

    validation_config =
      if Map.has_key?(personal_attrs, "mode") or
           Map.has_key?(personal_attrs, Atom.to_string(field)),
         do: config,
         else: %{config | mode: :local}

    changeset = Settings.changeset(validation_config, personal_attrs)

    changeset =
      if Map.has_key?(attrs, "consent_target") and attrs["consent_target"] != target do
        add_error(changeset, field, "review consent for the current provider")
      else
        changeset
      end

    cond do
      personal_attrs == %{} ->
        {:ok, profile}

      changeset.valid? ->
        # Store only personal fields. A prior consent is tied to the provider the account reviewed.
        fields = changeset.changes |> Map.take([field | @personal_fields])

        fields =
          if Map.has_key?(personal_attrs, Atom.to_string(field)),
            do:
              Map.merge(fields, %{field => get_field(changeset, field), consent_target: target}),
            else: fields

        fields =
          if Enum.any?(
               ~w(mode timezone morning_enabled morning_time evening_enabled evening_time)a,
               &Map.has_key?(fields, &1)
             ),
             do: Map.put(fields, :schedule_since, now),
             else: fields

        changes = Map.put(fields, :revision, profile.revision + 1)
        changeset = change(profile, changes)
        if profile.inserted_at, do: Repo.update(changeset), else: Repo.insert(changeset)

      true ->
        {:error, changeset}
    end
  end

  def save_connection(scope, attrs, _now \\ Tracking.now()) do
    change_provider(scope, fn config ->
      changeset = choose_connection(config, attrs)

      if changeset.valid? and changeset.changes == %{},
        do: {:ok, config},
        else: SharedProvider.bump(changeset, config)
    end)
  end

  defp choose_connection(config, attrs) do
    changeset =
      config |> Settings.connection_changeset(attrs) |> put_change(:provider_selected, true)

    provider = get_field(changeset, :provider)

    changeset =
      if changed?(changeset, :provider) or changed?(changeset, :compatible_url),
        do: change(changeset, input_price: nil, cached_price: nil, output_price: nil),
        else: changeset

    changeset =
      if changed?(changeset, :provider) and provider in [:openai, :claude],
        do: put_change(changeset, :model, Settings.default_model(provider)),
        else: changeset

    if changed?(changeset, :compatible_url),
      do: change(changeset, compatible_key_ciphertext: nil),
      else: changeset
  end

  def disable_provider(scope) do
    change_provider(scope, fn config ->
      config
      |> change(provider_selected: false)
      |> SharedProvider.bump(config)
    end)
  end

  def save_key(scope, key, target \\ nil), do: update_key(scope, {:save, key}, target)
  def remove_key(scope, target \\ nil), do: update_key(scope, :remove, target)

  def save_key_and_test(%Scope{user: user} = scope, key, attrs, origin, target) do
    change_provider(scope, fn config ->
      changeset = choose_connection(config, attrs)
      selected = apply_changes(changeset)

      with true <- changeset.valid?,
           true <- origin == Settings.target(config) and target == Settings.target(selected),
           {:ok, cipher} <- Settings.seal(0, key, selected.provider) do
        changeset
        |> put_change(Settings.key_field(selected.provider), cipher)
        |> SharedProvider.bump(config, test_at: Tracking.now(), test_user_id: user.id)
      else
        false -> {:error, :configuration_changed}
        error -> error
      end
    end)
  end

  def move_legacy_openai_key(%Scope{user: user} = scope) do
    change_provider(scope, fn config ->
      legacy = personal_configuration(user.id)

      with false <- Settings.key_configured?(config, :openai),
           {:ok, key} <- Settings.open(%{legacy | provider: :openai}),
           {:ok, cipher} <- Settings.seal(0, key, :openai),
           {:ok, _} <- Repo.update(change(legacy, key_ciphertext: nil)) do
        config
        |> change(
          provider: :openai,
          provider_selected: true,
          key_ciphertext: cipher,
          model:
            if(legacy.provider == :openai,
              do: legacy.model,
              else: Settings.default_model(:openai)
            ),
          effort: legacy.effort,
          input_price: legacy.input_price,
          cached_price: legacy.cached_price,
          output_price: legacy.output_price,
          daily_limit: legacy.daily_limit,
          monthly_limit: legacy.monthly_limit,
          max_input_bytes: legacy.max_input_bytes,
          max_output_tokens: legacy.max_output_tokens
        )
        |> SharedProvider.bump(config)
      else
        true -> {:error, :configuration_changed}
        error -> error
      end
    end)
  end

  defp update_key(scope, operation, target) do
    change_provider(scope, fn config ->
      with true <- is_nil(target) or target == Settings.target(config),
           {:ok, cipher} <- encrypt_key(config, operation) do
        changeset =
          change(config, [
            {Settings.key_field(config.provider), cipher},
            {:provider_selected, is_binary(cipher) or not Settings.key_required?(config)}
          ])

        SharedProvider.bump(changeset, config)
      else
        false -> {:error, :configuration_changed}
        error -> error
      end
    end)
  end

  defp encrypt_key(_, :remove), do: {:ok, nil}
  defp encrypt_key(config, {:save, key}), do: Settings.seal(0, key, config.provider)

  def test_connection(%Scope{user: user} = scope, now \\ Tracking.now()) do
    result =
      change_provider(scope, fn config ->
        cond do
          Settings.key_required?(config) and not Settings.key_configured?(config) ->
            {:error, :key_missing}

          match?({:error, _}, Client.endpoint(config)) ->
            {:error, :invalid_endpoint}

          is_nil(Settings.pricing(config)) ->
            {:error, :pricing_missing}

          config.test_at || future?(config.test_lease_until, now) ->
            {:error, :request_running}

          true ->
            config
            |> change(test_at: now, test_user_id: user.id, connection_error: nil)
            |> SharedProvider.save(config)
        end
      end)

    with {:ok, _} <- result, do: :ok
  end

  defp change_provider(scope, fun) do
    result =
      Repo.transact(
        fn ->
          if Accounts.administrator?(scope),
            do: fun.(SharedProvider.get()),
            else: {:error, :forbidden}
        end,
        mode: :immediate
      )

    case result do
      {:ok, config} ->
        if config.test_at, do: Scheduler.wake_assessments()
        broadcast_provider()
        {:ok, Settings.redact(configuration(scope.user.id))}

      error ->
        redact_result(error)
    end
  end

  defp redact_result({:error, %Ecto.Changeset{} = cs}),
    do: {:error, %{cs | data: Settings.redact(cs.data)}}

  defp redact_result(result), do: result

  def broadcast_provider do
    for id <- Repo.all(from u in User, where: u.status == :active, select: u.id),
        do: broadcast(id)

    :ok
  end

  defp refresh_personal_work(config, now) do
    ids = Repo.all(from p in Parcel, where: p.user_id == ^config.user_id, select: p.id)

    if config.mode != :disabled do
      Enum.each(ids, &mark_dirty(&1, now))
      Scheduler.wake_assessments()
    end

    Enum.each(ids, &Tracking.broadcast(%Parcel{id: &1, user_id: config.user_id}))
    broadcast(config.user_id)
  end

  def request(%Scope{user: user} = scope, id, now \\ Tracking.now()) do
    result =
      Repo.transact(
        fn ->
          config = configuration(user.id)

          with %Parcel{} = parcel <- Tracking.get_owned(scope, id),
               false <- terminal?(parcel) or config.mode == :disabled or not config.manual_enabled do
            job = Repo.get(Job, parcel.id) || %Job{parcel_id: parcel.id}

            cond do
              job.trigger || job.manual_at || future?(job.lease_until, now) ->
                {:error, :request_running}

              job.manual_last_at && DateTime.diff(now, job.manual_last_at, :second) < 120 ->
                {:error, :manual_cooldown}

              true ->
                job
                |> change(manual_at: now, manual_last_at: now, run_at: now, last_error: nil)
                |> Repo.insert_or_update()
            end
          else
            nil -> {:error, :not_found}
            true -> {:error, :assessment_disabled}
          end
        end,
        mode: :immediate
      )

    case result do
      {:ok, job} ->
        Scheduler.wake_assessments()
        Tracking.broadcast(%Parcel{id: job.parcel_id, user_id: user.id})
        :ok

      error ->
        error
    end
  end

  def tracking_changed(%Parcel{} = parcel) do
    if Repo.exists?(
         from s in Settings, where: s.user_id == ^parcel.user_id and s.mode != :disabled
       ) do
      now = Tracking.now()

      if terminal?(parcel) do
        from(a in Assessment, where: a.parcel_id == ^parcel.id and is_nil(a.outdated_at))
        |> Repo.update_all(set: [outdated_at: now])
      else
        mark_dirty(parcel.id, now)
        Scheduler.wake_assessments()
      end
    end

    :ok
  rescue
    # An assessment queue failure cannot turn a successful tracking refresh into a failure.
    _ -> :ok
  end

  defp mark_dirty(parcel_id, now) do
    Repo.insert_all(Job, [%{parcel_id: parcel_id, run_at: now, dirty: true}],
      conflict_target: [:parcel_id],
      on_conflict:
        from(j in Job,
          update: [
            set: [
              dirty: true,
              run_at: fragment("CASE WHEN ? IS NULL THEN ? ELSE ? END", j.trigger, ^now, j.run_at)
            ]
          ]
        )
    )
  end

  def terminal?(parcel),
    do:
      not is_nil(parcel.archived_at) or not is_nil(parcel.delivered_at) or
        parcel.status in @terminal or parcel.stage in @terminal

  def future?(nil, _now), do: false
  def future?(time, now), do: DateTime.after?(time, now)

  def zone(parcel, config),
    do:
      Time.destination_zone(parcel.metadata, Engine.carrier_zone(parcel.carrier), config.timezone)

  def facts(parcel, config, now) do
    events =
      Repo.all(
        from e in Event,
          where: e.parcel_id == ^parcel.id,
          order_by: [desc_nulls_last: e.sort_time, desc: e.tie_order, desc: e.id],
          limit: ^Context.recent_limit()
      )

    estimates =
      Repo.all(
        from s in Snapshot,
          where: s.parcel_id == ^parcel.id and s.successful and s.estimate_changed,
          order_by: [desc: s.id],
          select: %{estimate: s.estimate}
      )

    accepted_at =
      Repo.one(
        from e in Event,
          where: e.parcel_id == ^parcel.id and e.stage == "accepted",
          select: min(e.occurred_at)
      )

    carrier = get_in(Engine.catalog(), [parcel.carrier, "displayName"])

    {zone, reliable?} =
      Time.destination_zone_info(
        parcel.metadata,
        Engine.carrier_zone(parcel.carrier),
        config.timezone
      )

    Context.build(
      parcel,
      events,
      estimates,
      %{zone: zone, zone_reliable?: reliable?, accepted_at: accepted_at, carrier: carrier},
      now
    )
  end

  def add_history(facts, parcel) do
    service = Context.service(parcel.metadata)

    if parcel.carrier && service do
      samples =
        Repo.all(
          from p in Parcel,
            join: event in Event,
            on: event.parcel_id == p.id,
            where:
              p.user_id == ^parcel.user_id and p.carrier == ^parcel.carrier and
                p.status == "delivered",
            where:
              not is_nil(p.delivered_at) and event.stage == "accepted" and
                not is_nil(event.occurred_at),
            group_by: p.id,
            order_by: [desc: p.delivered_at],
            limit: 40,
            select: {p.metadata, p.delivered_at, min(event.occurred_at)}
        )

      durations =
        Enum.flat_map(samples, fn {meta, delivered, accepted} ->
          elapsed = DateTime.diff(delivered, accepted, :minute)
          if Context.service(meta) == service and elapsed > 0, do: [elapsed], else: []
        end)
        |> Enum.sort()

      size = length(durations)

      if size >= 5 do
        median = div(Enum.at(durations, div(size - 1, 2)) + Enum.at(durations, div(size, 2)), 2)

        put_in(facts.payload["comparable_history"], %{
          "observations" => size,
          "median_acceptance_to_delivery_minutes" => median
        })
      else
        facts
      end
    else
      facts
    end
  end

  def latest(parcel_id),
    do:
      Repo.one(
        from a in Assessment, where: a.parcel_id == ^parcel_id, order_by: [desc: a.id], limit: 1
      )

  def fresh?(assessment, parcel, facts, now) do
    not terminal?(parcel) and is_nil(assessment.outdated_at) and
      assessment.context_hash == facts.hash and
      (is_nil(assessment.fresh_until) or future?(assessment.fresh_until, now))
  end

  def presentation(%Scope{user: user} = scope, %Parcel{id: id}, now) do
    if parcel = Tracking.get(scope, id) do
      presentation_for(parcel, configuration(parcel.user_id), user.id == parcel.user_id, now)
    else
      empty_presentation()
    end
  end

  defp empty_presentation do
    %{
      enabled?: false,
      manual?: false,
      assessment: nil,
      alert: nil,
      fresh?: false,
      history: [],
      pending?: false,
      error: nil
    }
  end

  defp presentation_for(parcel, config, owner?, now) do
    facts = facts(parcel, config, now)
    enabled? = config.mode != :disabled
    job = if owner? and enabled?, do: Repo.get(Job, parcel.id)

    history =
      Repo.all(
        from a in Assessment, where: a.parcel_id == ^parcel.id, order_by: [desc: a.id], limit: 20
      )
      |> Enum.map(fn a ->
        %{id: a.id, record: a, fresh?: enabled? and fresh?(a, parcel, facts, now)}
      end)

    current = List.first(history)

    alert =
      if current && current.fresh? && Assessment.warning?(current.record), do: current.record

    %{
      enabled?: enabled? or history != [],
      manual?: enabled? and owner? and config.manual_enabled and not terminal?(parcel),
      assessment: current,
      alert: alert,
      history: history,
      pending?:
        not terminal?(parcel) and not is_nil(job) and
          (not is_nil(job.manual_at) or job.trigger in ["manual", "morning", "evening"]),
      error: job && job.last_error
    }
  end

  def list_alerts(_scope, [], _now), do: %{}

  def list_alerts(scope, parcels, now) do
    ids = Enum.map(parcels, & &1.id)

    latest_ids =
      from a in Assessment, where: a.parcel_id in ^ids, group_by: a.parcel_id, select: max(a.id)

    alerts =
      Repo.all(
        from a in Assessment,
          where: a.id in subquery(latest_ids) and a.verdict in @alerts,
          where: is_nil(a.outdated_at) and (is_nil(a.fresh_until) or a.fresh_until > ^now)
      )

    Map.new(alerts, fn assessment ->
      parcel = Tracking.get(scope, assessment.parcel_id)
      config = if parcel, do: configuration(parcel.user_id)

      {assessment.parcel_id,
       if(
         config && config.mode != :disabled &&
           fresh?(assessment, parcel, facts(parcel, config, now), now),
         do: assessment
       )}
    end)
  end

  def message(reason) do
    case to_string(reason) do
      "key_missing" ->
        "Save an API key for this provider to continue."

      "invalid_key_format" ->
        "Enter a valid API key."

      "key_form_expired" ->
        "The key form expired. Reload Settings and enter your key again."

      "credential_unreadable" ->
        "The saved key could not be decrypted. Replace it or restore the original application secret."

      "invalid_credentials" ->
        "The provider rejected the API key."

      "connection_required" ->
        "Test the provider connection before AI-assisted assessments can run."

      "unsupported_configuration" ->
        "The provider rejected the model or request configuration. Verify that the model supports JSON Schema structured output."

      "api_billing" ->
        "The provider reported insufficient quota or available credits."

      "api_rate_limit" ->
        "The provider rate limited the request."

      "api_wait" ->
        "External assessments are waiting for the provider’s retry period to end."

      "api_timeout" ->
        "The provider did not respond before the timeout."

      "api_unavailable" ->
        "The provider endpoint is temporarily unavailable."

      "invalid_assessment" ->
        "The response did not pass Parcelio’s validation."

      "incomplete_assessment" ->
        "The provider returned an incomplete assessment."

      "daily_limit" ->
        "The daily API request limit has been reached."

      "monthly_limit" ->
        "The estimated monthly spending limit has been reached."

      "pricing_missing" ->
        "Enter the model’s token prices in Advanced settings."

      "invalid_endpoint" ->
        "Enter a valid API base URL. Public endpoints require HTTPS."

      "configuration_changed" ->
        "The provider settings changed. Reload Settings and try again."

      "input_limit" ->
        "The request exceeds the configured input size."

      "manual_cooldown" ->
        "Wait two minutes between manual reassessments."

      "request_running" ->
        "An assessment or connection test is already queued."

      "assessment_disabled" ->
        "Reassessment is unavailable for this shipment."

      _ ->
        "The assessment could not be completed."
    end
  end
end
