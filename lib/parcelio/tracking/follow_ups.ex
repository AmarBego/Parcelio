defmodule Parcelio.Tracking.FollowUps do
  @moduledoc "Owner and recipient actions for orders, collections, returns and private delivery requests."
  import Ecto.Query
  import Ecto.Changeset
  alias Parcelio.{Accounts, Repo, Tracking}
  alias Parcelio.Accounts.{Scope, User}
  alias Parcelio.Tracking.{FollowUp, Parcel, Time}

  def today, do: Tracking.now() |> Time.localize() |> DateTime.to_date()

  def eligible do
    from f in FollowUp,
      join: owner in User,
      on: owner.id == f.owner_id and owner.status == :active,
      join: recipient in User,
      on: recipient.id == f.recipient_id and recipient.status == :active,
      left_join: p in Parcel,
      on: p.id == f.parcel_id,
      where: is_nil(f.parcel_id) or (p.user_id == f.owner_id and is_nil(p.archived_at)),
      where: f.kind != "receive" or p.visibility == :private,
      where:
        f.kind != "pickup" or
          (f.recipient_id == f.owner_id and
             (is_nil(p.pickup_by_id) or p.pickup_by_id == f.owner_id)) or
          (p.visibility == :household and p.pickup_by_id == f.recipient_id)
  end

  def visible(%Scope{user: user}) do
    from [f, owner, recipient, _p] in eligible(),
      where: f.owner_id == ^user.id or f.recipient_id == ^user.id,
      preload: [owner: owner, recipient: recipient]
  end

  def list(scope) do
    scope
    |> visible()
    |> where(
      [f],
      f.state != "refunded" and (f.state != "received" or f.owner_id == ^scope.user.id)
    )
    |> order_by([f], asc_nulls_last: f.due_on, desc: f.id)
    |> Repo.all()
    |> Enum.map(&present(&1, scope))
  end

  def present(f, scope) do
    owner = f.owner_id == scope.user.id

    title =
      case f.kind do
        "receive" -> "A parcel for " <> User.display_name(f.owner)
        "dispatch" -> f.title
        "refund" -> "Return · " <> (f.title || "Parcel")
        "pickup" -> "Collect " <> (f.title || "your parcel")
      end

    %{
      id: f.id,
      kind: f.kind,
      title: title,
      state: f.state,
      due_on: f.due_on,
      receive_window: f.receive_window,
      owner: owner,
      recipient: f.recipient_id == scope.user.id,
      person: User.display_name(f.recipient),
      parcel_id: if(owner or f.kind == "pickup", do: f.parcel_id),
      due: due?(f, today())
    }
  end

  defp with_account(scope, fun) do
    result =
      Repo.transact(
        fn ->
          if Accounts.active_user(scope), do: fun.(), else: {:error, :unavailable}
        end,
        mode: :immediate
      )

    if match?({:ok, _}, result), do: Tracking.refresh_household_views()
    result
  end

  def waiting(scope, name, date) do
    with true <-
           is_binary(name) and byte_size(name) <= 480 and
             String.length(String.trim(name)) in 1..120,
         {:ok, day} <- parse_day(date) do
      with_account(scope, fn ->
        Repo.insert(%FollowUp{
          kind: "dispatch",
          title: String.trim(name),
          due_on: day,
          owner_id: scope.user.id,
          recipient_id: scope.user.id
        })
      end)
    else
      _ -> {:error, :invalid}
    end
  end

  def attach(scope, id, number) do
    with_account(scope, fn ->
      with %FollowUp{kind: "dispatch"} = f <- owned_entry(scope, id),
           {:ok, parcel} <-
             Tracking.create(scope, %{"tracking_number" => number, "name" => f.title}),
           {:ok, _} <- Repo.delete(f),
           do: {:ok, parcel},
           else: (_ -> {:error, :invalid})
    end)
  end

  def delivery_window(metadata) do
    with from when is_binary(from) <- safe_time(metadata["expected_delivery_from"]),
         to when is_binary(to) and to != from <- safe_time(metadata["expected_delivery"]) do
      "#{from} – #{to}"
    else
      _ -> nil
    end
  end

  defp safe_time(value) when is_binary(value) and byte_size(value) <= 40 do
    if match?({:ok, _}, Date.from_iso8601(value)) or
         match?({:ok, _}, NaiveDateTime.from_iso8601(value)),
       do: Time.display(value)
  end

  defp safe_time(_), do: nil

  def request_receiver(scope, id, receiver, date, share_window \\ false) do
    with {:ok, member} <- Ecto.Type.cast(:id, receiver),
         true <- member != scope.user.id,
         {:ok, date} <- optional_day(date) do
      with_account(scope, fn ->
        with %Parcel{archived_at: nil, visibility: :private, user_id: owner} = p
             when owner == scope.user.id and p.status != "delivered" <- Tracking.get(scope, id),
             %User{} <- Repo.get_by(User, id: member, status: :active) do
          put(p, "receive", %{
            recipient_id: member,
            state: "open",
            due_on: date,
            receive_window: if(share_window, do: delivery_window(p.metadata))
          })
        else
          _ -> {:error, :unavailable}
        end
      end)
    else
      _ -> {:error, :invalid}
    end
  end

  def respond(scope, id, action) when action in ["home", "received"] do
    with_account(scope, fn ->
      case fetch(visible(scope), id) do
        %FollowUp{kind: "receive", recipient_id: who, state: state} = f
        when who == scope.user.id and state in ["open", "home"] ->
          Repo.update(change(f, state: action))

        _ ->
          {:error, :unavailable}
      end
    end)
  end

  def close(scope, id) do
    with_account(scope, fn ->
      case owned_entry(scope, id) do
        %FollowUp{kind: "refund"} = f -> Repo.update(change(f, state: "refunded", notified: true))
        %FollowUp{kind: kind} = f when kind in ["receive", "dispatch"] -> Repo.delete(f)
        _ -> {:error, :unavailable}
      end
    end)
  end

  def pickup_date(scope, id, date) do
    with {:ok, day} <- parse_day(date) do
      with_account(scope, fn ->
        with %Parcel{user_id: owner} = p when owner == scope.user.id <- Tracking.get(scope, id),
             true <- Parcel.ready_for_pickup?(p) do
          put(p, "pickup", %{
            due_on: day,
            recipient_id: p.pickup_by_id || p.user_id,
            title: p.name || p.tracking_number,
            manual: true
          })
        else
          _ -> {:error, :unavailable}
        end
      end)
    end
  end

  def returned(scope, id, number, handed_over, remind_on) do
    with {:ok, handover} <- optional_day(handed_over), {:ok, due} <- optional_day(remind_on) do
      with_account(scope, fn ->
        with %Parcel{return_of_id: nil} = original <- Tracking.get_owned(scope, id),
             {:ok, p} <-
               Tracking.create(scope, %{
                 "tracking_number" => number,
                 "name" =>
                   String.slice(
                     "Return · " <> (original.name || original.tracking_number),
                     0,
                     120
                   )
               }),
             {:ok, p} <-
               Repo.update(change(p, return_of_id: original.id, handed_over_on: handover)),
             {:ok, _} <-
               put(p, "refund", %{
                 title: original.name || original.tracking_number,
                 state: "in_transit",
                 due_on: due
               }) do
          {:ok, p}
        else
          _ -> {:error, :invalid}
        end
      end)
    end
  end

  def refund_date(scope, id, date) do
    with {:ok, day} <- parse_day(date) do
      with_account(scope, fn ->
        case owned_entry(scope, id) do
          %FollowUp{kind: "refund", state: state} = f when state != "refunded" ->
            reschedule(f, %{due_on: day})

          _ ->
            {:error, :unavailable}
        end
      end)
    end
  end

  def members(scope),
    do:
      Accounts.Household.members(scope)
      |> Enum.filter(&(&1.status == :active and &1.id != scope.user.id))
      |> Enum.map(&%{id: &1.id, name: &1.display_name || User.display_name(&1)})

  def perform(scope, action, attrs) when is_map(attrs) do
    case {action, attrs} do
      {"wait", %{"name" => name, "date" => date}} ->
        waiting(scope, name, date)

      {"attach", %{"id" => id, "number" => n}} ->
        attach(scope, id, n)

      {"receive", %{"id" => id, "member" => m}} ->
        request_receiver(scope, id, m, attrs["date"], attrs["window"] in ["true", "on", true])

      {"respond", %{"id" => id, "state" => s}} when s in ["home", "received"] ->
        respond(scope, id, s)

      {"close", %{"id" => id}} ->
        close(scope, id)

      {"pickup", %{"id" => id, "date" => date}} ->
        pickup_date(scope, id, date)

      {"return", %{"id" => id, "number" => n}} ->
        returned(scope, id, n, attrs["handover"], attrs["date"])

      {"refund", %{"id" => id, "date" => date}} ->
        refund_date(scope, id, date)

      {"handover", %{"id" => id, "date" => d}} ->
        with {:ok, date} <- parse_day(d) do
          with_account(scope, fn ->
            case Tracking.get_owned(scope, id) do
              %Parcel{return_of_id: original} = p when not is_nil(original) ->
                Repo.update(change(p, handed_over_on: date))

              _ ->
                {:error, :unavailable}
            end
          end)
        end

      _ ->
        {:error, :invalid}
    end
  end

  def returns(scope, id) do
    case Tracking.get_owned(scope, id) do
      nil ->
        []

      p ->
        Repo.all(
          from r in Parcel,
            where: r.user_id == ^scope.user.id and r.return_of_id == ^p.id,
            order_by: [desc: r.id]
        )
    end
  end

  def entries_for(scope, id),
    do: scope |> visible() |> where([f], f.parcel_id == ^id) |> Repo.all()

  defp owned_entry(scope, id),
    do: fetch(where(visible(scope), [f], f.owner_id == ^scope.user.id), id)

  defp fetch(query, id) do
    case Ecto.Type.cast(:id, id) do
      {:ok, value} when value in 1..9_223_372_036_854_775_807 -> Repo.get(query, value)
      _ -> nil
    end
  end

  defp optional_day(value) when value in [nil, ""], do: {:ok, nil}
  defp optional_day(value), do: parse_day(value)

  defp parse_day(value) when is_binary(value) and byte_size(value) == 10 do
    case Date.from_iso8601(value) do
      {:ok, date} -> {:ok, date}
      _ -> {:error, :invalid}
    end
  end

  defp parse_day(_), do: {:error, :invalid}

  def carrier_deadline(metadata) do
    Enum.find_value(~w(pickup_deadline collect_by pickup_until collection_deadline), fn key ->
      with value when is_binary(value) <- metadata[key],
           {:ok, date} <- parse_day(String.slice(value, 0, 10)),
           do: date,
           else: (_ -> nil)
    end)
  end

  def sync(id) do
    Repo.transact(
      fn ->
        with %Parcel{user_id: owner} <- Repo.get(Parcel, id),
             %User{status: :active} = u <- Repo.get(User, owner),
             %Parcel{} = p <- Tracking.get(Scope.for_user(u), id) do
          pickup = Repo.get_by(FollowUp, parcel_id: p.id, kind: "pickup")
          deadline = (pickup && pickup.manual && pickup.due_on) || carrier_deadline(p.metadata)

          cond do
            Parcel.ready_for_pickup?(p) && deadline ->
              put(p, "pickup", %{
                due_on: deadline,
                recipient_id: p.pickup_by_id || owner,
                title: p.name || p.tracking_number
              })

            pickup ->
              Repo.delete!(pickup)

            true ->
              :ok
          end

          if p.visibility != :private or p.archived_at do
            Repo.delete_all(
              from f in FollowUp, where: f.parcel_id == ^p.id and f.kind == "receive"
            )
          end

          case Repo.get_by(FollowUp, parcel_id: p.id, kind: "refund", state: "in_transit") do
            %FollowUp{} = f when p.status == "delivered" -> reschedule(f, %{state: "pending"})
            _ -> :ok
          end
        end

        {:ok, nil}
      end,
      mode: :immediate
    )
  end

  defp put(p, kind, attrs) do
    case Repo.get_by(FollowUp, parcel_id: p.id, kind: kind) do
      nil ->
        struct!(
          %FollowUp{parcel_id: p.id, owner_id: p.user_id, recipient_id: p.user_id, kind: kind},
          attrs
        )
        |> Repo.insert()

      f ->
        reschedule(f, attrs)
    end
  end

  defp reschedule(f, attrs) do
    case change(f, attrs) do
      %{changes: changes} when changes == %{} -> {:ok, f}
      changeset -> changeset |> change(notified: false, revision: f.revision + 1) |> Repo.update()
    end
  end

  def due?(%{kind: "receive", state: "open"}, _), do: true
  def due?(%{due_on: nil}, _), do: false
  def due?(%{kind: "dispatch", due_on: due}, day), do: Date.before?(due, day)
  def due?(%{kind: "pickup", due_on: due}, day), do: Date.diff(due, day) <= 1
  def due?(%{kind: "refund", state: "pending", due_on: due}, day), do: not Date.after?(due, day)
  def due?(_, _), do: false
end
