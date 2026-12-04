defmodule ParcelioWeb.ParcelLive.Index do
  use ParcelioWeb, :live_view

  import ParcelioWeb.ParcelComponents
  alias Parcelio.{DeliveryIntelligence, Tracking}
  alias Parcelio.Tracking.Engine

  @groups [
    {:pickup, "Ready for pickup"},
    {:action, "Action required"},
    {:attention, "Needs attention"},
    {:today, "Expected today"},
    {:upcoming, "Coming up"},
    {:waiting, "Awaiting delivery information"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Tracking.subscribe(socket.assigns.current_scope)
      DeliveryIntelligence.subscribe(socket.assigns.current_scope)
      schedule_display_update()
    end

    {:ok, socket |> stream_configure(:shipments, dom_id: & &1.dom_id) |> stream(:shipments, [])}
  end

  @impl true
  def handle_params(_params, _uri, socket) do
    section = if socket.assigns.live_action == :new, do: :active, else: socket.assigns.live_action
    filters = if socket.assigns[:section] == section, do: socket.assigns.filters, else: %{}

    {:noreply,
     socket
     |> assign(
       section: section,
       entry_mode: "tracking",
       waiting_form: to_form(%{}, as: :work, id: "waiting-order"),
       visibility_scope: socket.assigns[:visibility_scope] || "all",
       page_title:
         if(socket.assigns.live_action == :new, do: "Add parcel", else: heading(section)),
       carrier_options:
         if(socket.assigns.live_action == :new, do: Engine.carrier_options(), else: []),
       form: to_form(Tracking.change_parcel())
     )
     |> set_filters(filters)}
  end

  @impl true
  def handle_event("entry-mode", %{"mode" => mode}, %{assigns: %{live_action: :new}} = socket)
      when mode in ["tracking", "waiting"] do
    {:noreply, assign(socket, :entry_mode, mode)}
  end

  def handle_event("scope", %{"scope" => selection}, socket)
      when selection in ["all", "mine", "household"] do
    {:noreply, socket |> assign(visibility_scope: selection) |> set_filters(%{})}
  end

  def handle_event("workflow", %{"work" => %{"action" => action} = attrs}, socket) do
    case Parcelio.Tracking.FollowUps.perform(socket.assigns.current_scope, action, attrs) do
      {:ok, %Parcelio.Tracking.Parcel{} = p} ->
        {:noreply, push_navigate(socket, to: ~p"/parcels/#{p.id}")}

      {:ok, _} when action == "wait" ->
        {:noreply,
         socket
         |> put_flash(:info, "Order saved. Attach its number when it ships.")
         |> push_patch(to: ~p"/")}

      {:ok, _} ->
        {:noreply, socket |> load_shipments() |> put_flash(:info, "Saved.")}

      _ ->
        {:noreply, put_flash(socket, :error, "Check the details and try again.")}
    end
  end

  def handle_event("filter", %{"filter" => filters}, socket) do
    {:noreply, set_filters(socket, filters)}
  end

  def handle_event("clear-filters", _params, socket) do
    {:noreply, set_filters(socket, %{})}
  end

  def handle_event("validate", %{"parcel" => attrs}, %{assigns: %{live_action: :new}} = socket) do
    {:noreply,
     assign(
       socket,
       :form,
       to_form(Tracking.change_parcel(%Parcelio.Tracking.Parcel{}, attrs), action: :validate)
     )}
  end

  def handle_event("save", %{"parcel" => attrs}, %{assigns: %{live_action: :new}} = socket) do
    case Tracking.create(socket.assigns.current_scope, attrs) do
      {:ok, parcel} ->
        {:noreply,
         socket
         |> put_flash(:info, "Parcel added.")
         |> push_navigate(to: ~p"/parcels/#{parcel.id}?from=active")}

      {:error, %Ecto.Changeset{} = changeset} ->
        # A failed handoff or split order can return a changeset for another box.
        form = to_form(attrs, as: :parcel, errors: changeset.errors, action: :insert)
        {:noreply, assign(socket, :form, form)}

      {:error, :not_found} ->
        {:noreply, redirect(socket, to: ~p"/users/log-in")}
    end
  end

  @impl true
  def handle_info({:parcel_changed, _id}, socket), do: {:noreply, load_shipments(socket)}
  def handle_info(:household_parcels_changed, socket), do: {:noreply, load_shipments(socket)}
  def handle_info(:delivery_intelligence_changed, socket), do: {:noreply, load_shipments(socket)}

  def handle_info(:update_delivery_display, socket) do
    schedule_display_update()
    {:noreply, load_shipments(socket)}
  end

  defp schedule_display_update, do: Process.send_after(self(), :update_delivery_display, 60_000)

  defp set_filters(socket, filters) do
    filters = Map.take(filters, ~w(query stage carrier))

    socket
    |> assign(filters: filters, search_form: to_form(filters, as: :filter))
    |> load_shipments()
  end

  defp load_shipments(socket) do
    %{current_scope: scope, section: section, filters: filters} = socket.assigns
    selection = socket.assigns.visibility_scope
    filters = Map.put(filters, "scope", selection)
    query = String.trim(filters["query"] || "")
    active_filters = Enum.count(~w(stage carrier), &(filters[&1] not in [nil, ""]))
    all = Tracking.list(scope, section, "", filters |> Map.take(["scope"]))
    now = Tracking.now()

    assessments =
      if section == :active, do: DeliveryIntelligence.list_alerts(scope, all, now), else: %{}

    all_rows = Enum.map(all, &shipment(&1, assessments[&1.id], now))

    matching =
      if query == "" and active_filters == 0,
        do: all_rows,
        else: visible_rows(all_rows, Tracking.list(scope, section, query, filters))

    empty_reason =
      cond do
        all == [] ->
          :empty

        matching != [] ->
          nil

        query != "" and
            (active_filters == 0 or
               Tracking.list(scope, section, query, %{"scope" => selection}) == []) ->
          :search

        true ->
          :filters
      end

    entries = list_entries(section, matching)
    tasks = if section == :active, do: Parcelio.Tracking.FollowUps.list(scope), else: []

    socket =
      socket
      |> stream(:follow_ups, tasks, reset: true)
      |> assign(
        follow_up_count: length(tasks),
        summary: summary(section, all_rows),
        has_shipments?: all != [],
        empty_reason: empty_reason,
        active_filters: active_filters,
        has_filters?: active_filters > 0 or query != "",
        filter_carriers: Tracking.carriers(scope, section, selection),
        visible_count: length(matching)
      )

    update_shipments(socket, entries)
  end

  defp update_shipments(socket, entries) do
    previous = socket.assigns[:shipment_entries] || []
    signatures = Enum.map(entries, &{&1.dom_id, :erlang.phash2(&1)})

    socket = assign(socket, shipment_entries: signatures)

    if Enum.map(previous, &elem(&1, 0)) == Enum.map(signatures, &elem(&1, 0)) do
      Enum.zip([entries, previous, signatures])
      |> Enum.reduce(socket, fn
        {_entry, signature, signature}, socket -> socket
        {entry, _, _}, socket -> stream_insert(socket, :shipments, entry)
      end)
    else
      stream(socket, :shipments, entries, reset: true)
    end
  end

  defp visible_rows(rows, parcels) do
    ids = MapSet.new(parcels, & &1.id)
    Enum.filter(rows, &MapSet.member?(ids, &1.parcel.id))
  end

  defp shipment(parcel, assessment, now) do
    delivery = delivery(parcel, now)
    alerts = shipment_alerts(parcel, delivery_notice(parcel, delivery, assessment))

    %{
      dom_id: "shipment-#{parcel.id}",
      parcel: parcel,
      delivery: delivery,
      alerts: alerts,
      group: shipment_group(parcel, delivery, alerts)
    }
  end

  defp list_entries(:active, rows) do
    groups = Enum.group_by(rows, & &1.group)

    show_groups? =
      map_size(groups) > 1 or Enum.any?([:pickup, :action, :attention], &Map.has_key?(groups, &1))

    Enum.flat_map(@groups, fn {group, label} ->
      case Map.get(groups, group, []) do
        [] ->
          []

        items ->
          sorted = Enum.sort_by(items, &(&1.delivery.date || ~D[9999-12-31]), Date)

          if show_groups?,
            do: [
              %{dom_id: "shipment-group-#{group}", label: label, count: length(items)} | sorted
            ],
            else: sorted
      end
    end)
  end

  defp list_entries(:delivered, rows) do
    Enum.sort_by(rows, &(&1.parcel.delivered_at || ~U[0000-01-01 00:00:00Z]), {:desc, DateTime})
  end

  defp list_entries(:archived, rows),
    do: Enum.sort_by(rows, & &1.parcel.archived_at, {:desc, DateTime})

  defp summary(:active, []), do: nil

  defp summary(:active, rows) do
    groups = Enum.frequencies_by(rows, & &1.group)

    [
      if(length(rows) == 1, do: "1 active shipment", else: "#{length(rows)} active shipments"),
      if(count = groups[:pickup], do: "#{count} ready for pickup"),
      if(count = groups[:action], do: "#{count} requiring action"),
      if(count = groups[:today], do: "#{count} expected today"),
      if(count = groups[:attention],
        do: "#{count} #{if(count == 1, do: "needs", else: "need")} attention"
      )
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp summary(_, _), do: nil

  def heading(:active), do: "Overview"
  def heading(:delivered), do: "Delivered"
  def heading(:archived), do: "Archive"

  def empty_title(:active), do: "No active shipments"
  def empty_title(:delivered), do: "No deliveries yet"
  def empty_title(:archived), do: "Your archive is empty"
end
