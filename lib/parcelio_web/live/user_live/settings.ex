defmodule ParcelioWeb.UserLive.Settings do
  use ParcelioWeb, :live_view

  import ParcelioWeb.ParcelComponents, only: [interval_label: 1]
  import ParcelioWeb.SettingsComponents

  alias Ecto.Changeset
  alias Parcelio.{Accounts, DeliveryIntelligence, Maintenance, Notifications, Tracking}
  alias Parcelio.Accounts.OIDC
  alias Parcelio.Maintenance.{Preferences, Snapshot}
  alias Parcelio.DeliveryIntelligence.{Client, Context}
  alias Parcelio.DeliveryIntelligence.Settings, as: IntelligenceSettings
  alias Parcelio.Tracking.Time, as: ParcelTime
  alias Parcelio.Tracking.Schedule
  alias ParcelioWeb.DeliveryCredentialController

  embed_templates "settings/*"

  @intelligence_pages [:intelligence, :advanced, :connection, :usage, :privacy]
  @administrator_pages [:tracking, :connection, :usage, :push_setup, :maintenance]
  @editor_pages [:tracking, :notifications, :intelligence, :advanced]
  @schedule_fields ~w(morning_enabled morning_time evening_enabled evening_time)
  @advanced_fields ~w(timezone manual_enabled model effort daily_limit monthly_limit max_input_bytes max_output_tokens)
  @pricing_fields ~w(input_price cached_price output_price)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: DeliveryIntelligence.subscribe(socket.assigns.current_scope)

    {:ok,
     assign(socket,
       drafts: %{},
       dirty_pages: MapSet.new(),
       intelligence: nil,
       legacy_path?: false,
       current_device_id: nil
     )}
  end

  @impl true
  def handle_params(_params, uri, socket) do
    action = socket.assigns.live_action
    scope = socket.assigns.current_scope

    administrator? = Accounts.administrator?(scope)

    if action in @administrator_pages and not administrator? do
      {:noreply, redirect(socket, to: ~p"/settings")}
    else
      {:noreply,
       socket
       |> assign(
         administrator?: administrator?,
         page_title: settings_page(action).title,
         legacy_path?: URI.parse(uri).path == "/users/settings"
       )
       |> load_page(action, scope)
       |> load_editor()}
    end
  end

  defp load_page(socket, :overview, scope) do
    maintenance = if socket.assigns.administrator?, do: Maintenance.status()

    socket
    |> refresh_intelligence()
    |> assign(
      device_count: length(Notifications.list_devices(scope)),
      maintenance_warning: maintenance && maintenance.warning,
      preference_count:
        Enum.count(Notifications.kinds(), fn {_, key} ->
          scope.user.notification_preferences[key] == true
        end)
    )
  end

  defp load_page(socket, :tracking, _scope) do
    assign(socket, fixed_interval: interval_label(Schedule.fixed_seconds()))
  end

  defp load_page(socket, :maintenance, _scope) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Parcelio.PubSub, "maintenance")
    load_maintenance(socket)
  end

  defp load_page(socket, :devices, _scope) do
    socket
    |> assign(push_key: Notifications.public_key(), device_form: to_form(%{}, as: :device))
    |> load_devices()
  end

  defp load_page(socket, :connection, _scope) do
    socket
    |> refresh_intelligence()
    |> load_connection_form()
    |> assign(
      credential_public_key: DeliveryCredentialController.form_public_key(),
      credential_form: to_form(%{}, as: :credential)
    )
  end

  defp load_page(socket, :password, _scope),
    do: assign(socket, password_form: to_form(%{}, as: :user))

  defp load_page(socket, :account, scope) do
    assign(socket,
      oidc_provider: OIDC.enabled_settings(),
      oidc_identity: OIDC.identity(scope),
      oidc_link_form: to_form(%{}, as: :identity)
    )
  end

  defp load_page(socket, :privacy, _scope) do
    socket
    |> refresh_intelligence()
    |> assign(metadata_example: Jason.encode!(Context.example_payload(), pretty: true))
  end

  defp load_page(socket, action, _scope) when action in @intelligence_pages,
    do: refresh_intelligence(socket)

  defp load_page(socket, _action, _scope), do: socket

  @impl true
  def handle_event(
        "save-backup-settings",
        %{"backup" => attrs},
        %{assigns: %{live_action: :maintenance}} = socket
      ) do
    case Maintenance.update_preferences(socket.assigns.current_scope, attrs) do
      {:ok, _} ->
        {:noreply, socket |> load_maintenance() |> put_flash(:info, "Backup settings saved.")}

      {:error, %Changeset{} = changeset} ->
        {:noreply, assign(socket, :maintenance_form, to_form(changeset, as: :backup))}

      {:error, _} ->
        {:noreply, push_navigate(socket, to: ~p"/settings")}
    end
  end

  def handle_event("backup-now", _, %{assigns: %{live_action: :maintenance}} = socket),
    do: request_maintenance(socket, "backup", [])

  def handle_event(
        "verify-backup",
        %{"id" => id},
        %{assigns: %{live_action: :maintenance}} = socket
      ) do
    if Snapshot.id?(id), do: request_maintenance(socket, "verify", [id]), else: {:noreply, socket}
  end

  def handle_event("edit-settings", params, %{assigns: %{live_action: action}} = socket)
      when action in @editor_pages do
    previous = socket.assigns.drafts[action] || %{}
    fields = Map.merge(previous, Map.get(params, form_name(action), %{}))
    {:noreply, socket |> assign_draft(fields) |> load_editor()}
  end

  def handle_event("discard-settings", _params, socket) do
    {:noreply, socket |> clear_draft() |> load_editor()}
  end

  def handle_event("reset-advanced", _params, %{assigns: %{live_action: :advanced}} = socket) do
    config = socket.assigns.intelligence.config

    model =
      if config.provider == :compatible,
        do: config.model,
        else: IntelligenceSettings.default_model(config.provider)

    defaults = %IntelligenceSettings{model: model}

    fields =
      Map.new(
        if(socket.assigns.administrator?,
          do: @advanced_fields,
          else: ~w(timezone manual_enabled)
        ),
        fn name ->
          {name, Map.fetch!(Map.from_struct(defaults), String.to_existing_atom(name))}
        end
      )

    {:noreply, socket |> assign_draft(fields) |> load_editor()}
  end

  def handle_event(
        "save-accent",
        %{"color" => color},
        %{assigns: %{live_action: :appearance}} = socket
      )
      when is_binary(color) do
    case Accounts.save_accent(socket.assigns.current_scope, color) do
      {:ok, _} -> {:reply, %{saved: true}, socket}
      _ -> {:reply, %{saved: false}, socket}
    end
  end

  def handle_event(
        "disable-intelligence-provider",
        _,
        %{assigns: %{live_action: :connection}} = socket
      ) do
    case DeliveryIntelligence.disable_provider(socket.assigns.current_scope) do
      {:ok, _} ->
        {:noreply,
         socket
         |> refresh_intelligence()
         |> load_connection_form()
         |> put_flash(:info, "External assessments paused for the household.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, DeliveryIntelligence.message(reason))}
    end
  end

  def handle_event("save-preferences", %{"preferences" => values}, socket) do
    case Notifications.save_preferences(socket.assigns.current_scope, values) do
      {:ok, user} ->
        {:noreply, saved_user(socket, user, "Notification preferences saved.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not save notification preferences.")}
    end
  end

  def handle_event("save-polling", %{"polling" => %{"mode" => mode}}, socket) do
    case Tracking.set_polling_mode(socket.assigns.current_scope, mode) do
      {:ok, user} ->
        {:noreply, saved_user(socket, user, "Tracking settings saved.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not save tracking settings.")}
    end
  end

  def handle_event(
        "save-intelligence",
        %{"intelligence" => params},
        %{assigns: %{live_action: action}} = socket
      )
      when action in [:intelligence, :advanced] do
    attrs = intelligence_attrs(action, params, socket.assigns.intelligence.config.provider)

    attrs =
      if action == :advanced and not Accounts.administrator?(socket.assigns.current_scope),
        do: Map.take(attrs, ~w(timezone manual_enabled)),
        else: attrs

    case DeliveryIntelligence.save_settings(socket.assigns.current_scope, attrs) do
      {:ok, _config} ->
        {:noreply,
         socket
         |> clear_draft()
         |> refresh_intelligence()
         |> load_editor()
         |> put_flash(:info, "Delivery Intelligence settings saved.")}

      {:error, %Changeset{} = changeset} ->
        {:noreply,
         socket
         |> assign_draft(Map.merge(socket.assigns.drafts[action] || %{}, params))
         |> assign_editor(intelligence_form(changeset, :validate), true)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not save Delivery Intelligence settings.")}
    end
  end

  def handle_event("move-legacy-openai-key", _, %{assigns: %{live_action: :connection}} = socket) do
    case DeliveryIntelligence.move_legacy_openai_key(socket.assigns.current_scope) do
      {:ok, _} ->
        {:noreply,
         socket
         |> refresh_intelligence()
         |> load_connection_form()
         |> put_flash(:info, "OpenAI is available to household members who opt in.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, DeliveryIntelligence.message(reason))}
    end
  end

  def handle_event("withdraw-consent", params, %{assigns: %{live_action: :privacy}} = socket) do
    socket = refresh_intelligence(socket)
    config = socket.assigns.intelligence.config
    attrs = if config.mode == :ai, do: %{"mode" => "local"}, else: %{}
    field = Atom.to_string(IntelligenceSettings.consent_field(config.provider))

    case DeliveryIntelligence.save_settings(
           socket.assigns.current_scope,
           Map.merge(attrs, %{field => false, "consent_target" => params["target"]})
         ) do
      {:ok, _config} ->
        {:noreply,
         socket
         |> update(:drafts, &Map.delete(&1, :intelligence))
         |> update(:dirty_pages, &MapSet.delete(&1, :intelligence))
         |> refresh_intelligence()
         |> put_flash(:info, "Consent withdrawn.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not withdraw consent. Try again.")}
    end
  end

  def handle_event(
        "select-assessment-provider",
        %{"connection" => attrs},
        %{assigns: %{live_action: :connection}} = socket
      ) do
    attrs =
      if attrs["provider"] == "compatible" and
           socket.assigns.intelligence.config.provider != :compatible,
         do: Map.put_new(attrs, "model", ""),
         else: attrs

    {:noreply, load_connection_form(socket, attrs)}
  end

  def handle_event(
        "save-assessment-provider",
        %{"connection" => attrs},
        %{assigns: %{live_action: :connection}} = socket
      ) do
    case DeliveryIntelligence.save_connection(socket.assigns.current_scope, attrs) do
      {:ok, _} ->
        {:noreply,
         socket
         |> reset_provider_drafts()
         |> refresh_intelligence()
         |> load_connection_form()
         |> put_flash(:info, "Assessment provider saved.")}

      {:error, %Changeset{} = changeset} ->
        {:noreply, assign_connection_form(socket, changeset, :validate)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not save the assessment provider.")}
    end
  end

  def handle_event("test-intelligence", _params, %{assigns: %{live_action: :connection}} = socket) do
    case DeliveryIntelligence.test_connection(socket.assigns.current_scope) do
      :ok ->
        {:noreply, refresh_intelligence(socket)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, DeliveryIntelligence.message(reason))}
    end
  end

  def handle_event("identify-device", %{"endpoint" => endpoint}, socket) do
    devices = Notifications.list_devices(socket.assigns.current_scope)
    local = Enum.find(devices, &(&1.endpoint == endpoint))
    current_id = local && local.id

    socket =
      if current_id == socket.assigns.current_device_id do
        socket
      else
        socket |> assign(:current_device_id, current_id) |> stream_devices(devices)
      end

    {:reply, %{registered: local != nil}, socket}
  end

  def handle_event("register-device", payload, socket) do
    if Notifications.enabled?() do
      case Notifications.register_device(socket.assigns.current_scope, payload) do
        {:ok, device} ->
          {:reply, %{registered: true},
           socket
           |> assign(:current_device_id, device.id)
           |> load_devices()
           |> put_flash(:info, "This device is ready for notifications.")}

        {:error, :already_registered} ->
          {:reply, %{registered: false},
           put_flash(socket, :error, "This browser is already registered to another account.")}

        {:error, _} ->
          {:reply, %{registered: false},
           put_flash(socket, :error, "This browser’s push subscription could not be registered.")}
      end
    else
      {:reply, %{registered: false},
       put_flash(socket, :error, "Push notifications are not configured on this server.")}
    end
  end

  def handle_event("remove-device", %{"id" => id}, socket) do
    case Notifications.remove_device(socket.assigns.current_scope, id) do
      {:ok, device} ->
        socket =
          if device.id == socket.assigns.current_device_id do
            socket
            |> assign(:current_device_id, nil)
            |> push_event("device-removed", %{})
          else
            socket
          end

        {:noreply, socket |> load_devices() |> put_flash(:info, "Device removed.")}

      {:error, :not_found} ->
        {:noreply, load_devices(socket)}
    end
  end

  @impl true
  def handle_info({:maintenance, result}, socket) do
    if socket.assigns.live_action == :maintenance do
      cond do
        not Accounts.administrator?(socket.assigns.current_scope) ->
          {:noreply, push_navigate(socket, to: ~p"/settings")}

        result == :started ->
          {:noreply, assign(socket, :maintenance_busy?, true)}

        true ->
          {:noreply, load_maintenance(socket)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_info(:delivery_intelligence_changed, socket) do
    action = socket.assigns.live_action

    if action in [:overview | @intelligence_pages] do
      previous = connection_identity(socket.assigns.intelligence.config)
      socket = refresh_intelligence(socket)

      if previous == connection_identity(socket.assigns.intelligence.config) do
        {:noreply, socket}
      else
        socket = socket |> reset_provider_drafts() |> load_editor()
        {:noreply, if(action == :connection, do: load_connection_form(socket), else: socket)}
      end
    else
      {:noreply, socket}
    end
  end

  defp refresh_intelligence(socket) do
    scope = socket.assigns.current_scope
    assign(socket, :intelligence, DeliveryIntelligence.settings(scope))
  end

  defp load_connection_form(socket, attrs \\ %{}) do
    config = socket.assigns.intelligence.config
    attrs = if attrs == %{} and not config.provider_selected, do: %{"provider" => ""}, else: attrs
    assign_connection_form(socket, IntelligenceSettings.connection_changeset(config, attrs))
  end

  defp assign_connection_form(socket, changeset, action \\ nil) do
    config = socket.assigns.intelligence.config
    selected = Changeset.apply_changes(changeset)
    provider = if changeset.params["provider"] == "", do: nil, else: selected.provider
    origin = IntelligenceSettings.target(config)

    active? =
      config.provider_selected and provider == config.provider and
        changeset.valid? and changeset.changes == %{}

    credential =
      if provider in [:openai, :claude, :compatible] do
        target = IntelligenceSettings.target(selected)

        %{
          active?: active?,
          ready?: changeset.valid?,
          target: target,
          origin: origin,
          compatible_url: changeset.params["compatible_url"] || selected.compatible_url || "",
          model: changeset.params["model"] || selected.model || "",
          label: DeliveryCredentialController.form_label(socket.assigns.current_scope, target)
        }
      end

    assign(socket,
      provider_form: to_form(changeset, as: :connection, action: action),
      selected_provider: provider,
      credential_connection: credential
    )
  end

  defp connection_identity(config),
    do: {IntelligenceSettings.target(config), config.provider_selected, config.model}

  defp reset_provider_drafts(socket) do
    socket
    |> update(:drafts, &Map.drop(&1, [:intelligence, :advanced]))
    |> update(:dirty_pages, &MapSet.difference(&1, MapSet.new([:intelligence, :advanced])))
  end

  defp saved_user(socket, user, message) do
    socket
    |> update(:current_scope, &%{&1 | user: user})
    |> clear_draft()
    |> load_editor()
    |> put_flash(:info, message)
  end

  defp assign_draft(socket, fields) do
    update(socket, :drafts, &Map.put(&1, socket.assigns.live_action, fields))
  end

  defp clear_draft(socket) do
    update(socket, :drafts, &Map.delete(&1, socket.assigns.live_action))
  end

  defp form_name(:tracking), do: "polling"
  defp form_name(:notifications), do: "preferences"
  defp form_name(_action), do: "intelligence"

  defp load_editor(%{assigns: %{live_action: action}} = socket) when action in @editor_pages do
    {form, dirty?} = editor(action, socket.assigns, socket.assigns.drafts[action] || %{})
    assign_editor(socket, form, dirty?)
  end

  defp load_editor(socket), do: socket

  defp assign_editor(socket, form, dirty?) do
    action = socket.assigns.live_action
    pages = socket.assigns.dirty_pages
    pages = if dirty?, do: MapSet.put(pages, action), else: MapSet.delete(pages, action)
    assign(socket, edit_form: form, dirty?: dirty?, dirty_pages: pages)
  end

  defp editor(:tracking, %{current_scope: %{user: user}}, fields) do
    saved = Atom.to_string(Schedule.mode(user))
    mode = Map.get(fields, "mode", saved)
    {to_form(%{"mode" => mode}, as: :polling), mode != saved}
  end

  defp editor(:notifications, %{current_scope: %{user: user}}, fields) do
    saved =
      Map.new(Notifications.kinds(), fn {_, key} ->
        {key, user.notification_preferences[key] == true}
      end)

    values = Map.merge(saved, Map.new(fields, fn {key, value} -> {key, value == "true"} end))
    {to_form(values, as: :preferences), values != saved}
  end

  defp editor(action, %{intelligence: %{config: config}}, fields) do
    changeset =
      IntelligenceSettings.changeset(config, intelligence_attrs(action, fields, config.provider))

    form = IntelligenceSettings.changeset(config, fields) |> intelligence_form()
    {form, changeset.changes != %{} or (fields != %{} and not changeset.valid?)}
  end

  defp intelligence_form(changeset, action \\ nil),
    do: to_form(changeset, action: action, as: :intelligence)

  defp intelligence_attrs(:intelligence, fields, provider) do
    consent = Atom.to_string(IntelligenceSettings.consent_field(provider))

    case fields["mode"] do
      "ai" -> Map.take(fields, ["mode", consent, "consent_target" | @schedule_fields])
      "local" -> Map.take(fields, ["mode" | @schedule_fields])
      _ -> Map.take(fields, ["mode"])
    end
  end

  defp intelligence_attrs(:advanced, fields, _provider),
    do: Map.take(fields, @advanced_fields ++ @pricing_fields)

  defp known_model?(model, provider), do: model in IntelligenceSettings.models(provider)

  defp selected_mode(form), do: to_string(form[:mode].value)

  defp load_devices(socket) do
    stream_devices(socket, Notifications.list_devices(socket.assigns.current_scope))
  end

  defp stream_devices(socket, devices) do
    current_id = socket.assigns.current_device_id

    devices =
      Enum.map(devices, fn device ->
        %{
          id: device.id,
          label: device.label,
          registered_on: DateTime.to_date(device.inserted_at),
          current?: device.id == current_id
        }
      end)

    socket |> assign(:device_count, length(devices)) |> stream(:devices, devices, reset: true)
  end

  defp notification_groups do
    labels = Map.new(Notifications.kinds(), fn {label, key} -> {key, label} end)

    Enum.map(
      [
        {"Delivery",
         [
           {"out_for_delivery", "A parcel is on its way to the delivery address."},
           {"delivered", "A carrier marks a parcel as delivered."}
         ]},
        {"Problems and changes",
         [
           {"exception", "A carrier reports a problem with a shipment."},
           {"recipient_action", "A shipment needs something from you."},
           {"estimate", "A carrier changes the expected delivery."},
           {"delivery_intelligence", "Parcelio flags a possible delay or a missed estimate."}
         ]},
        {"Tracking activity", [{"events", "A carrier posts a new tracking scan."}]}
      ],
      fn {group, items} ->
        {group, Enum.map(items, fn {key, detail} -> {key, Map.fetch!(labels, key), detail} end)}
      end
    )
  end

  defp connection_status(intelligence) do
    cond do
      not intelligence.config.provider_selected -> {"No provider selected", :neutral}
      intelligence.test_pending? -> {"Testing connection", :neutral}
      not connection_configured?(intelligence) -> {"Not connected", :neutral}
      intelligence.config.connection_error -> {"Connection needs attention", :warning}
      intelligence.tested? -> {"Connection verified", :success}
      true -> {"Verification required", :warning}
    end
  end

  defp connection_action(intelligence) do
    cond do
      intelligence.config.connection_error -> "Review connection"
      connection_configured?(intelligence) -> "Manage connection"
      true -> "Choose a provider or connect an API key"
    end
  end

  defp provider_description(%{config: %{provider_selected: false}}), do: "Choose an AI provider"

  defp provider_description(intelligence) do
    "#{IntelligenceSettings.provider_label(intelligence.config.provider)} · #{connection_action(intelligence)}"
  end

  defp connection_configured?(intelligence) do
    intelligence.config.provider_selected and
      match?({:ok, _}, Client.endpoint(intelligence.config)) and
      (intelligence.key_configured? or not IntelligenceSettings.key_required?(intelligence.config))
  end

  defp provider_options do
    Enum.map([:openai, :claude, :compatible], &{IntelligenceSettings.provider_label(&1), &1})
  end

  defp consent_label(:openai), do: "I allow OpenAI to process minimized shipment metadata"
  defp consent_label(:claude), do: "I allow Anthropic to process minimized shipment metadata"

  defp consent_label(:compatible),
    do: "I have reviewed this endpoint’s handling of shipment data and allow sharing"

  defp monthly_limit(intelligence),
    do: IntelligenceSettings.scaled(intelligence.config.monthly_limit, 1_000_000_000)

  defp dollars(nanos) do
    remainder = nanos |> rem(1_000_000_000) |> Integer.to_string() |> String.pad_leading(9, "0")
    decimals = remainder |> String.trim_trailing("0") |> String.pad_trailing(2, "0")
    "$#{div(nanos, 1_000_000_000)}.#{decimals}"
  end

  defp usage_limit(%{config: config, usage: usage} = intelligence) do
    cond do
      usage.daily >= config.daily_limit ->
        DeliveryIntelligence.message(:daily_limit)

      paid_provider?(config) and usage.monthly_nanos >= monthly_limit(intelligence) ->
        DeliveryIntelligence.message(:monthly_limit)

      config.retry_at && DateTime.after?(config.retry_at, Tracking.now()) ->
        DeliveryIntelligence.message(:api_wait)

      true ->
        nil
    end
  end

  defp paid_provider?(config) do
    pricing = IntelligenceSettings.pricing(config)
    is_map(pricing) and Enum.any?(pricing, fn {_, rate} -> rate > 0 end)
  end

  defp usage_metrics(intelligence) do
    usage = intelligence.usage

    [
      {"Requests today", "#{usage.daily} of #{intelligence.config.daily_limit}"},
      {"Requests this month", usage.monthly},
      {"Successful external assessments", usage.successes},
      {"Input tokens", usage.input_tokens},
      {"Cached input tokens", usage.cached_tokens},
      {"Output tokens", usage.output_tokens},
      {"Reasoning tokens included in output", usage.reasoning_tokens},
      {"Estimated expenditure", dollars(usage.estimated_nanos)},
      {"Budget reservations", dollars(usage.monthly_nanos - usage.estimated_nanos)},
      {"Budget used, including reservations",
       "#{dollars(usage.monthly_nanos)} of #{dollars(monthly_limit(intelligence))}"},
      {"Last successful API request", ParcelTime.display(usage.last_success) || "None yet"}
    ]
  end

  defp render_page(%{live_action: :overview} = assigns), do: overview(assigns)
  defp render_page(%{live_action: :appearance} = assigns), do: appearance(assigns)
  defp render_page(%{live_action: :tracking} = assigns), do: tracking(assigns)
  defp render_page(%{live_action: :maintenance} = assigns), do: maintenance(assigns)

  defp render_page(%{live_action: :intelligence} = assigns) do
    intelligence(assign(assigns, :selected_mode, selected_mode(assigns.edit_form)))
  end

  defp render_page(%{live_action: :advanced} = assigns), do: advanced(assigns)
  defp render_page(%{live_action: :connection} = assigns), do: connection(assigns)
  defp render_page(%{live_action: :usage} = assigns), do: usage(assigns)
  defp render_page(%{live_action: :privacy} = assigns), do: privacy(assigns)
  defp render_page(%{live_action: :notifications} = assigns), do: notifications(assigns)
  defp render_page(%{live_action: :devices} = assigns), do: devices(assigns)
  defp render_page(%{live_action: :push_setup} = assigns), do: push_setup(assigns)
  defp render_page(%{live_action: :account} = assigns), do: account(assigns)
  defp render_page(%{live_action: :password} = assigns), do: password(assigns)

  defp load_maintenance(socket) do
    maintenance = Maintenance.status()
    prefs = if maintenance, do: maintenance.preferences, else: %Preferences{}
    entries = if maintenance, do: maintenance.entries, else: []

    socket
    |> assign(maintenance: maintenance, maintenance_busy?: false)
    |> assign(maintenance_form: to_form(Preferences.changeset(prefs, %{}), as: :backup))
    |> stream(:recovery_points, Enum.map(entries, &%{id: &1["id"], manifest: &1}), reset: true)
  end

  defp request_maintenance(socket, operation, args) do
    case Maintenance.request(socket.assigns.current_scope, operation, args) do
      :ok ->
        {:noreply, assign(socket, :maintenance_busy?, true)}

      {:error, :forbidden} ->
        {:noreply, push_navigate(socket, to: ~p"/settings")}

      {:error, :operation_in_progress} ->
        {:noreply, put_flash(socket, :error, "Another maintenance operation is running.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Maintenance is unavailable.")}
    end
  end

  defp backup_date(%DateTime{} = value), do: Calendar.strftime(value, "%d %b %Y, %H:%M %Z")

  defp backup_date(value) when is_binary(value) do
    {:ok, time, _} = DateTime.from_iso8601(value)
    backup_date(time)
  end

  defp backup_reason("pre-upgrade"), do: "Protected before upgrade"
  defp backup_reason("automatic"), do: "Automatic backup"
  defp backup_reason("manual"), do: "Manual backup"
end
