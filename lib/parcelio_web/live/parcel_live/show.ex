defmodule ParcelioWeb.ParcelLive.Show do
  use ParcelioWeb, :live_view

  import ParcelioWeb.ParcelComponents
  alias Parcelio.{DeliveryIntelligence, Notifications, Tracking}
  alias Parcelio.DeliveryIntelligence.Assessment
  alias Parcelio.Tracking.{Engine, FollowUps, PollingPolicy, Schedule, Time}

  @recent_scan_limit 10
  @history_disclosure_threshold 14

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Tracking.subscribe(socket.assigns.current_scope)
      DeliveryIntelligence.subscribe(socket.assigns.current_scope)
    end

    {:ok,
     socket
     |> stream_configure(:events, dom_id: & &1.dom_id)
     |> stream_configure(:earlier_events, dom_id: & &1.dom_id)}
  end

  @impl true
  def handle_params(%{"id" => id} = params, _uri, socket) do
    scope = socket.assigns.current_scope
    parcel = Tracking.get(scope, id)

    case parcel do
      nil ->
        {:noreply, missing(socket)}

      %{user_id: owner} when socket.assigns.live_action == :edit and scope.user.id != owner ->
        {:noreply, missing(socket)}

      parcel ->
        {:noreply,
         socket
         |> assign(
           id: parcel.id,
           origin: origin(params["from"]),
           page_title: title(parcel),
           form: to_form(Tracking.change_parcel(parcel)),
           carrier_options:
             if(socket.assigns.live_action == :edit, do: Engine.carrier_options(), else: []),
           preference_form: nil
         )
         |> load_parcel(parcel)}
    end
  end

  @impl true
  def handle_event("reassess", _params, socket) do
    case DeliveryIntelligence.request(socket.assigns.current_scope, socket.assigns.id) do
      :ok ->
        {:noreply, load_parcel(socket, socket.assigns.parcel)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, DeliveryIntelligence.message(reason))}
    end
  end

  def handle_event("refresh", _params, socket) do
    case Tracking.schedule_refresh(socket.assigns.current_scope, socket.assigns.id) do
      {:ok, parcel} ->
        {:noreply, load_parcel(socket, parcel)}

      {:error, :archived} ->
        {:noreply,
         put_flash(socket, :error, "Restore this parcel from the archive to refresh it.")}

      {:error, :not_found} ->
        {:noreply, missing(socket)}
    end
  end

  def handle_event(event, _params, socket) when event in ["claim-pickup", "release-pickup"] do
    scope = socket.assigns.current_scope
    id = socket.assigns.id

    case Tracking.set_pickup_claim(scope, id, event == "claim-pickup") do
      {:ok, parcel} ->
        {:noreply, load_parcel(socket, parcel)}

      {:error, :not_found} ->
        {:noreply, missing(socket)}

      {:error, reason} ->
        message =
          if reason == :pickup_taken,
            do: "Another household member is picking this up.",
            else: "This parcel is no longer available for shared pickup."

        {:noreply, socket |> put_flash(:info, message) |> reload()}
    end
  end

  def handle_event("workflow", %{"work" => %{"action" => action} = attrs}, socket) do
    case Parcelio.Tracking.FollowUps.perform(socket.assigns.current_scope, action, attrs) do
      {:ok, %Parcelio.Tracking.Parcel{} = p} when action == "return" ->
        {:noreply, push_navigate(socket, to: ~p"/parcels/#{p.id}")}

      {:ok, _} ->
        {:noreply, socket |> reload() |> put_flash(:info, "Saved.")}

      _ ->
        {:noreply, put_flash(socket, :error, "Check the details and try again.")}
    end
  end

  def handle_event("report-missing", %{"missing" => value}, socket)
      when value in ["true", "false"] do
    Tracking.report_missing(socket.assigns.current_scope, socket.assigns.id, value == "true")
    {:noreply, reload(socket)}
  end

  def handle_event("archive", _params, socket) do
    archive? = is_nil(socket.assigns.parcel.archived_at)

    case Tracking.archive(socket.assigns.current_scope, socket.assigns.id, archive?) do
      {:ok, parcel} ->
        message = if archive?, do: "Parcel archived.", else: "Parcel restored."
        {:noreply, socket |> put_flash(:info, message) |> load_parcel(parcel)}

      {:error, :not_found} ->
        {:noreply, missing(socket)}
    end
  end

  def handle_event("delete", _params, socket) do
    case Tracking.delete(socket.assigns.current_scope, socket.assigns.id) do
      {:ok, parcel} ->
        {:noreply,
         socket
         |> put_flash(:info, "Parcel deleted.")
         |> push_navigate(to: section_path(socket.assigns.origin || section(parcel)))}

      {:error, :not_found} ->
        {:noreply, missing(socket)}
    end
  end

  def handle_event("validate", %{"parcel" => attrs}, %{assigns: %{live_action: :edit}} = socket) do
    form = socket.assigns.parcel |> Tracking.change_parcel(attrs) |> to_form(action: :validate)
    {:noreply, assign(socket, :form, form)}
  end

  def handle_event("pick-carrier", %{"id" => id}, %{assigns: %{live_action: :edit}} = socket) do
    params = Map.put(socket.assigns.form.params || %{}, "carrier_override", id)
    handle_event("validate", %{"parcel" => params}, socket)
  end

  def handle_event("save", %{"parcel" => attrs}, %{assigns: %{live_action: :edit}} = socket) do
    case Tracking.update(socket.assigns.current_scope, socket.assigns.id, attrs) do
      {:ok, parcel} ->
        {:noreply,
         socket
         |> put_flash(:info, "Parcel updated.")
         |> push_patch(to: parcel_path(parcel, socket.assigns.origin))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset, action: :validate))}

      {:error, :not_found} ->
        {:noreply, missing(socket)}
    end
  end

  def handle_event("follow", _, socket) do
    change_follow(socket, true)
  end

  def handle_event("unfollow", _, socket) do
    change_follow(socket, false)
  end

  def handle_event("save-preferences", %{"preferences" => values}, socket) do
    %{current_scope: scope, id: id, owner?: owner?} = socket.assigns
    preferences = Notifications.parcel_preferences(values)

    result =
      if owner?,
        do: Tracking.update_notification_preferences(scope, id, preferences),
        else: Tracking.save_follow_preferences(scope, id, preferences)

    case result do
      {:ok, _} ->
        {:noreply,
         socket |> put_flash(:info, "Parcel notification preferences saved.") |> reload()}

      {:error, _} ->
        {:noreply, reload(socket)}
    end
  end

  defp change_follow(socket, following?) do
    case Tracking.follow(socket.assigns.current_scope, socket.assigns.id, following?) do
      {:ok, _} -> {:noreply, reload(socket)}
      {:error, _} -> {:noreply, reload(socket)}
    end
  end

  @impl true
  def handle_info({:parcel_changed, id}, %{assigns: %{id: id}} = socket),
    do: {:noreply, reload(socket)}

  def handle_info({:parcel_changed, _id}, socket), do: {:noreply, socket}
  def handle_info(:household_parcels_changed, socket), do: {:noreply, reload(socket)}
  def handle_info(:delivery_intelligence_changed, socket), do: {:noreply, reload(socket)}

  def handle_info({:update_delivery_display, id}, %{assigns: %{id: id}} = socket),
    do: {:noreply, reload(socket)}

  def handle_info({:update_delivery_display, _}, socket), do: {:noreply, socket}

  defp reload(socket) do
    %{current_scope: scope, id: id, live_action: action} = socket.assigns

    case Tracking.get(scope, id) do
      nil -> missing(socket)
      %{user_id: owner} when action == :edit and scope.user.id != owner -> missing(socket)
      parcel -> load_parcel(socket, parcel)
    end
  end

  defp load_parcel(socket, parcel) do
    scope = socket.assigns.current_scope
    owner? = scope.user.id == parcel.user_id
    follow = Tracking.following(scope, parcel)

    preferences =
      if owner?, do: parcel.notification_preferences, else: (follow && follow.preferences) || %{}

    now = Tracking.now()
    today = now |> Time.localize() |> DateTime.to_date()
    events = Tracking.events(scope, parcel.id)
    estimates = Tracking.estimates(scope, parcel.id)
    intelligence = DeliveryIntelligence.presentation(scope, parcel, now)
    section = section(parcel)
    recorded_delivery = Enum.find(events, &(&1.stage == "delivered"))

    delivery_time =
      if recorded_delivery, do: recorded_delivery.occurred_at || recorded_delivery.carrier_time

    delivery = delivery(parcel, now, delivery_time)

    {recent, earlier} =
      if length(events) > @history_disclosure_threshold,
        do: Enum.split(events, @recent_scan_limit),
        else: {events, []}

    legs = Tracking.legs(scope, parcel.id)
    returns = FollowUps.returns(scope, parcel.id)

    follow_ups =
      if owner? do
        scope
        |> FollowUps.entries_for(parcel.id)
        |> Enum.reject(&(&1.kind == "pickup"))
        |> Enum.map(&FollowUps.present(&1, scope))
      else
        []
      end

    socket =
      socket
      |> assign(
        parcel: parcel,
        has_carrier_legs?: legs != [],
        has_returns?: returns != [],
        has_follow_ups?: follow_ups != [],
        household_choices:
          if(owner? && parcel.visibility == :private,
            do: Enum.map(FollowUps.members(scope), &{&1.name, &1.id}),
            else: []
          ),
        pickup: Tracking.pickup_details(scope, parcel),
        owner?: owner?,
        has_receipt?: Parcelio.Tracking.ReturnReceipts.stored?(scope, parcel),
        following?: !!follow,
        offer_alerts?: (owner? or !!follow) and scope.user.notification_preferences == %{},
        preference_form: to_form(preferences, as: :preferences),
        page_title: title(parcel),
        delivery: delivery,
        delivery_notice: delivery_notice(parcel, delivery, intelligence.alert),
        latest_scan: List.first(events),
        now: now,
        intelligence: intelligence,
        display_timer: display_timer(socket, parcel, intelligence, now),
        section: section,
        return_section: socket.assigns.origin || section,
        next_refresh_at: Schedule.scheduled_at(parcel),
        planned_events: planned_events(parcel.metadata["planned_events"]),
        event_count: length(events),
        earlier_count: length(earlier),
        has_estimates?: estimates != [],
        carrier_link:
          parcel.carrier_url ||
            Engine.carrier_url(parcel.carrier_override || parcel.carrier, parcel.tracking_number)
      )

    socket
    |> update_timeline(
      timeline_entries(recent, today, false),
      timeline_entries(earlier, today, true)
    )
    |> stream(:carrier_legs, legs, reset: true)
    |> stream(:parcel_returns, returns, reset: true)
    |> stream(:follow_ups, follow_ups, reset: true)
    |> stream(:estimates, estimates, reset: true)
    |> stream(:assessments, intelligence.history, reset: true)
  end

  defp support_details(parcel, scan) do
    [
      carrier(parcel),
      parcel.tracking_number,
      scan && event_description(scan),
      scan && Time.display(scan.occurred_at || scan.carrier_time)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n")
  end

  def share_snapshot(parcel, delivery, scan, today) do
    status =
      case parcel.stage || parcel.status do
        "ready_for_pickup" -> "Ready for pickup"
        "out_for_delivery" -> "Out for delivery"
        "delivered" -> "Delivered"
        "failed_attempt" -> "Delivery attempted"
        "returned" -> "Returned"
        "in_transit" -> "In transit"
        _ -> "Tracking update"
      end

    [
      status,
      delivery.date &&
        if(parcel.status == "delivered",
          do: "Delivered #{delivery.date}",
          else: "Expected #{delivery.date}"
        ),
      shared_scan_time(scan, parcel),
      "Shared #{today}"
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n")
  end

  defp shared_scan_time(scan, parcel) do
    time =
      cond do
        scan && scan.occurred_at ->
          Time.display(scan.occurred_at)

        scan && is_binary(scan.carrier_time) &&
            match?({:ok, _}, NaiveDateTime.from_iso8601(scan.carrier_time)) ->
          Time.display(scan.carrier_time)

        true ->
          nil
      end

    cond do
      time -> "Last carrier scan #{time}"
      parcel.last_synced_at -> "Tracking last checked #{Time.display(parcel.last_synced_at)}"
      true -> nil
    end
  end

  defp update_timeline(socket, recent, earlier) do
    signature = :erlang.phash2({recent, earlier})

    if socket.assigns[:timeline_signature] == signature do
      socket
    else
      socket
      |> assign(:timeline_signature, signature)
      |> stream(:earlier_events, earlier, reset: true)
      |> stream(:events, recent, reset: true)
    end
  end

  defp display_timer(socket, parcel, intelligence, now) do
    if timer = socket.assigns[:display_timer], do: Process.cancel_timer(timer)

    if connected?(socket) do
      delay =
        case intelligence.assessment do
          %{fresh?: true, record: %{fresh_until: %DateTime{} = expiry}} ->
            min(DateTime.diff(expiry, now, :millisecond), 60_000)

          _ ->
            60_000
        end

      Process.send_after(self(), {:update_delivery_display, parcel.id}, max(1, delay))
    end
  end

  defp timeline_entries(events, today, earlier?) do
    date_prefix = if earlier?, do: "earlier-tracking-date", else: "tracking-date"

    events
    |> Enum.with_index()
    |> Enum.group_by(fn {event, _} -> elem(event_clock(event), 0) end)
    |> Enum.sort_by(fn {date, _} -> date || ~D[0000-01-01] end, {:desc, Date})
    |> Enum.flat_map(fn {date, scans} ->
      label = if date, do: date_heading(date, today), else: "Date unavailable"

      [
        %{dom_id: "#{date_prefix}-#{date || "unknown"}", group_label: label}
        | Enum.map(scans, fn {event, index} ->
            {_, clock, exact, local?} = event_clock(event)

            %{
              dom_id: "events-#{event.id}",
              event: event,
              latest?: index == 0 and !earlier?,
              clock: clock,
              exact: exact,
              local?: local?
            }
          end)
      ]
    end)
  end

  defp event_clock(%{occurred_at: %DateTime{} = instant}) do
    local = Time.localize(instant)

    {DateTime.to_date(local), Calendar.strftime(local, "%H:%M"),
     Calendar.strftime(local, "%-d %B %Y, %H:%M:%S %Z (%z)"), false}
  end

  defp event_clock(%{carrier_time: value}) when is_binary(value) do
    case NaiveDateTime.from_iso8601(value) do
      {:ok, local} ->
        {NaiveDateTime.to_date(local), Calendar.strftime(local, "%H:%M"),
         Time.display_wall_clock(value), true}

      _ ->
        case Date.from_iso8601(value) do
          {:ok, date} -> {date, nil, Time.display_wall_clock(value), false}
          _ -> {nil, nil, value, true}
        end
    end
  end

  defp event_clock(_), do: {nil, nil, nil, false}

  def scan_byline(event) do
    [event.location, Time.display(event.occurred_at || event.carrier_time)]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" · ")
  end

  defp planned_events(events) when is_list(events) do
    for %{"description" => description} = event <- events,
        is_binary(description) and description != "",
        do: event
  end

  defp planned_events(_), do: []

  def delivery_warning?(parcel, notice) do
    if is_nil(parcel.archived_at) && parcel.status != "delivered" do
      notice || exception?(stage(parcel)) || action_label(parcel.metadata["recipient_action"])
    end
  end

  def assessment_copy(record) do
    warning? = Assessment.warning?(record) && record.explanation not in [nil, ""]

    if warning?,
      do: {record.explanation, record.summary},
      else: {record.summary, record.explanation}
  end

  attr :id, :string, required: true
  attr :entry, :map, required: true

  defp timeline_entry(%{entry: %{group_label: _}} = assigns) do
    ~H"""
    <li id={@id} class="timeline-date">
      <h3>{@entry.group_label}</h3>
    </li>
    """
  end

  defp timeline_entry(assigns) do
    stage = assigns.entry.event.stage
    exception? = exception?(stage)

    marked? =
      assigns.entry.latest? || exception? || stage in ["customs", "delivered", "out_for_delivery"]

    assigns =
      assign(assigns,
        warning?: exception? || stage == "customs",
        exception?: exception?,
        icon: if(marked?, do: tracking_icon(stage))
      )

    ~H"""
    <li
      id={@id}
      class={[
        "timeline-event",
        @entry.latest? && "latest-scan",
        @icon && "has-scan-icon",
        @warning? && "scan-warning"
      ]}
    >
      <div class="timeline-clock" title={@entry.exact}>
        <span :if={@entry.clock} aria-hidden="true">{@entry.clock}</span>
        <span :if={@entry.local?} class="carrier-clock" aria-hidden="true">Carrier time</span>
        <span :if={@entry.exact} class="sr-only">{@entry.exact}</span>
      </div>
      <span class="scan-marker" aria-hidden="true">
        <.icon :if={@icon} name={@icon} class="size-4" />
      </span>
      <div class="scan-copy">
        <p class="scan-title">{event_description(@entry.event)}</p>
        <p :if={@entry.event.source_carrier} class="record-meta">{@entry.event.source_carrier}</p>
        <p :if={@entry.event.location not in [nil, ""]} class="record-meta scan-location">
          {@entry.event.location}
        </p>
        <p :if={@exception?} class="tone-warning record-meta">
          {stage_label(@entry.event.stage)}
        </p>
        <p :if={action_label(@entry.event.recipient_action)} class="tone-warning record-meta">
          {action_label(@entry.event.recipient_action)}
        </p>
      </div>
    </li>
    """
  end

  def assessment_source(%{source: "openai"}), do: "AI-assisted"
  def assessment_source(%{source: "claude"}), do: "AI-assisted · Claude"
  def assessment_source(%{source: "compatible"}), do: "AI-assisted · Custom endpoint"
  def assessment_source(_), do: "Local"

  def assessment_time(assessment) do
    case DateTime.shift_zone(
           assessment.inserted_at,
           assessment.context["timezone"] || Time.display_zone()
         ) do
      {:ok, time} -> Calendar.strftime(time, "%d %b %Y, %H:%M %Z")
      _ -> Time.display(assessment.inserted_at)
    end
  end

  defp missing(socket),
    do: socket |> put_flash(:error, "Parcel not found.") |> push_navigate(to: ~p"/")

  def section(%{archived_at: archive}) when not is_nil(archive), do: :archived
  def section(%{missing_since: at}) when not is_nil(at), do: :active
  def section(%{status: "delivered"}), do: :delivered
  def section(_), do: :active

  defp origin("active"), do: :active
  defp origin("delivered"), do: :delivered
  defp origin("archived"), do: :archived
  defp origin(_), do: nil

  def parcel_path(parcel, nil), do: ~p"/parcels/#{parcel.id}"
  def parcel_path(parcel, origin), do: ~p"/parcels/#{parcel.id}?#{%{from: origin}}"

  def edit_path(parcel, nil), do: ~p"/parcels/#{parcel.id}/edit"
  def edit_path(parcel, origin), do: ~p"/parcels/#{parcel.id}/edit?#{%{from: origin}}"

  def section_path(:archived), do: ~p"/archived"
  def section_path(:delivered), do: ~p"/delivered"
  def section_path(:active), do: ~p"/"

  def section_label(:archived), do: "Archive"
  def section_label(:delivered), do: "Delivered"
  def section_label(:active), do: "Overview"

  def polling_interval(parcel) do
    cond do
      PollingPolicy.terminal?(parcel) ->
        "Stopped"

      parcel.polling_interval_seconds && parcel.last_error ->
        "Retry backoff · #{interval_label(parcel.polling_interval_seconds)}"

      parcel.polling_interval_seconds ->
        "Every #{interval_label(parcel.polling_interval_seconds)}"

      parcel.last_error && parcel.next_refresh_at ->
        "Retry scheduled"

      parcel.last_error ->
        "Paused"

      true ->
        "Awaiting sync"
    end
  end

  def refresh_status(parcel, scheduled_at, now) do
    cond do
      parcel.archived_at ->
        nil

      Tracking.refreshing?(parcel) ->
        "Checking with the carrier…"

      parcel.refresh_requested && scheduled_at && DateTime.after?(scheduled_at, now) ->
        "Refresh scheduled for #{Time.display(scheduled_at)}"

      parcel.refresh_requested ->
        "Refresh queued"

      is_nil(parcel.last_synced_at) && is_nil(parcel.last_error) && scheduled_at ->
        "Waiting for the first carrier update"

      true ->
        nil
    end
  end

  def update_label(nil, _), do: nil

  def update_label(time, now) do
    case DateTime.diff(now, time, :minute) do
      minutes when minutes < 1 ->
        "Updated just now"

      1 ->
        "Updated a minute ago"

      minutes when minutes < 60 ->
        "Updated #{minutes} minutes ago"

      _ ->
        local = Time.localize(time)
        today = now |> Time.localize() |> DateTime.to_date()

        day = DateTime.to_date(local)

        date =
          if Date.diff(day, today) in [-1, 0],
            do: String.downcase(relative_date(day, today)),
            else: exact_date(day, today)

        "Updated #{date} at #{Calendar.strftime(local, "%H:%M")}"
    end
  end

  def tracking_input_needed?(parcel) do
    is_nil(parcel.archived_at) && parcel.status != "delivered" &&
      is_nil(parcel.next_refresh_at) && is_binary(parcel.last_error)
  end

  def tracking_problem(parcel) do
    cond do
      parcel.carrier_candidates["choices"] not in [nil, []] ->
        "Choose the carrier for this tracking number to continue."

      tracking_input_needed?(parcel) && is_nil(parcel.carrier_override || parcel.carrier) ->
        "Parcelio couldn’t identify the carrier. Choose one to continue."

      tracking_input_needed?(parcel) ->
        "The carrier needs more information. Review your tracking details."

      parcel.last_synced_at ->
        "Couldn’t update tracking. The last carrier information is shown below."

      parcel.last_error == "The carrier returned no tracking status or scans." ->
        "The carrier didn’t provide tracking information for this parcel."

      true ->
        "Tracking is temporarily unavailable."
    end
  end

  def stale_tracking?(parcel, now) do
    if parcel.last_synced_at && parcel.polling_interval_seconds && is_nil(parcel.last_error) &&
         !PollingPolicy.terminal?(parcel) && !Tracking.refreshing?(parcel) do
      age = DateTime.diff(now, parcel.last_synced_at)
      age >= max(3600, 2 * parcel.polling_interval_seconds)
    else
      false
    end
  end

  def details(parcel) do
    data = parcel.metadata

    [
      {"Carrier", carrier(parcel)},
      {"Merchant", parcel.merchant},
      {"Last location", data["latest_location"]},
      {"Shipping service", data["service_name"]},
      {"Destination", data["destination_country_name"] || data["destination_country"]},
      {"Weight", if(is_number(data["weight_kg"]), do: "#{data["weight_kg"]} kg")},
      {"Dimensions", data["dimensions_text"]},
      {"Pickup point",
       if(!Parcelio.Tracking.Parcel.ready_for_pickup?(parcel), do: data["pickup_point"])}
    ]
    |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
  end

  def charges(%{"currency" => currency} = data) do
    [
      {"Duty and tax", amount(data["customs"], currency)},
      {"Carrier fee", amount(data["carrier_fee"], currency)},
      {"Online carrier fee", amount(data["carrier_fee_online"], currency)},
      {"Payment", if(is_boolean(data["paid"]), do: if(data["paid"], do: "Paid", else: "Unpaid"))},
      {"Carrier status code", data["status_code"]}
    ]
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
  end

  def charges(_), do: []

  defp amount(value, currency) when is_number(value), do: "#{value} #{currency}"
  defp amount(_, _), do: nil
end
