defmodule ParcelioWeb.HouseholdRateLimit do
  use GenServer

  def start_link(_), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)
  def allow?(ip), do: GenServer.call(__MODULE__, {:allow, ip})

  @impl true
  def init(_) do
    {:ok, {nil, %{}}}
  end

  @impl true
  def handle_call({:allow, ip}, _from, {window, counters}) do
    now = System.monotonic_time(:second) |> Integer.floor_div(60)
    counters = if now == window, do: counters, else: %{}
    count = Map.get(counters, ip, 0)
    allowed = count < 30 and (count > 0 or map_size(counters) < 4096)
    counters = if allowed, do: Map.put(counters, ip, count + 1), else: counters
    {:reply, allowed, {now, counters}}
  end
end
