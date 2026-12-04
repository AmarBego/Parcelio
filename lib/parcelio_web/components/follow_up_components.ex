defmodule ParcelioWeb.FollowUpComponents do
  use ParcelioWeb, :html

  attr :entry, :map, required: true

  def entry(assigns) do
    ~H"""
    <div class="form-stack" id={"follow-up-#{@entry.id}"}>
      <strong>{@entry.title}</strong>
      <span>{label(@entry)} {if @entry.due_on, do: "· #{@entry.due_on}"}</span>
      <span :if={@entry.receive_window}>Delivery window · {@entry.receive_window}</span>
      <.link :if={@entry.parcel_id} navigate={~p"/parcels/#{@entry.parcel_id}"}>Open parcel</.link>
      <.work_form
        :if={@entry.kind == "dispatch" && @entry.owner}
        action="attach"
        record={@entry.id}
        button="Attach tracking number"
      >
        <.input name="work[number]" value="" label="Tracking number" required maxlength="100" />
      </.work_form>
      <%= if @entry.kind == "receive" && @entry.recipient && @entry.state != "received" do %>
        <.work_form
          :if={@entry.state == "open"}
          action="respond"
          record={@entry.id}
          button="I’ll be home"
        >
          <.input name="work[state]" type="hidden" value="home" />
        </.work_form>
        <.work_form action="respond" record={@entry.id} button="I’ve got it">
          <.input name="work[state]" type="hidden" value="received" />
        </.work_form>
      <% end %>
      <.work_form
        :if={@entry.kind == "refund" && @entry.owner && @entry.state == "pending"}
        action="refund"
        record={@entry.id}
        button="Save refund reminder"
      >
        <.input
          name="work[date]"
          type="date"
          value={@entry.due_on}
          label="Check my refund on"
          required
        />
      </.work_form>
      <.work_form
        :if={
          @entry.owner && @entry.kind in ["receive", "dispatch", "refund"] &&
            @entry.state != "refunded"
        }
        action="close"
        record={@entry.id}
        button={if(@entry.kind == "refund", do: "Refund received", else: "Dismiss")}
      />
    </div>
    """
  end

  defp label(%{kind: "receive", state: state, person: person}) do
    case state do
      "received" -> "#{person} received it"
      "home" -> "#{person} will be home"
      _ -> "Asked #{person} to receive it"
    end
  end

  defp label(%{kind: "dispatch", due: true}), do: "Follow up with the shop"
  defp label(%{kind: "dispatch"}), do: "Waiting for dispatch"
  defp label(%{kind: "pickup", person: person}), do: "Collect by · #{person}"
  defp label(%{state: "refunded"}), do: "Refund received"
  defp label(%{state: "pending"}), do: "Delivered to retailer · check refund"
  defp label(_), do: "Return in transit"

  attr :action, :string, required: true
  attr :record, :integer, required: true
  attr :button, :string, required: true
  slot :inner_block

  defp work_form(assigns) do
    ~H"""
    <.form
      for={to_form(%{}, as: :work)}
      id={"work-#{@action}-#{@record}-#{String.replace(@button, " ", "-")}"}
      phx-submit="workflow"
      class="form-stack"
    >
      <.input type="hidden" name="work[action]" value={@action} />
      <.input type="hidden" name="work[id]" value={@record} />
      {render_slot(@inner_block)}
      <button class="button button-secondary" type="submit">{@button}</button>
    </.form>
    """
  end

  attr :parcel, :map, required: true
  attr :pickup, :map, default: nil
  attr :members, :list, required: true
  attr :has_receipt, :boolean, default: false
  attr :returns, :list, required: true
  attr :entries, :list, required: true

  def parcel(assigns) do
    ~H"""
    <section class="settings-card form-stack" id="parcel-follow-ups">
      <.entry :for={entry <- @entries} entry={entry} />
      <details :if={@pickup}>
        <summary>Set collection deadline</summary>
        <.work_form action="pickup" record={@parcel.id} button="Save collection deadline">
          <.input type="date" name="work[date]" value={@pickup.deadline} label="Collect by" required />
        </.work_form>
      </details>
      <details :if={
        @members != [] && @parcel.visibility == :private && !@parcel.archived_at &&
          @parcel.status != "delivered"
      }>
        <summary>Ask someone to receive it</summary>
        <p>They’ll see your name and the delivery date you share.</p>
        <.work_form action="receive" record={@parcel.id} button="Send request">
          <.input
            type="select"
            name="work[member]"
            options={@members}
            value=""
            label="Household member"
            required
          />
          <.input
            type="date"
            name="work[date]"
            value={ParcelioWeb.ParcelComponents.delivery(@parcel, Parcelio.Tracking.now()).date}
            label="Expected date (optional)"
          />
          <.input
            :if={window = Parcelio.Tracking.FollowUps.delivery_window(@parcel.metadata)}
            name="work[window]"
            type="checkbox"
            value="true"
            checked
            label={"Include carrier window · #{window}"}
          />
        </.work_form>
      </details>
      <%= if @parcel.return_of_id do %>
        <.link :if={@has_receipt} href={~p"/parcels/#{@parcel.id}/receipt"} download>Download drop-off receipt</.link>
        <.link navigate={~p"/parcels/#{@parcel.return_of_id}"}>Original purchase</.link>
        <.work_form action="handover" record={@parcel.id} button="Save drop-off date">
          <.input
            type="date"
            name="work[date]"
            value={@parcel.handed_over_on}
            label="Date handed over"
            required
          />
        </.work_form>
      <% else %>
        <.link :for={p <- @returns} navigate={~p"/parcels/#{p.id}"}>Return · {p.tracking_number}</.link>
        <details>
          <summary>Track a return</summary>
          <.work_form action="return" record={@parcel.id} button="Track return">
            <.input
              name="work[number]"
              value=""
              label="Return tracking number"
              required
              maxlength="100"
            />
            <.input type="date" name="work[handover]" value="" label="Date handed over (optional)" />
            <.input
              type="date"
              name="work[date]"
              value=""
              label="Check refund after retailer receives it (optional date)"
            />
          </.work_form>
        </details>
      <% end %>
    </section>
    """
  end
end
