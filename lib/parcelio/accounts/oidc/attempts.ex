defmodule Parcelio.Accounts.OIDC.Attempts do
  @moduledoc "Single-use OIDC attempts bound to the browser that started them."
  use GenServer
  @ttl 600

  def start_link(_), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)
  def put(browser, attempt), do: GenServer.call(__MODULE__, {:put, browser, attempt})

  def take(browser, state)
      when is_binary(browser) and is_binary(state) and byte_size(state) == 43,
      do: GenServer.call(__MODULE__, {:take, browser, state})

  def take(_, _), do: nil

  @impl true
  def init(state) do
    Process.send_after(self(), :expire, 60_000)
    {:ok, state}
  end

  @impl true
  def handle_info(:expire, entries) do
    now = System.monotonic_time(:second)
    Process.send_after(self(), :expire, 60_000)
    {:noreply, Map.reject(entries, fn {_, {_, deadline, _}} -> deadline <= now end)}
  end

  @impl true
  def handle_call({:put, browser, attempt}, _, entries) do
    now = System.monotonic_time(:second)
    entries = Map.reject(entries, fn {_, {_, deadline, _}} -> deadline <= now end)
    owned = for {state, {^browser, deadline, _}} <- entries, do: {deadline, state}

    entries =
      if length(owned) >= 4, do: Map.delete(entries, elem(Enum.min(owned), 1)), else: entries

    if map_size(entries) < 1024 do
      {:reply, :ok, Map.put(entries, attempt.state, {browser, now + @ttl, attempt})}
    else
      {:reply, :full, entries}
    end
  end

  def handle_call({:take, browser, state}, _, entries) do
    case entries[state] do
      {^browser, deadline, attempt} ->
        result = if System.monotonic_time(:second) < deadline, do: attempt
        {:reply, result, Map.delete(entries, state)}

      _ ->
        {:reply, nil, entries}
    end
  end
end
