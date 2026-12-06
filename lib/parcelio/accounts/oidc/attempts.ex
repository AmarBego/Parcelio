defmodule Parcelio.Accounts.OIDC.Attempts do
  @moduledoc "Single-use OIDC attempts bound to the browser that started them."
  use GenServer
  @ttl 600
  @capacity 4096
  @source_limit 16
  @source_reserve 4

  def start_link(opts) do
    opts = if is_list(opts), do: opts, else: []
    name = Keyword.get(opts, :name, __MODULE__)
    gen_opts = if name, do: [name: name], else: []
    GenServer.start_link(__MODULE__, opts, gen_opts)
  end

  def put(browser, source, attempt, server \\ __MODULE__),
    do: GenServer.call(server, {:put, browser, source_bucket(source), attempt})

  def take(browser, state, server \\ __MODULE__)

  def take(browser, state, server)
      when is_binary(browser) and is_binary(state) and byte_size(state) == 43,
      do: GenServer.call(server, {:take, browser, state})

  def take(_, _, _), do: nil

  @impl true
  def init(opts) do
    Process.send_after(self(), :expire, 60_000)

    {:ok,
     %{
       entries: %{},
       capacity: Keyword.get(opts, :capacity, @capacity),
       source_limit: Keyword.get(opts, :source_limit, @source_limit),
       source_reserve: Keyword.get(opts, :source_reserve, @source_reserve)
     }}
  end

  @impl true
  def handle_info(:expire, state) do
    now = System.monotonic_time(:second)
    Process.send_after(self(), :expire, 60_000)

    entries =
      Map.reject(state.entries, fn {_, {_, _, deadline, _}} -> deadline <= now end)

    {:noreply, %{state | entries: entries}}
  end

  @impl true
  def handle_call({:put, browser, source, attempt}, _, state) do
    now = System.monotonic_time(:second)
    entries = Map.reject(state.entries, fn {_, {_, _, deadline, _}} -> deadline <= now end)
    owned = for {key, {^browser, _, deadline, _}} <- entries, do: {deadline, key}

    entries =
      if length(owned) >= 4, do: Map.delete(entries, elem(Enum.min(owned), 1)), else: entries

    source_count = Enum.count(entries, fn {_, {_, owner, _, _}} -> owner == source end)

    if source_count < state.source_limit do
      entries = reserve_capacity(entries, state.capacity, state.source_reserve)

      if map_size(entries) < state.capacity do
        entry = {browser, source, now + @ttl, attempt}
        {:reply, :ok, %{state | entries: Map.put(entries, attempt.state, entry)}}
      else
        {:reply, :full, %{state | entries: entries}}
      end
    else
      {:reply, :full, %{state | entries: entries}}
    end
  end

  def handle_call({:take, browser, key}, _, state) do
    case state.entries[key] do
      {^browser, _, deadline, attempt} ->
        result = if System.monotonic_time(:second) < deadline, do: attempt
        {:reply, result, %{state | entries: Map.delete(state.entries, key)}}

      _ ->
        {:reply, nil, state}
    end
  end

  defp reserve_capacity(entries, capacity, _reserve) when map_size(entries) < capacity,
    do: entries

  defp reserve_capacity(entries, _capacity, reserve) do
    counts = Enum.frequencies_by(entries, fn {_, {_, source, _, _}} -> source end)

    case Enum.max_by(counts, fn {_source, count} -> count end, fn -> nil end) do
      {source, count} when count > reserve ->
        {_deadline, key} =
          entries
          |> Enum.flat_map(fn
            {key, {_, ^source, deadline, _}} -> [{deadline, key}]
            _ -> []
          end)
          |> Enum.min()

        Map.delete(entries, key)

      _ ->
        entries
    end
  end

  defp source_bucket({a, b, c, d}), do: {:ipv4, a, b, c, d}
  defp source_bucket({a, b, c, d, _, _, _, _}), do: {:ipv6_64, a, b, c, d}
  defp source_bucket(source), do: source
end
