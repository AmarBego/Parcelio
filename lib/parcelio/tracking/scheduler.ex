defmodule Parcelio.Tracking.Scheduler do
  @moduledoc "Checks for due tracking work and dispatches committed push jobs."

  use GenServer
  require Logger

  alias Parcelio.{Maintenance, Notifications, Tracking}
  alias Parcelio.DeliveryIntelligence.Work
  alias Parcelio.Tracking.{Cooldown, Engine, Refresh, Schedule}

  @tick_ms 15_000
  @catalog_retry_ms 60_000
  @catalog_reload_ms 3_600_000

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  def wake_notifications do
    if Process.whereis(__MODULE__), do: send(__MODULE__, :notifications)
    :ok
  end

  def wake_assessments do
    if Process.whereis(__MODULE__), do: send(__MODULE__, :assessments)
    :ok
  end

  def request_maintenance(operation, args) do
    case Process.whereis(__MODULE__) do
      nil -> {:error, :maintenance_unavailable}
      pid -> GenServer.call(pid, {:maintenance, operation, args})
    end
  end

  @impl true
  def init(_) do
    Process.send_after(self(), :prune_auth_tokens, 60_000)
    send(self(), :catalog)
    Process.send_after(self(), :tick, @tick_ms)

    {:ok,
     %{
       tracking: nil,
       reminders: nil,
       push: nil,
       catalog: nil,
       assessment: nil,
       maintenance: nil,
       maintenance_retry_at: nil,
       ready?: false,
       push_pending?: false
     }}
  end

  @impl true
  def handle_call({:maintenance, operation, args}, _from, state) do
    cond do
      state.maintenance ->
        {:reply, {:error, :operation_in_progress}, state}

      not Maintenance.available?() ->
        {:reply, {:error, :maintenance_unavailable}, state}

      true ->
        {:reply, :ok, start_maintenance(state, operation, args)}
    end
  end

  @impl true
  def handle_info(:prune_auth_tokens, state) do
    if is_nil(state.maintenance), do: Parcelio.Accounts.prune_expired_sessions()
    Process.send_after(self(), :prune_auth_tokens, 60_000)
    {:noreply, state}
  end

  def handle_info(:tick, state) do
    Process.send_after(self(), :tick, @tick_ms)

    {:noreply,
     state
     |> start_task(:reminders, &Parcelio.Notifications.FollowUpAlerts.run/0)
     |> maybe_start_tracking()
     |> maybe_start_push()
     |> maybe_start_assessment()
     |> maybe_start_backup()}
  end

  def handle_info(:notifications, %{push: nil} = state), do: {:noreply, maybe_start_push(state)}
  def handle_info(:notifications, state), do: {:noreply, %{state | push_pending?: true}}

  def handle_info(:assessments, state), do: {:noreply, maybe_start_assessment(state)}

  def handle_info(:catalog, state), do: {:noreply, start_task(state, :catalog, &read_catalog/0)}

  def handle_info({ref, result}, state) when is_reference(ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish_task(state, ref, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    {:noreply, finish_task(state, ref, :error)}
  end

  defp read_catalog do
    now = Tracking.now()

    case Cooldown.retry_at() do
      %DateTime{} = date -> if DateTime.after?(date, now), do: :error, else: fetch_catalog()
      nil -> fetch_catalog()
    end
  end

  defp fetch_catalog do
    result = Engine.load_catalog()
    Cooldown.record(result, Tracking.now())
    result
  end

  defp maybe_start_tracking(%{ready?: false} = state), do: state

  defp maybe_start_tracking(state) do
    start_task(state, :tracking, fn ->
      case Refresh.claim_next() do
        {:ok, nil} -> :idle
        {:ok, parcel} -> Refresh.run(parcel)
        error -> error
      end
    end)
  end

  defp maybe_start_push(state) do
    if Notifications.enabled?(),
      do: start_task(state, :push, &Notifications.deliver_next/0),
      else: state
  end

  defp maybe_start_assessment(state), do: start_task(state, :assessment, &Work.run_next/0)

  defp maybe_start_backup(%{maintenance: nil} = state) do
    now = DateTime.utc_now(:second)

    if Maintenance.available?() and
         (is_nil(state.maintenance_retry_at) or
            DateTime.compare(state.maintenance_retry_at, now) != :gt) do
      start_task(state, :maintenance, fn ->
        if Maintenance.due?(now) do
          Phoenix.PubSub.broadcast(Parcelio.PubSub, "maintenance", {:maintenance, :started})
          Maintenance.run_worker("automatic")
        else
          :noop
        end
      end)
    else
      state
    end
  end

  defp maybe_start_backup(state), do: state

  defp start_maintenance(state, operation, args) do
    Phoenix.PubSub.broadcast(Parcelio.PubSub, "maintenance", {:maintenance, :started})
    start_task(state, :maintenance, fn -> Maintenance.run_worker(operation, args) end)
  end

  defp start_task(%{maintenance: running} = state, :reminders, _) when not is_nil(running),
    do: state

  defp start_task(state, key, fun) do
    if state[key] do
      state
    else
      task = Task.Supervisor.async_nolink(Parcelio.TaskSupervisor, fun)
      Map.put(state, key, task.ref)
    end
  end

  defp finish_task(%{catalog: ref} = state, ref, result) do
    initial? = not state.ready?

    if initial? or result == :ok do
      :ok = Schedule.recalculate()
    end

    Process.send_after(
      self(),
      :catalog,
      if(result == :ok, do: @catalog_reload_ms, else: @catalog_retry_ms)
    )

    state = %{state | catalog: nil, ready?: true}

    if initial?,
      do: state |> maybe_start_tracking() |> maybe_start_push() |> maybe_start_assessment(),
      else: state
  end

  defp finish_task(%{reminders: ref} = state, ref, _result), do: %{state | reminders: nil}

  defp finish_task(%{tracking: ref} = state, ref, _result), do: %{state | tracking: nil}

  defp finish_task(%{push: ref} = state, ref, result) do
    dispatch? = result == :delivered or state.push_pending?
    state = %{state | push: nil, push_pending?: false}
    if dispatch?, do: maybe_start_push(state), else: state
  end

  defp finish_task(%{assessment: ref} = state, ref, result) do
    state = %{state | assessment: nil}
    if result == :worked, do: maybe_start_assessment(state), else: state
  end

  defp finish_task(%{maintenance: ref} = state, ref, :noop), do: %{state | maintenance: nil}

  defp finish_task(%{maintenance: ref} = state, ref, result) do
    retry_at =
      if result != :ok do
        Logger.warning(
          "Parcelio maintenance did not complete. Check backup storage and maintenance status."
        )

        DateTime.add(DateTime.utc_now(:second), 1, :hour)
      end

    Phoenix.PubSub.broadcast(Parcelio.PubSub, "maintenance", {:maintenance, result})
    %{state | maintenance: nil, maintenance_retry_at: retry_at}
  end

  defp finish_task(state, _ref, _result), do: state
end
