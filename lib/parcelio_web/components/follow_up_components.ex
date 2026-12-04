defmodule ParcelioWeb.FollowUpComponents do
  use ParcelioWeb, :html

  attr :entry, :map, required: true
  attr :link_to_parcel, :boolean, default: true

  def entry(assigns) do
    ~H"""
    <div id={"follow-up-#{@entry.id}"} class="follow-up-entry">
      <%= cond do %>
        <% @entry.kind == "pickup" || @entry.state == "refunded" -> %>
          <%= if @link_to_parcel && @entry.parcel_id do %>
            <.link navigate={~p"/parcels/#{@entry.parcel_id}"} class="follow-up-row">
              <.entry_summary entry={@entry} />
              <.icon name="hero-chevron-right" class="size-4 follow-up-chevron" />
            </.link>
          <% else %>
            <div class="follow-up-row"><.entry_summary entry={@entry} /></div>
          <% end %>
        <% true -> %>
          <details id={"follow-up-options-#{@entry.id}"} phx-mounted={JS.ignore_attributes("open")}>
            <summary class="follow-up-row disclosure-trigger">
              <.entry_summary entry={@entry} />
              <.icon name="hero-chevron-down" class="size-4 follow-up-chevron" />
            </summary>
            <div class="follow-up-controls">
              <.work_form
                :let={work}
                :if={@entry.kind == "dispatch" && @entry.owner}
                action="attach"
                record={@entry.id}
                button="Attach tracking number"
              >
                <div id={"dispatch-number-#{@entry.id}"} phx-update="ignore">
                  <.input
                    field={work[:number]}
                    label="Tracking number"
                    autocomplete="off"
                    maxlength="100"
                    required
                  />
                </div>
              </.work_form>
              <.work_form
                :let={work}
                :if={@entry.kind == "refund" && @entry.owner && @entry.state == "pending"}
                action="refund"
                record={@entry.id}
                button="Save reminder"
              >
                <div id={"refund-date-#{@entry.id}-#{@entry.due_on}"} phx-update="ignore">
                  <.input
                    field={work[:date]}
                    type="date"
                    value={@entry.due_on}
                    label="Check my refund on"
                    required
                  />
                </div>
              </.work_form>
              <div class="workflow-actions">
                <%= if @entry.kind == "receive" && @entry.recipient && @entry.state != "received" do %>
                  <.work_form
                    :if={@entry.state == "open"}
                    action="respond"
                    record={@entry.id}
                    state="home"
                    button="I’ll be home"
                  />
                  <.work_form
                    action="respond"
                    record={@entry.id}
                    state="received"
                    button="I’ve got it"
                    variant="button-secondary"
                  />
                <% end %>
                <.link
                  :if={@link_to_parcel && @entry.parcel_id}
                  navigate={~p"/parcels/#{@entry.parcel_id}"}
                  class="text-action"
                >
                  Open parcel <.icon name="hero-arrow-right" class="size-4" />
                </.link>
                <.work_form
                  :if={@entry.owner}
                  action="close"
                  record={@entry.id}
                  button={if(@entry.kind == "refund", do: "Refund received", else: "Dismiss")}
                  variant={if(@entry.kind == "refund", do: "button-secondary", else: "button-quiet")}
                />
              </div>
            </div>
          </details>
      <% end %>
    </div>
    """
  end

  attr :entry, :map, required: true

  defp entry_summary(assigns) do
    ~H"""
    <span class={["follow-up-symbol", @entry.due && @entry.kind != "receive" && "is-due"]}>
      <.icon name={entry_icon(@entry.kind)} class="size-[18px]" />
    </span>
    <span class="follow-up-copy">
      <strong>{@entry.title}</strong>
      <span>{label(@entry)}<span :if={@entry.receive_window}> · {@entry.receive_window}</span></span>
    </span>
    <time :if={@entry.due_on} datetime={@entry.due_on} class="follow-up-date">
      <.icon name="hero-calendar-days" class="size-4" /> {Calendar.strftime(
        @entry.due_on,
        "%-d %b %Y"
      )}
    </time>
    """
  end

  defp entry_icon("dispatch"), do: "hero-clock"
  defp entry_icon("receive"), do: "hero-home"
  defp entry_icon("pickup"), do: "hero-map-pin"
  defp entry_icon("refund"), do: "hero-arrow-uturn-left"

  defp label(%{kind: "receive", state: state, person: person}) do
    case state do
      "received" -> "#{person} received it"
      "home" -> "#{person} will be home"
      _ -> "Asked #{person} to receive it"
    end
  end

  defp label(%{kind: "dispatch", due: true}), do: "Follow up with the shop"
  defp label(%{kind: "dispatch"}), do: "Waiting for dispatch"
  defp label(%{kind: "pickup", recipient: true}), do: "Collection deadline"
  defp label(%{kind: "pickup", person: person}), do: "Pickup reminder for #{person}"
  defp label(%{state: "refunded"}), do: "Refund received"
  defp label(%{state: "pending"}), do: "Delivered to retailer · check refund"
  defp label(_), do: "Return in transit"

  attr :action, :string, required: true
  attr :record, :integer, required: true
  attr :button, :string, required: true
  attr :variant, :string, default: "button-primary"
  attr :state, :string, default: nil
  slot :inner_block

  defp work_form(assigns) do
    id =
      Enum.join(
        Enum.reject(["work", assigns.action, assigns.record, assigns.state], &is_nil/1),
        "-"
      )

    assigns = assign(assigns, id: id, form: to_form(%{}, as: :work, id: id))

    ~H"""
    <.form for={@form} id={@id} phx-submit="workflow" class="workflow-form">
      <.input type="hidden" field={@form[:action]} value={@action} />
      <.input type="hidden" field={@form[:id]} value={@record} />
      <.input :if={@state} type="hidden" field={@form[:state]} value={@state} />
      {render_slot(@inner_block, @form)}
      <button class={["button", @variant]} type="submit" phx-disable-with="Saving…">{@button}</button>
    </.form>
    """
  end

  attr :parcel, :map, required: true
  attr :deadline, :any, default: nil
  attr :owner?, :boolean, required: true

  def collection_deadline(assigns) do
    ~H"""
    <div :if={@deadline || @owner?} class="pickup-deadline">
      <p :if={@deadline} class="action-label">
        <.icon name="hero-calendar-days" class="size-[18px]" /> Collect by
        <time datetime={@deadline}>{Calendar.strftime(@deadline, "%-d %B %Y")}</time>
      </p>
      <.action_disclosure
        :if={@owner?}
        id="collection-deadline"
        title={if(@deadline, do: "Change collection deadline", else: "Set collection deadline")}
      >
        <.work_form :let={work} action="pickup" record={@parcel.id} button="Save deadline">
          <.input field={work[:date]} type="date" value={@deadline} label="Collect by" required />
        </.work_form>
      </.action_disclosure>
    </div>
    """
  end

  attr :parcel, :map, required: true
  attr :members, :list, required: true
  attr :delivery_date, :any, required: true

  def parcel_actions(assigns) do
    ~H"""
    <.action_disclosure
      :if={
        @members != [] && @parcel.visibility == :private && !@parcel.archived_at &&
          @parcel.status != "delivered"
      }
      id="request-receiver"
      title="Ask someone to receive it"
      icon="hero-home"
    >
      <p class="record-meta">They’ll see your name and any delivery timing you choose to share.</p>
      <.work_form :let={work} action="receive" record={@parcel.id} button="Send request">
        <.input
          field={work[:member]}
          type="select"
          options={@members}
          prompt="Choose a household member"
          label="Household member"
          required
        />
        <.input
          field={work[:date]}
          type="date"
          value={@delivery_date}
          label="Expected date (optional)"
        />
        <.input
          :if={window = Parcelio.Tracking.FollowUps.delivery_window(@parcel.metadata)}
          field={work[:window]}
          type="checkbox"
          checked
          label={"Include carrier window · #{window}"}
        />
      </.work_form>
    </.action_disclosure>
    <%= if @parcel.return_of_id do %>
      <.action_disclosure id="return-handover" title="Drop-off date" icon="hero-calendar-days">
        <.work_form :let={work} action="handover" record={@parcel.id} button="Save drop-off date">
          <.input
            field={work[:date]}
            type="date"
            value={@parcel.handed_over_on}
            label="Date handed over"
            required
          />
        </.work_form>
      </.action_disclosure>
    <% else %>
      <.action_disclosure id="track-return" title="Track a return" icon="hero-arrow-uturn-left">
        <.work_form :let={work} action="return" record={@parcel.id} button="Track return">
          <.input
            field={work[:number]}
            label="Return tracking number"
            autocomplete="off"
            required
            maxlength="100"
          />
          <.input field={work[:handover]} type="date" label="Date handed over (optional)" />
          <.input field={work[:date]} type="date" label="Refund reminder (optional)" />
          <p class="record-meta">The reminder starts once the retailer receives the return.</p>
        </.work_form>
      </.action_disclosure>
    <% end %>
    """
  end
end
