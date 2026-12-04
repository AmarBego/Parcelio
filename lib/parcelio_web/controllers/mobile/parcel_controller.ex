defmodule ParcelioWeb.Mobile.ParcelController do
  use ParcelioWeb, :controller

  alias Parcelio.{DeliveryIntelligence, Tracking}
  alias ParcelioWeb.ParcelComponents

  @summary_fields ~w(id tracking_number name merchant order_progress carrier_name status status_text stage visibility
                     archived_at delivered_at missing_since last_synced_at)a
  @event_fields ~w(id source_carrier occurred_at carrier_time description location stage recipient_action)a

  def index(conn, params) do
    with {:ok, section} <- section(params["section"]),
         search when is_binary(search) and byte_size(search) <= 200 <-
           Map.get(params, "search", "") do
      scope = conn.assigns.current_scope
      now = Tracking.now()
      parcels = Tracking.list(scope, section, search)

      alerts =
        if section == :active,
          do: DeliveryIntelligence.list_alerts(scope, parcels, now),
          else: %{}

      json(conn, %{parcels: Enum.map(parcels, &summary(&1, scope, now, alerts[&1.id]))})
    else
      _ -> failure(conn, :bad_request, "invalid_filter")
    end
  end

  def lookup(conn, %{"numbers" => numbers}) when is_list(numbers) and length(numbers) <= 6 do
    scope = conn.assigns.current_scope

    json(conn, %{
      parcels:
        Enum.map(Tracking.match_numbers(scope, numbers), &summary(&1, scope, Tracking.now(), nil))
    })
  end

  def lookup(conn, _), do: failure(conn, :bad_request, "invalid_numbers")

  def show(conn, %{"id" => id}) do
    scope = conn.assigns.current_scope

    with {:ok, id} <- parcel_id(id),
         %{} = parcel <- Tracking.get(scope, id) do
      now = Tracking.now()
      assessment = DeliveryIntelligence.list_alerts(scope, [parcel], now)[parcel.id]

      json(conn, %{
        parcel: summary(parcel, scope, now, assessment),
        follow_ups:
          Enum.map(
            Parcelio.Tracking.FollowUps.entries_for(scope, parcel.id),
            &Parcelio.Tracking.FollowUps.present(&1, scope)
          ),
        has_receipt: Parcelio.Tracking.ReturnReceipts.stored?(scope, parcel),
        return_of_id: if(scope.user.id == parcel.user_id, do: parcel.return_of_id),
        handed_over_on: if(scope.user.id == parcel.user_id, do: parcel.handed_over_on),
        returns:
          Enum.map(
            Parcelio.Tracking.FollowUps.returns(scope, parcel.id),
            &%{id: &1.id, name: &1.tracking_number}
          ),
        legs:
          Enum.map(Tracking.legs(scope, parcel.id), fn leg ->
            %{
              number: leg.tracking_number,
              carrier: ParcelComponents.carrier(leg),
              url:
                Parcelio.Tracking.Engine.carrier_url(
                  leg.carrier_override || leg.carrier,
                  leg.tracking_number
                )
            }
          end),
        carrier_url:
          Parcelio.Tracking.Engine.carrier_url(
            parcel.carrier_override || parcel.carrier,
            parcel.tracking_number
          ),
        pickup: Tracking.pickup_details(scope, parcel),
        events:
          Enum.map(Tracking.events(scope, parcel.id), fn event ->
            event
            |> Map.take(@event_fields)
            |> Map.put(:description, ParcelComponents.event_description(event))
          end)
      })
    else
      _ -> failure(conn, :not_found, "parcel_not_found")
    end
  end

  def create(conn, %{"parcel" => attrs}) when is_map(attrs) do
    scope = conn.assigns.current_scope
    attrs = Map.take(attrs, ~w(tracking_number name visibility extra_numbers same_as))

    case Tracking.create(scope, attrs) do
      {:ok, parcel} ->
        conn
        |> put_status(:created)
        |> json(%{parcel: summary(parcel, scope, Tracking.now(), nil)})

      {:error, %Ecto.Changeset{} = changeset} ->
        errors =
          Ecto.Changeset.traverse_errors(changeset, &ParcelioWeb.CoreComponents.translate_error/1)

        conn
        |> put_status(:unprocessable_content)
        |> json(%{error: "invalid_parcel", fields: errors})

      {:error, :not_found} ->
        failure(conn, :not_found, "parcel_not_found")
    end
  end

  def create(conn, _), do: failure(conn, :bad_request, "invalid_parcel")

  def refresh(conn, %{"id" => id}) do
    with {:ok, id} <- parcel_id(id),
         {:ok, _} <- Tracking.schedule_refresh(conn.assigns.current_scope, id) do
      send_resp(conn, :accepted, "")
    else
      {:error, :archived} -> failure(conn, :conflict, "parcel_archived")
      {:error, :not_found} -> failure(conn, :not_found, "parcel_not_found")
    end
  end

  def missing(conn, %{"id" => id, "missing" => flag}) when is_boolean(flag) do
    case Tracking.report_missing(conn.assigns.current_scope, id, flag) do
      {:ok, _} -> send_resp(conn, :no_content, "")
      _ -> failure(conn, :not_found, "parcel_not_found")
    end
  end

  def missing(conn, _), do: failure(conn, :bad_request, "invalid_request")

  def claim_pickup(conn, %{"id" => id}), do: set_claim(conn, id, true)
  def release_pickup(conn, %{"id" => id}), do: set_claim(conn, id, false)

  defp set_claim(conn, id, claim?) do
    with {:ok, id} <- parcel_id(id),
         {:ok, _parcel} <- Tracking.set_pickup_claim(conn.assigns.current_scope, id, claim?) do
      send_resp(conn, :no_content, "")
    else
      {:error, :not_found} ->
        failure(conn, :not_found, "parcel_not_found")

      {:error, reason} when reason in [:pickup_taken, :pickup_unavailable] ->
        failure(conn, :conflict, Atom.to_string(reason))
    end
  end

  defp section(nil), do: {:ok, :active}
  defp section("active"), do: {:ok, :active}
  defp section("delivered"), do: {:ok, :delivered}
  defp section("archived"), do: {:ok, :archived}
  defp section(_), do: :error

  defp parcel_id(id) when byte_size(id) <= 19 do
    case Integer.parse(id) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :not_found}
    end
  end

  defp parcel_id(_), do: {:error, :not_found}

  defp summary(parcel, scope, now, assessment) do
    delivery = ParcelComponents.delivery(parcel, now)
    notice = ParcelComponents.delivery_notice(parcel, delivery, assessment)
    alerts = ParcelComponents.shipment_alerts(parcel, notice)
    pending? = parcel.refresh_requested || Tracking.refreshing?(parcel)

    parcel
    |> Map.take(@summary_fields)
    |> Map.merge(%{
      owned: parcel.user_id == scope.user.id,
      delivery_label: if(delivery.exact, do: delivery.label),
      delivery_detail: ParcelComponents.delivery_subtitle(delivery, now),
      delivery_date: delivery.date,
      delivery_window: Parcelio.Tracking.FollowUps.delivery_window(parcel.metadata),
      delivery_notice: notice,
      overview_group: ParcelComponents.shipment_group(parcel, delivery, alerts),
      overview_alerts: alerts,
      refresh_pending: pending?,
      refresh_due_at: if(pending?, do: parcel.next_refresh_at)
    })
  end

  defp failure(conn, status, code), do: conn |> put_status(status) |> json(%{error: code})
end
