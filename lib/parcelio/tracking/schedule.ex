defmodule Parcelio.Tracking.Schedule do
  @moduledoc "Combines the polling policy with saved shipment state and engine limits."

  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]

  alias Parcelio.{Repo, Tracking}
  alias Parcelio.Accounts.{HouseholdState, User}
  alias Parcelio.Tracking.{Cooldown, Engine, Parcel, PollingPolicy, Time}

  def fixed_seconds, do: Application.get_env(:parcelio, :poll_seconds, 3_600)

  def automatic(parcel, mode, now) do
    state = %{
      archived_at: parcel.archived_at,
      stage: parcel.stage,
      status: parcel.status,
      zone: Time.destination_zone(parcel.metadata, Engine.carrier_zone(parcel.carrier)),
      estimate_from: parcel.metadata["expected_delivery_from"],
      estimate_to: parcel.metadata["expected_delivery"],
      stage_since:
        Time.instant(parcel.metadata["polling_stage_since"] || parcel.metadata["last_update"]) ||
          parcel.last_synced_at
    }

    desired = PollingPolicy.desired_interval(state, now, mode, fixed_seconds())
    cache_floor = Engine.success_floor_seconds(parcel.carrier, parcel.stage)

    last_hold =
      if parcel.refresh_after,
        do: DateTime.diff(parcel.refresh_after, parcel.last_synced_at, :second),
        else: 0

    effective = if desired, do: Enum.max([desired, cache_floor, last_hold])

    plan =
      PollingPolicy.next_check(effective, parcel.last_synced_at, available_at(parcel), parcel.id)

    [polling_interval_seconds: plan.interval, next_refresh_at: plan.next_at]
  end

  def available_at(parcel, carrier \\ nil) do
    carrier = carrier || parcel.carrier_override || parcel.carrier

    success_floor =
      if parcel.last_synced_at do
        seconds = Engine.success_floor_seconds(parcel.carrier, parcel.stage)
        DateTime.add(parcel.last_synced_at, seconds, :second)
      end

    parcel.refresh_after
    |> PollingPolicy.later(legacy_backoff_floor(parcel))
    |> PollingPolicy.later(success_floor)
    |> PollingPolicy.later(Cooldown.retry_at(carrier))
  end

  # Existing failure rows kept the backoff deadline only in next_refresh_at.
  defp legacy_backoff_floor(%{last_error: error, polling_interval_seconds: nil} = parcel)
       when is_binary(error),
       do: parcel.next_refresh_at

  defp legacy_backoff_floor(_parcel), do: nil

  def scheduled_at(%{next_refresh_at: nil}), do: nil

  def scheduled_at(parcel),
    do: PollingPolicy.later(parcel.next_refresh_at, available_at(parcel))

  def mode(user), do: Repo.get!(HouseholdState, 1).polling_mode || user.polling_mode

  def recalculate do
    now = Tracking.now()

    Repo.transact(
      fn ->
        mode = Repo.get!(HouseholdState, 1).polling_mode

        from(p in Parcel,
          join: user in assoc(p, :user),
          where: user.status == :active,
          where: is_nil(p.lease_until) or p.lease_until <= ^now,
          select: {p, coalesce(type(^mode, user.polling_mode), user.polling_mode)}
        )
        |> Repo.all()
        |> recalculate_rows(now)
      end,
      mode: :immediate
    )
    |> publish_schedules()
  end

  def set_mode(user_id, mode) do
    now = Tracking.now()

    result =
      Repo.transact(
        fn ->
          with %User{status: :active, role: :administrator} = user <- Repo.get(User, user_id),
               {:ok, _} <-
                 Repo.get!(HouseholdState, 1) |> change(polling_mode: mode) |> Repo.update(),
               {:ok, changes} <-
                 from(p in Parcel,
                   join: user in assoc(p, :user),
                   where: user.status == :active,
                   where: is_nil(p.lease_until) or p.lease_until <= ^now
                 )
                 |> Repo.all()
                 |> Enum.map(&{&1, mode})
                 |> recalculate_rows(now) do
            {:ok, {%{user | polling_mode: mode}, changes}}
          else
            %User{} -> {:error, :forbidden}
            nil -> {:error, :forbidden}
            {:error, _} = error -> error
          end
        end,
        mode: :immediate
      )

    case result do
      {:ok, {user, changes}} ->
        publish_schedules({:ok, changes})
        {:ok, user}

      error ->
        error
    end
  end

  defp recalculate_rows(rows, now) do
    updates =
      Enum.flat_map(rows, fn {parcel, mode} ->
        changeset = change(parcel, recalculate_attrs(parcel, mode, now))
        if map_size(changeset.changes) > 0, do: [Repo.update!(changeset)], else: []
      end)

    {:ok, updates}
  end

  defp recalculate_attrs(%{refresh_requested: true, archived_at: nil} = parcel, mode, now) do
    plan =
      if parcel.last_synced_at && !parcel.last_error, do: automatic(parcel, mode, now), else: []

    Keyword.put(plan, :next_refresh_at, scheduled_at(parcel))
  end

  defp recalculate_attrs(parcel, mode, now) do
    cond do
      PollingPolicy.terminal?(parcel) ->
        [next_refresh_at: nil, polling_interval_seconds: nil]

      parcel.last_error ->
        preserve_backoff(parcel)

      parcel.last_synced_at ->
        automatic(parcel, mode, now)

      true ->
        [
          next_refresh_at:
            PollingPolicy.later(parcel.next_refresh_at || now, available_at(parcel))
        ]
    end
  end

  defp preserve_backoff(%{next_refresh_at: nil}), do: []

  defp preserve_backoff(parcel) do
    [next_refresh_at: PollingPolicy.later(parcel.next_refresh_at, available_at(parcel))]
  end

  defp publish_schedules({:ok, updates}) do
    Enum.each(updates, &Tracking.broadcast/1)
    :ok
  end

  defp publish_schedules({:error, _} = error), do: error
end
