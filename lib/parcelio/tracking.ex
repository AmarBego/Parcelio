defmodule Parcelio.Tracking do
  @moduledoc "Account-scoped parcel access and refresh scheduling."

  import Ecto.Query
  import Ecto.Changeset, only: [change: 2, changed?: 2, add_error: 3]
  alias Parcelio.Accounts.{Scope, User}
  alias Parcelio.{Accounts, Notifications, Repo}
  alias Parcelio.DeliveryIntelligence.Job
  alias Parcelio.Tracking.{Engine, Event, Follow, Parcel, PollingPolicy, Schedule, Snapshot, Time}

  def subscribe(%Scope{user: user}), do: Phoenix.PubSub.subscribe(Parcelio.PubSub, topic(user.id))

  def broadcast(%Parcel{leg_of_id: parent}) when not is_nil(parent) do
    if root = Repo.get(Parcel, parent), do: broadcast(root)
    :ok
  end

  def broadcast(%Parcel{} = parcel) do
    Parcelio.Tracking.FollowUps.sync(parcel.id)
    Phoenix.PubSub.broadcast(Parcelio.PubSub, topic(parcel.user_id), {:parcel_changed, parcel.id})

    if Repo.exists?(from p in Parcel, where: p.id == ^parcel.id and p.visibility == :household) do
      refresh_household_views(parcel.user_id)
    end

    :ok
  end

  def refresh_household_views(excluded_id \\ nil) do
    for id <- Repo.all(from u in User, where: u.status == :active, select: u.id),
        id != excluded_id do
      Phoenix.PubSub.broadcast(Parcelio.PubSub, topic(id), :household_parcels_changed)
    end

    :ok
  end

  defp topic(user_id), do: "parcels:#{user_id}"

  defmacrop final_status(p) do
    quote do
      fragment(
        "coalesce((select l.status from parcels l where l.leg_of_id = ? and l.user_id = ? and l.status is not null order by l.id desc limit 1), ?)",
        unquote(p).id,
        unquote(p).user_id,
        unquote(p).status
      )
    end
  end

  def list(scope, section, search \\ "", filters \\ %{}) do
    scope
    |> visible(filters["scope"])
    |> section_query(section)
    |> search_query(search)
    |> filter_query(filters)
    |> order_by([p], desc: p.inserted_at, desc: p.id)
    |> Repo.all()
    |> decorate_orders(scope)
    |> apply_last_mile()
  end

  defp decorate_orders(parcels, scope) do
    groups = parcels |> Enum.map(& &1.order_group) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    totals =
      if groups == [],
        do: %{},
        else:
          scope
          |> visible("all")
          |> where([p], p.order_group in ^groups)
          |> group_by([p], p.order_group)
          |> select(
            [p],
            {p.order_group,
             {count(p.id),
              count(
                fragment(
                  "CASE WHEN ? = 'delivered' AND ? IS NULL THEN 1 END",
                  final_status(p),
                  p.missing_since
                )
              )}}
          )
          |> Repo.all()
          |> Map.new()

    Enum.map(parcels, fn p ->
      case totals[p.order_group] do
        {total, delivered} -> %{p | order_progress: "#{delivered} of #{total} delivered"}
        nil -> p
      end
    end)
  end

  def counts(scope, selection \\ "all") do
    scope
    |> visible(selection)
    |> group_by([p], [
      fragment("? IS NOT NULL", p.archived_at),
      fragment("? = 'delivered' AND ? IS NULL", final_status(p), p.missing_since)
    ])
    |> select(
      [p],
      {not is_nil(p.archived_at), final_status(p) == "delivered" and is_nil(p.missing_since),
       count(p.id)}
    )
    |> Repo.all()
    |> Enum.reduce(%{active: 0, delivered: 0, archived: 0}, fn
      {true, _, count}, acc -> Map.update!(acc, :archived, &(&1 + count))
      {_, true, count}, acc -> Map.update!(acc, :delivered, &(&1 + count))
      {_, _, count}, acc -> Map.update!(acc, :active, &(&1 + count))
    end)
  end

  def recent_deliveries(scope, now) do
    today = now |> Time.localize() |> DateTime.to_date()
    first_day = Date.add(today, -6)

    start =
      first_day
      |> NaiveDateTime.new!(~T[00:00:00])
      |> Time.at_local_time(Time.display_zone())
      |> DateTime.shift_zone!("Etc/UTC")

    counts =
      scope
      |> visible("all")
      |> where([p], p.delivered_at >= ^start and p.delivered_at <= ^now)
      |> select([p], p.delivered_at)
      |> Repo.all()
      |> Enum.frequencies_by(&(&1 |> Time.localize() |> DateTime.to_date()))

    Enum.map(Date.range(first_day, today), &{&1, Map.get(counts, &1, 0)})
  end

  def carriers(scope, section, selection \\ "all") do
    scope
    |> visible(selection)
    |> section_query(section)
    |> where([p], not is_nil(p.carrier) or not is_nil(p.carrier_override))
    |> select([p], coalesce(p.carrier_override, p.carrier))
    |> distinct(true)
    |> Repo.all()
    |> Enum.map(&{Engine.carrier_name(&1), &1})
    |> Enum.sort_by(&elem(&1, 0))
  end

  def get(scope, id) do
    owner_names = from u in User, select: struct(u, [:id, :display_name, :email])

    case get_by_id(preload(visible(scope, "all"), user: ^owner_names), id) do
      nil -> nil
      parcel -> [parcel] |> decorate_orders(scope) |> apply_last_mile() |> hd()
    end
  end

  def match_numbers(scope, numbers) when is_list(numbers) and length(numbers) <= 6 do
    keys =
      for number <- numbers,
          is_binary(number),
          byte_size(number) in 4..100,
          do: number |> String.upcase() |> String.replace(~r/[^A-Z0-9]/, "")

    linked =
      from l in Parcel,
        where: l.tracking_key in ^keys and not is_nil(l.leg_of_id),
        select: l.leg_of_id

    scope
    |> visible("all")
    |> where([p], p.tracking_key in ^keys or p.id in subquery(linked))
    |> order_by([p], desc: p.id)
    |> Repo.all()
    |> decorate_orders(scope)
    |> apply_last_mile()
  end

  def get_owned(scope, id), do: get_by_id(owned(scope), id)

  defp get_by_id(query, id) do
    case Ecto.Type.cast(:id, id) do
      {:ok, id} when is_integer(id) and id in 1..9_223_372_036_854_775_807 -> Repo.get(query, id)
      _ -> nil
    end
  end

  def legs(scope, id) do
    case get_owned_or_visible(scope, id) do
      nil ->
        []

      parent ->
        Repo.all(
          from l in Parcel,
            where: l.leg_of_id == ^parent.id and l.user_id == ^parent.user_id,
            order_by: l.id
        )
    end
  end

  defp get_owned_or_visible(scope, id), do: get_by_id(visible(scope, "all"), id)

  defp apply_last_mile([]), do: []

  defp apply_last_mile(parcels) do
    ids = Enum.map(parcels, & &1.id)

    legs =
      Repo.all(
        from l in Parcel, where: l.leg_of_id in ^ids and not is_nil(l.status), order_by: l.id
      )
      |> Map.new(&{{&1.leg_of_id, &1.user_id}, &1})

    Enum.map(parcels, fn p ->
      case legs[{p.id, p.user_id}] do
        nil ->
          p

        l ->
          %{
            p
            | stage: l.stage,
              status: l.status,
              status_text: l.status_text,
              delivered_at: l.delivered_at,
              last_synced_at:
                Enum.max(
                  Enum.reject([p.last_synced_at, l.last_synced_at], &is_nil/1),
                  DateTime,
                  fn -> nil end
                ),
              metadata:
                Map.merge(
                  Map.drop(
                    p.metadata,
                    ~w(pickup_point pickup_code pickup_deadline pickup_until collect_by collection_deadline)
                  ),
                  l.metadata
                )
          }
      end
    end)
  end

  def events(scope, id) do
    Repo.all(
      from e in Event,
        join: source in Parcel,
        on: source.id == e.parcel_id,
        join: root in subquery(visible(scope, "all")),
        on:
          root.id == ^id and source.user_id == root.user_id and
            (source.id == root.id or source.leg_of_id == root.id),
        select_merge: %{
          source_carrier:
            fragment(
              "coalesce(?, ?, ?, ?)",
              source.carrier_name,
              source.carrier_override,
              source.carrier,
              source.tracking_number
            )
        },
        order_by: [desc_nulls_last: e.sort_time, desc: e.tie_order, desc: e.id]
    )
  end

  def pickup_details(%Scope{user: user} = scope, parcel) do
    query =
      from p in visible(scope, "all"),
        where: p.id == ^parcel.id,
        left_join: collector in assoc(p, :pickup_by),
        select: {p, struct(collector, [:id, :display_name, :email])}

    with true <- Parcel.ready_for_pickup?(parcel),
         {current, collector} <- Repo.one(query),
         [current] <- apply_last_mile([current]),
         true <- Parcel.ready_for_pickup?(current) do
      %{
        deadline:
          Repo.one(
            from f in Parcelio.Tracking.FollowUp,
              where: f.parcel_id == ^current.id and f.kind == "pickup",
              select: f.due_on
          ) || Parcelio.Tracking.FollowUps.carrier_deadline(current.metadata),
        point: pickup_text(current.metadata["pickup_point"]),
        code: pickup_text(current.metadata["pickup_code"]),
        shared: current.visibility == :household,
        claimed_by: collector && User.display_name(collector),
        claimed_by_me: current.pickup_by_id == user.id
      }
    else
      _ -> nil
    end
  end

  defp pickup_text(value) when is_binary(value),
    do: if(String.trim(value) != "", do: String.trim(value))

  defp pickup_text(value) when is_integer(value), do: Integer.to_string(value)
  defp pickup_text(_), do: nil

  def set_pickup_claim(%Scope{user: user} = scope, id, claim?) when is_boolean(claim?) do
    Repo.transact(
      fn ->
        with %Parcel{} = parcel <- get(scope, id) do
          cond do
            parcel.visibility != :household or not Parcel.ready_for_pickup?(parcel) ->
              {:error, :pickup_unavailable}

            parcel.pickup_by_id not in [nil, user.id] ->
              {:error, :pickup_taken}

            true ->
              parcel |> change(pickup_by_id: if(claim?, do: user.id)) |> Repo.update()
          end
        else
          nil -> {:error, :not_found}
        end
      end,
      mode: :immediate
    )
    |> publish_change()
  end

  def report_missing(scope, id, missing?) when is_boolean(missing?) do
    Repo.transact(
      fn ->
        case get(scope, id) do
          %Parcel{status: "delivered", archived_at: nil} = p ->
            p
            |> change(missing_since: if(missing?, do: p.missing_since || now()))
            |> Repo.update()

          _ ->
            {:error, :unavailable}
        end
      end,
      mode: :immediate
    )
    |> publish_change()
  end

  def estimates(scope, id) do
    Repo.all(
      from s in Snapshot,
        where: s.parcel_id == ^id and s.parcel_id in subquery(visible_ids(scope)),
        where: s.successful and s.estimate_changed,
        order_by: [desc: s.id],
        select: %{id: s.id, estimate: s.estimate, inserted_at: s.inserted_at}
    )
  end

  def change_parcel(parcel \\ %Parcel{}, attrs \\ %{}), do: Parcel.changeset(parcel, attrs)

  def create(_scope, %{"same_as" => parent, "extra_numbers" => extra})
      when is_binary(parent) and parent != "" and extra not in [nil, "", []] do
    {:error,
     %Parcel{}
     |> change([])
     |> add_error(:tracking_number, "choose one carrier handoff or several boxes")}
  end

  def create(scope, %{"same_as" => number} = attrs) when is_binary(number) and number != "" do
    key = number |> String.upcase() |> String.replace(~r/[^A-Z0-9]/, "")

    Repo.transact(
      fn ->
        case Repo.one(where(owned(scope), [p], p.tracking_key == ^key and is_nil(p.archived_at))) do
          nil ->
            {:error,
             %Parcel{}
             |> change([])
             |> add_error(
               :tracking_number,
               "enter the original tracking number of one of your active parcels"
             )}

          parent ->
            %Parcel{user_id: scope.user.id, leg_of_id: parent.id, next_refresh_at: now()}
            |> change_parcel(Map.take(attrs, ["tracking_number", "carrier_override"]))
            |> Repo.insert()
            |> case do
              {:ok, _leg} -> {:ok, parent}
              error -> error
            end
        end
      end,
      mode: :immediate
    )
    |> publish_change()
  end

  def create(scope, %{"extra_numbers" => extra} = attrs) when extra not in ["", [], nil] do
    numbers = if is_binary(extra), do: String.split(extra, ~r/[\r\n,]+/, trim: true), else: extra

    if is_list(numbers) and length(numbers) in 1..19 and
         Enum.all?(numbers, &(is_binary(&1) and byte_size(&1) <= 100)) do
      group = Ecto.UUID.generate()
      attrs = Map.delete(attrs, "extra_numbers")

      Repo.transact(
        fn ->
          if Accounts.active_user(scope) do
            Enum.reduce_while([attrs["tracking_number"] | numbers], {:ok, []}, fn number,
                                                                                  {:ok, rows} ->
              result =
                %Parcel{user_id: scope.user.id, order_group: group, next_refresh_at: now()}
                |> change_parcel(Map.put(attrs, "tracking_number", number))
                |> Repo.insert()

              case result do
                {:ok, row} -> {:cont, {:ok, [row | rows]}}
                error -> {:halt, error}
              end
            end)
          else
            {:error, :not_found}
          end
        end,
        mode: :immediate
      )
      |> case do
        {:ok, rows} ->
          Enum.each(rows, &broadcast/1)
          {:ok, List.last(rows)}

        error ->
          error
      end
    else
      {:error,
       %Parcel{}
       |> change([])
       |> add_error(:tracking_number, "use up to 20 tracking numbers per order")}
    end
  end

  def create(%Scope{user: user} = scope, attrs) do
    Repo.transact(
      fn ->
        if Accounts.active_user(scope) do
          %Parcel{user_id: user.id, next_refresh_at: now()}
          |> change_parcel(attrs)
          |> Repo.insert()
        else
          {:error, :not_found}
        end
      end,
      mode: :immediate
    )
    |> publish_change()
  end

  def update(scope, id, attrs) do
    within_parcel(scope, id, fn parcel ->
      changeset = change_parcel(parcel, attrs)

      changeset =
        if Ecto.Changeset.get_field(changeset, :visibility) == :private,
          do: change(changeset, pickup_by_id: nil),
          else: changeset

      changed_input =
        Enum.any?([:carrier_override, :postcode, :phone_digits], &changed?(changeset, &1))

      cond do
        changed_input and refreshing?(parcel) ->
          {:error,
           add_error(
             changeset,
             :carrier_override,
             "can be edited after the current refresh finishes"
           )}

        changed_input ->
          changeset
          |> change(
            next_refresh_at: if(is_nil(parcel.archived_at), do: due_at(parcel)),
            refresh_requested: is_nil(parcel.archived_at),
            carrier_candidates: %{}
          )
          |> Repo.update()

        true ->
          Repo.update(changeset)
      end
    end)
  end

  def schedule_refresh(scope, id) do
    within_parcel(scope, id, fn parcel ->
      if parcel.archived_at do
        {:error, :archived}
      else
        for leg <- legs(scope, parcel.id), not refreshing?(leg) do
          leg |> change(next_refresh_at: due_at(leg), refresh_requested: true) |> Repo.update!()
        end

        if refreshing?(parcel),
          do: {:ok, parcel},
          else:
            parcel
            |> change(next_refresh_at: due_at(parcel), refresh_requested: true)
            |> Repo.update()
      end
    end)
  end

  def archive(scope, id, archive?) do
    within_parcel(scope, id, fn parcel ->
      archived_at = if archive?, do: now()
      mode = Schedule.mode(Repo.get!(User, parcel.user_id))
      Enum.each(legs(scope, parcel.id), &Repo.update!(archive_changes(&1, archived_at, mode)))
      Repo.update(archive_changes(parcel, archived_at, mode))
    end)
    |> tap(fn
      {:ok, parcel} -> Parcelio.DeliveryIntelligence.tracking_changed(parcel)
      _ -> :ok
    end)
  end

  defp archive_changes(parcel, archived_at, mode) do
    restored = %{parcel | archived_at: archived_at}

    schedule =
      cond do
        archived_at || PollingPolicy.terminal?(restored) ->
          [next_refresh_at: nil, polling_interval_seconds: nil]

        restored.last_synced_at && !restored.last_error ->
          Schedule.automatic(restored, mode, now())

        true ->
          [next_refresh_at: due_at(restored), polling_interval_seconds: nil]
      end

    change(
      parcel,
      [archived_at: archived_at, refresh_requested: false, pickup_by_id: nil] ++ schedule
    )
  end

  def set_polling_mode(%Scope{} = scope, mode) when mode in ["adaptive", "fixed"] do
    case Accounts.active_user(scope) do
      %User{id: id, role: :administrator} -> Schedule.set_mode(id, String.to_existing_atom(mode))
      _ -> {:error, :forbidden}
    end
  end

  def set_polling_mode(%Scope{}, _mode), do: {:error, :invalid_mode}

  def delete(scope, id), do: within_parcel(scope, id, &Repo.delete/1, deleted?: true)

  def follow(%Scope{user: user} = scope, id, following?) do
    Repo.transact(
      fn ->
        case get(scope, id) do
          %Parcel{visibility: :household, user_id: owner, id: id} when owner != user.id ->
            if following? do
              Repo.insert(%Follow{parcel_id: id, user_id: user.id}, on_conflict: :nothing)
            else
              Repo.delete_all(
                from f in Follow, where: f.user_id == ^user.id and f.parcel_id == ^id
              )

              Notifications.cancel_pending(id, user.id)
              {:ok, nil}
            end

          _ ->
            {:error, :not_found}
        end
      end,
      mode: :immediate
    )
  end

  def following(%Scope{user: user}, %Parcel{visibility: :household, user_id: owner, id: id})
      when owner != user.id do
    Repo.one(
      from f in Follow,
        join: u in assoc(f, :user),
        join: p in assoc(f, :parcel),
        where:
          f.parcel_id == ^id and f.user_id == ^user.id and u.status == :active and
            p.visibility == :household
    )
  end

  def following(_, _), do: nil

  def save_follow_preferences(%Scope{user: user} = scope, id, attrs) do
    Repo.transact(
      fn ->
        with %Parcel{visibility: :household, user_id: owner} = parcel when owner != user.id <-
               get(scope, id),
             %Follow{} = follow <- following(scope, parcel) do
          follow |> change(preferences: attrs) |> Repo.update()
        else
          _ -> {:error, :not_found}
        end
      end,
      mode: :immediate
    )
  end

  def pause_account(user_id) do
    Repo.update_all(from(p in Parcel, where: p.pickup_by_id == ^user_id),
      set: [pickup_by_id: nil]
    )

    parcels = from p in Parcel, where: p.user_id == ^user_id
    ids = select(parcels, [p], p.id)
    Repo.update_all(parcels, set: [lease_token: nil, lease_until: nil])

    Repo.update_all(from(j in Job, where: j.parcel_id in subquery(ids)),
      set: [lease_token: nil, lease_until: nil]
    )

    Notifications.cancel_account_pending(user_id)
  end

  def prepare_account_removal(_user_id, transfer_to) when transfer_to in [nil, ""], do: :ok

  def prepare_account_removal(user_id, transfer_to) do
    with {:ok, recipient_id} <- Ecto.Type.cast(:id, transfer_to),
         %User{status: :active} <- Repo.get(User, recipient_id) do
      shared_ids =
        from p in Parcel,
          where: p.user_id == ^user_id and p.visibility == :household,
          select: p.id

      transferring =
        from p in Parcel,
          where:
            p.user_id == ^user_id and
              (p.visibility == :household or p.leg_of_id in subquery(shared_ids))

      recipient_keys = from p in Parcel, where: p.user_id == ^recipient_id, select: p.tracking_key

      if Repo.exists?(where(transferring, [p], p.tracking_key in subquery(recipient_keys))) do
        {:error, :duplicate_tracking}
      else
        ids = select(transferring, [p], p.id)
        Repo.delete_all(from j in Job, where: j.parcel_id in subquery(ids))

        Repo.delete_all(
          from f in Follow, where: f.user_id == ^recipient_id and f.parcel_id in subquery(ids)
        )

        Repo.update_all(transferring,
          set: [
            user_id: recipient_id,
            notification_preferences: %{},
            postcode: nil,
            phone_digits: nil,
            lease_token: nil,
            lease_until: nil
          ]
        )

        :ok
      end
    else
      _ -> {:error, :not_found}
    end
  end

  def update_notification_preferences(scope, id, attrs) do
    within_parcel(scope, id, fn parcel ->
      parcel |> change(notification_preferences: attrs) |> Repo.update()
    end)
  end

  defp within_parcel(scope, id, fun, opts \\ []) do
    result =
      Repo.transact(
        fn ->
          with %Parcel{} = current <- get_owned(scope, id),
               {:ok, parcel} <- fun.(current) do
            revoked? =
              current.visibility == :household and
                (parcel.visibility == :private or opts[:deleted?] == true)

            if revoked? and parcel.visibility == :private do
              Repo.delete_all(from f in Follow, where: f.parcel_id == ^parcel.id)
              Notifications.cancel_follower_pending(parcel)
            end

            {:ok, {parcel, revoked?}}
          else
            {:error, _} = error -> error
            _ -> {:error, :not_found}
          end
        end,
        mode: :immediate
      )

    case result do
      {:ok, {parcel, revoked?}} ->
        if revoked?, do: refresh_household_views(parcel.user_id)
        publish_change({:ok, parcel})

      error ->
        error
    end
  end

  defp publish_change({:ok, parcel} = result) do
    broadcast(parcel)
    result
  end

  defp publish_change(result), do: result

  def now, do: DateTime.utc_now(:second)

  def refreshing?(%Parcel{lease_until: nil}), do: false
  def refreshing?(%Parcel{lease_until: expires}), do: DateTime.after?(expires, now())

  defp due_at(parcel), do: PollingPolicy.later(Schedule.available_at(parcel), now())

  defp owned(%Scope{user: user}), do: where(active_viewer(user.id), [p], p.user_id == ^user.id)

  defp owned(_), do: from(p in Parcel, where: false)

  defp visible(scope, "mine"), do: owned(scope)

  defp visible(%Scope{user: user}, "household"),
    do: where(active_viewer(user.id), [p], p.visibility == :household)

  defp visible(%Scope{user: user}, _),
    do: where(active_viewer(user.id), [p], p.user_id == ^user.id or p.visibility == :household)

  defp visible(_, _), do: from(p in Parcel, where: false)

  defp visible_ids(scope), do: select(visible(scope, "all"), [p], p.id)

  defp active_viewer(id) do
    from p in Parcel,
      join: u in User,
      on: u.id == ^id and u.status == :active,
      where: is_nil(p.leg_of_id)
  end

  defp section_query(query, :active) do
    where(
      query,
      [p],
      is_nil(p.archived_at) and
        (is_nil(final_status(p)) or final_status(p) != "delivered" or not is_nil(p.missing_since))
    )
  end

  defp section_query(query, :delivered),
    do:
      where(
        query,
        [p],
        is_nil(p.archived_at) and final_status(p) == "delivered" and is_nil(p.missing_since)
      )

  defp section_query(query, :archived), do: where(query, [p], not is_nil(p.archived_at))

  defp search_query(query, search) do
    case search |> String.trim() |> String.slice(0, 200) do
      "" ->
        query

      term ->
        needle =
          term |> String.downcase() |> String.replace(~r/[\\%_]/, fn char -> "\\" <> char end)

        pattern = "%" <> needle <> "%"

        normalized = term |> String.upcase() |> String.replace(~r/[^A-Z0-9]/, "")

        number_pattern =
          if String.length(normalized) >= 4 and Regex.match?(~r/\d/, normalized),
            do: "%" <> normalized <> "%"

        where(
          query,
          [p],
          fragment("lower(?) LIKE ? ESCAPE '\\'", p.name, ^pattern) or
            fragment("lower(?) LIKE ? ESCAPE '\\'", p.merchant, ^pattern) or
            fragment("lower(?) LIKE ? ESCAPE '\\'", p.tracking_number, ^pattern) or
            fragment("lower(?) LIKE ? ESCAPE '\\'", p.notes, ^pattern) or
            fragment("lower(?) LIKE ? ESCAPE '\\'", p.tags, ^pattern) or
            fragment("lower(?) LIKE ? ESCAPE '\\'", p.carrier_name, ^pattern) or
            fragment(
              "(? IS NOT NULL AND ? LIKE ?)",
              type(^number_pattern, :string),
              p.tracking_key,
              type(^number_pattern, :string)
            )
        )
    end
  end

  defp filter_query(query, filters) do
    query
    |> maybe_filter(:carrier, filters["carrier"])
    |> maybe_filter(:stage, filters["stage"])
  end

  defp maybe_filter(query, _, value) when value in [nil, ""], do: query

  defp maybe_filter(query, :carrier, value),
    do: where(query, [p], coalesce(p.carrier_override, p.carrier) == ^value)

  defp maybe_filter(query, :stage, value),
    do: where(query, [p], coalesce(coalesce(p.stage, p.status), "unknown") == ^value)
end
