defmodule ParcelioWeb.ParcelComponents do
  use ParcelioWeb, :html

  alias Parcelio.DeliveryIntelligence.{Assessment, Context}
  alias Parcelio.Tracking.{Engine, Parcel, Time}

  @stages [
    {"Waiting for a carrier update", "unknown"},
    {"Waiting for pickup", "pending"},
    {"Label created", "registered"},
    {"Accepted by carrier", "accepted"},
    {"On its way", "in_transit"},
    {"In customs", "customs"},
    {"Out for delivery", "out_for_delivery"},
    {"Ready for pickup", "ready_for_pickup"},
    {"Delivery attempted", "failed_attempt"},
    {"Delivery exception", "exception"},
    {"Returned", "returned"},
    {"Cancelled", "cancelled"},
    {"Delivered", "delivered"}
  ]

  def stage_options, do: @stages

  def stage_label(stage) do
    Enum.find_value(@stages, fn {label, key} -> if key == stage, do: label end) ||
      if(is_binary(stage),
        do: stage |> String.replace("_", " ") |> String.capitalize(),
        else: "Waiting for a carrier update"
      )
  end

  def stage(%{status: "delivered"}), do: "delivered"
  def stage(parcel), do: parcel.stage || parcel.status

  def event_description(event),
    do:
      (event.data || %{})["original_description"] || event.description || stage_label(event.stage)

  def title(parcel), do: parcel.name || parcel.merchant || parcel.tracking_number

  def carrier(parcel) do
    parcel.carrier_name || Engine.carrier_name(parcel.carrier_override || parcel.carrier) ||
      "Carrier pending"
  end

  def action_label("duties"), do: "Pay import duties or taxes"
  def action_label("documents"), do: "Send customs documents"
  def action_label("tax_id"), do: "Provide your tax ID"
  def action_label(_), do: nil

  def exception?(stage), do: stage in ~w(exception failed_attempt returned cancelled canceled)

  def interval_label(seconds) do
    cond do
      rem(seconds, 3_600) == 0 -> "#{div(seconds, 3_600)} hr"
      rem(seconds, 60) == 0 -> "#{div(seconds, 60)} min"
      seconds < 60 -> "#{seconds} sec"
      true -> "#{div(seconds, 60)} min #{rem(seconds, 60)} sec"
    end
  end

  def estimate(nil, _), do: nil
  def estimate(to, nil), do: Time.display(to)
  def estimate(to, to), do: Time.display(to)
  def estimate(to, from), do: "#{Time.display(from)} – #{Time.display(to)}"

  def delivery(parcel, now, recorded_delivery \\ nil)

  def delivery(%{status: "delivered"} = parcel, now, recorded_delivery) do
    value = parcel.delivered_at || parcel.metadata["delivered_at"] || recorded_delivery

    %{
      label: delivered_label(value, now),
      exact: Time.display(value),
      missed?: false,
      today?: false,
      date: display_date(value, Time.display_zone()),
      start_date: nil,
      date_only?: date_only?(value)
    }
  end

  def delivery(parcel, now, _recorded_delivery) do
    from = parcel.metadata["expected_delivery_from"]
    to = parcel.metadata["expected_delivery"]
    carrier_zone = Engine.carrier_zone(parcel.carrier || parcel.carrier_override)

    {zone, reliable?} =
      Time.destination_zone_info(parcel.metadata, carrier_zone, Time.display_zone())

    local_now = DateTime.shift_zone!(now, zone)
    {_, deadline, date} = Context.estimate(from, to, local_now, reliable?)
    today = DateTime.to_date(local_now)
    start_date = display_date(from, zone)

    label =
      cond do
        start_date && date && Date.before?(start_date, date) ->
          "#{relative_date(start_date, today)} – #{relative_date(date, today)}"

        date ->
          relative_date(date, today)

        true ->
          estimate(to, from) || "Not available"
      end

    %{
      label: label,
      exact: estimate(to, from),
      missed?: is_nil(parcel.archived_at) && deadline && DateTime.compare(now, deadline) != :lt,
      today?:
        date == today ||
          (start_date && date && !Date.before?(today, start_date) && !Date.after?(today, date)),
      date: date,
      start_date: start_date,
      date_only?: date_only?(to) && (is_nil(from) || date_only?(from))
    }
  end

  defp date_only?(value) when is_binary(value), do: match?({:ok, _}, Date.from_iso8601(value))
  defp date_only?(_), do: false

  def exact_date(date, today) do
    Calendar.strftime(date, if(date.year == today.year, do: "%-d %B", else: "%-d %B %Y"))
  end

  def relative_date(date, today) do
    case Date.diff(date, today) do
      -1 -> "Yesterday"
      0 -> "Today"
      1 -> "Tomorrow"
      days when days in 2..6 -> Calendar.strftime(date, "%A")
      _ -> exact_date(date, today)
    end
  end

  def date_heading(date, today) do
    exact = exact_date(date, today)
    relative = relative_date(date, today)
    if exact == relative, do: exact, else: "#{relative}, #{exact}"
  end

  def delivery_subtitle(%{date_only?: true, date: %Date{} = date} = delivery, now) do
    current_year = now |> Time.localize() |> DateTime.to_date() |> Map.fetch!(:year)
    start_date = delivery.start_date

    cond do
      start_date && Date.before?(start_date, date) ->
        "#{weekday_date(start_date, current_year)} – #{weekday_date(date, current_year)}"

      delivery.label not in ["Today", "Tomorrow", "Yesterday", Calendar.strftime(date, "%A")] ->
        nil

      true ->
        weekday_date(date, current_year)
    end
  end

  def delivery_subtitle(%{exact: exact, label: label}, _now) when exact == label, do: nil
  def delivery_subtitle(%{exact: exact}, _now), do: exact

  defp weekday_date(date, year) do
    Calendar.strftime(date, if(date.year == year, do: "%A, %-d %B", else: "%A, %-d %B %Y"))
  end

  defp delivered_label(value, now) do
    today = now |> Time.localize() |> DateTime.to_date()

    case display_date(value, Time.display_zone()) do
      nil -> Time.display(value) || "Date unavailable"
      date -> relative_date(date, today)
    end
  end

  defp display_date(%DateTime{} = instant, zone),
    do: instant |> DateTime.shift_zone!(zone) |> DateTime.to_date()

  defp display_date(value, zone) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} ->
        date

      _ ->
        case Time.timed_window(nil, value, zone) do
          {_, %DateTime{} = time} -> DateTime.to_date(time)
          _ -> nil
        end
    end
  end

  defp display_date(_, _), do: nil

  def delivery_notice(parcel, delivery, assessment) do
    cond do
      parcel.archived_at || parcel.status == "delivered" || Parcel.ready_for_pickup?(parcel) ->
        nil

      delivery.missed? ->
        %{label: "Estimate missed", source: "carrier", valid_until: nil}

      assessment ->
        label =
          if assessment.verdict == "uncertain",
            do: "Delivery date uncertain",
            else: Assessment.label(assessment.verdict)

        %{label: label, source: "assessment", valid_until: assessment.fresh_until}

      true ->
        nil
    end
  end

  def shipment_group(parcel, delivery, alerts) do
    cond do
      parcel.archived_at -> nil
      parcel.missing_since -> :attention
      parcel.status == "delivered" -> nil
      Parcel.ready_for_pickup?(parcel) -> :pickup
      action_label(parcel.metadata["recipient_action"]) -> :action
      alerts != [] or exception?(stage(parcel)) -> :attention
      delivery.today? -> :today
      delivery.date -> :upcoming
      true -> :waiting
    end
  end

  def shipment_alerts(%{archived_at: archived_at}, _) when not is_nil(archived_at), do: []

  def shipment_alerts(%{missing_since: at}, _) when not is_nil(at),
    do: ["Marked delivered, still missing"]

  def shipment_alerts(%{status: "delivered"}, _), do: []

  def shipment_alerts(parcel, notice) do
    [
      action_label(parcel.metadata["recipient_action"]),
      notice && notice.label,
      if(parcel.last_error, do: "Tracking update unavailable")
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  def tracking_icon("delivered"), do: "hero-check"
  def tracking_icon(stage) when stage in ["out_for_delivery", "in_transit"], do: "hero-truck"
  def tracking_icon("ready_for_pickup"), do: "hero-map-pin"
  def tracking_icon("customs"), do: "hero-document-text"
  def tracking_icon("registered"), do: "hero-tag"
  def tracking_icon(stage) when stage in [nil, "unknown", "pending"], do: "hero-clock"

  def tracking_icon(stage),
    do: if(exception?(stage), do: "hero-exclamation-circle", else: "hero-cube")

  attr :stage, :string, default: nil
  attr :badge, :boolean, default: false

  def status(assigns) do
    {tone, icon} =
      case assigns.stage do
        "delivered" ->
          {"positive", "hero-check-circle"}

        "out_for_delivery" ->
          {"positive", "hero-truck"}

        "ready_for_pickup" ->
          {"positive", "hero-map-pin"}

        stage ->
          if(exception?(stage),
            do: {"warning", tracking_icon(stage)},
            else: {"neutral", if(assigns.badge, do: tracking_icon(stage))}
          )
      end

    assigns = assign(assigns, tone: tone, icon: icon)

    ~H"""
    <span class={["shipment-status", "tone-#{@tone}", @badge && "status-badge"]}>
      <.icon :if={@icon} name={@icon} class="size-4 shrink-0" />
      {stage_label(@stage)}
    </span>
    """
  end

  attr :parcel, Parcel, required: true
  attr :id, :string, required: true
  attr :delivery, :map, required: true
  attr :alerts, :list, required: true
  attr :section, :atom, required: true

  def shipment_row(assigns) do
    ~H"""
    <li id={@id} class="shipment-row">
      <.link
        navigate={~p"/parcels/#{@parcel.id}?#{%{from: @section}}"}
        class="shipment-link"
        data-shipment-link
      >
        <.icon name="hero-cube" class="shipment-mark size-5" />
        <div class="shipment-ident">
          <span class="shipment-name">
            {title(@parcel)}
            <span :if={@parcel.visibility == :household} title="Shared with household">
              <.icon name="hero-user-group" class="size-3.5 align-middle muted" />
              <span class="sr-only">Shared with household</span>
            </span>
          </span>
          <p class="shipment-subtitle">
            <span>{carrier(@parcel)}</span>
            <span :if={@parcel.order_progress} class="order-progress">
              <.icon name="hero-square-3-stack-3d" class="size-3.5" /> {@parcel.order_progress}
            </span>
            <span :if={title(@parcel) != @parcel.tracking_number} class="shipment-code">
              <span aria-hidden="true">·</span> {@parcel.tracking_number}
            </span>
          </p>
        </div>
        <div class="shipment-state">
          <.status stage={stage(@parcel)} />
          <p :if={@alerts != []} class="shipment-alert">{Enum.join(@alerts, " · ")}</p>
        </div>
        <div
          :if={@section != :archived && !Parcel.ready_for_pickup?(@parcel)}
          class="shipment-delivery"
        >
          <span class="sr-only">{if(@section == :delivered,
            do: "Delivered",
            else: "Expected delivery"
          )}</span>
          <span
            class={[
              "shipment-date",
              @delivery.missed? && "tone-warning",
              @section == :delivered && "tone-positive",
              is_nil(@delivery.exact) && "date-unavailable"
            ]}
            title={@delivery.exact}
          >
            {@delivery.label}
          </span>
        </div>
        <.icon name="hero-chevron-right" class="row-chevron size-4" />
      </.link>
    </li>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :back_path, :string, required: true
  attr :initial_focus, :string, required: true
  attr :return_focus, :string, required: true
  slot :inner_block, required: true

  def parcel_dialog(assigns) do
    ~H"""
    <div class="modal-overlay" phx-window-keydown={JS.patch(@back_path)} phx-key="escape">
      <.link patch={@back_path} class="modal-backdrop" aria-hidden="true" tabindex="-1">
        <span class="sr-only">Close</span>
      </.link>
      <section
        id={@id}
        role="dialog"
        aria-modal="true"
        aria-labelledby={"#{@id}-title"}
        class="modal-panel"
        phx-mounted={JS.focus(to: @initial_focus)}
        phx-hook="ParcelDialog"
        data-return-focus={@return_focus}
      >
        <.focus_wrap id={"#{@id}-focus"}>
          <header class="modal-heading">
            <h2 id={"#{@id}-title"}>{@title}</h2>
            <.link patch={@back_path} class="icon-button" aria-label="Close dialog">
              <.icon name="hero-x-mark" class="size-5" />
            </.link>
          </header>
          {render_slot(@inner_block)}
        </.focus_wrap>
      </section>
    </div>
    """
  end

  attr :form, :any, required: true
  attr :id, :string, required: true
  attr :editing, :boolean, default: false
  attr :back_path, :string, required: true
  attr :suggestions, :list, default: []

  def parcel_form(assigns) do
    ~H"""
    <.form for={@form} id={@id} phx-submit="save" phx-change="validate" class="form-stack">
      <.input
        :if={!@editing}
        field={@form[:tracking_number]}
        label="Tracking number"
        placeholder="Paste or enter tracking number"
        autocapitalize="characters"
        autocomplete="off"
        spellcheck="false"
        maxlength="100"
        required
      />
      <div :if={@suggestions != []} class="candidate-list">
        <p>Suggested carriers</p>
        <div>
          <button
            :for={id <- @suggestions}
            id={"pick-carrier-#{id}"}
            class="button button-secondary"
            type="button"
            phx-click={
              JS.dispatch("parcelio:pick-carrier",
                to: "##{@form[:carrier_override].id}-picker",
                detail: %{id: id, name: Engine.carrier_name(id)}
              )
            }
          >
            {Engine.carrier_name(id)}
          </button>
        </div>
      </div>
      <.carrier_picker field={@form[:carrier_override]} />
      <div class="parcel-visibility">
        <p>Who can see this parcel?</p>
        <ParcelioWeb.SettingsComponents.settings_choices
          field={@form[:visibility]}
          label="Who can see this parcel?"
          options={[
            {"private", "Private", "Only you can see this parcel."},
            {"household", "Household", "Everyone in your household can see this parcel."}
          ]}
        />
        <p :if={@editing} class="muted text-sm">
          Making a parcel private removes followers. Alerts that have already arrived remain on their devices.
        </p>
      </div>
      <details
        id={"#{@id}-details"}
        class="parcel-fields"
        open={
          @editing ||
            field_errors?(@form, [
              :name,
              :merchant,
              :tags,
              :notes,
              :postcode,
              :phone_digits
            ])
        }
        phx-mounted={JS.ignore_attributes("open")}
      >
        <summary class="disclosure-trigger">
          Parcel details <.icon name="hero-chevron-down" class="size-4" />
        </summary>
        <div class="form-stack parcel-field-body">
          <div class="pair-grid">
            <.input field={@form[:name]} label="Parcel name" placeholder="Optional" maxlength="120" />
            <.input field={@form[:merchant]} label="Merchant" placeholder="Optional" maxlength="120" />
          </div>
          <.input field={@form[:tags]} label="Tags" placeholder="e.g. work, returns" maxlength="300" />
          <.input field={@form[:notes]} type="textarea" label="Notes" maxlength="4000" />
          <details
            id={"#{@id}-verification"}
            class="parcel-fields"
            open={
              Enum.any?([:postcode, :phone_digits], &(@form[&1].value not in [nil, ""])) ||
                field_errors?(@form, [:postcode, :phone_digits])
            }
            phx-mounted={JS.ignore_attributes("open")}
          >
            <summary class="disclosure-trigger">
              Carrier verification details <.icon name="hero-chevron-down" class="size-4" />
            </summary>
            <div class="pair-grid parcel-field-body">
              <.input
                field={@form[:postcode]}
                label="Destination postal code"
                autocomplete="off"
                maxlength="20"
              />
              <.input
                field={@form[:phone_digits]}
                label="Last digits of recipient phone"
                inputmode="numeric"
                autocomplete="off"
                maxlength="8"
              />
            </div>
          </details>
        </div>
      </details>
      <div :if={!@editing} class="parcel-relations">
        <.action_disclosure
          id={"#{@id}-boxes"}
          title="More boxes in this order"
          icon="hero-square-3-stack-3d"
        >
          <.input
            id={"#{@id}-extra-numbers"}
            type="textarea"
            name="parcel[extra_numbers]"
            value={@form.params["extra_numbers"] || ""}
            label="Additional tracking numbers, one per line"
            rows="2"
          />
        </.action_disclosure>
        <.action_disclosure
          id={"#{@id}-handoff"}
          title="Same parcel, another carrier"
          icon="hero-arrows-right-left"
        >
          <.input
            id={"#{@id}-original-number"}
            name="parcel[same_as]"
            value={@form.params["same_as"]}
            label="Original tracking number"
            autocomplete="off"
          />
        </.action_disclosure>
      </div>
      <footer class="form-actions">
        <.link patch={@back_path} class="button button-quiet">Cancel</.link>
        <button type="submit" class="button button-primary" phx-disable-with="Saving…">
          {if(@editing, do: "Save changes", else: "Add parcel")}
        </button>
      </footer>
    </.form>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true

  defp carrier_picker(%{field: field} = assigns) do
    errors = if used_input?(field), do: Enum.map(field.errors, &translate_error/1), else: []
    assigns = assign(assigns, label: Engine.carrier_name(field.value) || "", errors: errors)

    ~H"""
    <div>
      <.input type="hidden" field={@field} id={"#{@field.id}-value"} />
      <div
        id={"#{@field.id}-picker"}
        class="carrier-picker"
        phx-hook="CarrierPicker"
        phx-update="ignore"
        data-value={@field.value || ""}
        data-label={@label}
        data-invalid={to_string(@errors != [])}
        data-directory={~p"/carriers/directory"}
      >
        <div class="carrier-control">
          <.input
            id={@field.id}
            name=""
            value={@label}
            label="Carrier (optional)"
            placeholder="Search all carriers"
            role="combobox"
            aria-autocomplete="list"
            aria-expanded="false"
            aria-controls={"#{@field.id}-options"}
            autocomplete="off"
            autocapitalize="none"
            spellcheck="false"
            maxlength="80"
          />
          <button
            id={"#{@field.id}-clear"}
            type="button"
            class="icon-button carrier-clear"
            aria-label="Use automatic carrier detection"
            title="Use automatic carrier detection"
            hidden={@field.value in [nil, ""]}
          >
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </div>
        <div class="carrier-popup" hidden>
          <ul id={"#{@field.id}-options"} role="listbox" aria-label="Carriers"></ul>
          <p class="carrier-hint" hidden></p>
          <button id={"#{@field.id}-retry"} type="button" class="text-action carrier-retry" hidden>Try again</button>
          <div id={"#{@field.id}-pages"} class="carrier-pages" hidden>
            <span data-range></span>
            <button
              type="button"
              class="icon-button"
              aria-label="Previous carriers"
              data-previous
            >
              <.icon name="hero-chevron-left" class="size-4" />
            </button>
            <button type="button" class="icon-button" aria-label="Next carriers" data-next>
              <.icon name="hero-chevron-right" class="size-4" />
            </button>
          </div>
        </div>
        <span class="sr-only" role="status"></span>
      </div>
      <.input_errors id={@field.id} errors={@errors} />
    </div>
    """
  end

  defp field_errors?(form, fields), do: Enum.any?(fields, &(form[&1].errors != []))
end
