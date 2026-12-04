defmodule ParcelioWeb.AuthAdmission do
  @moduledoc "Bounds expensive authentication work before it enters the verifier or database."
  use GenServer
  import Plug.Conn

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  @impl true
  def init(opts) when is_list(opts) do
    Process.send_after(self(), :prune, 60_000)

    {:ok,
     %{
       counts: %{},
       denied: %{},
       slots: %{},
       scale: Keyword.get(opts, :scale, Application.get_env(:parcelio, :auth_rate_scale, 1))
     }}
  end

  def call(conn, _opts) do
    action =
      case conn do
        %{method: "POST", path_info: ["users", "log-in"], params: %{"confirm" => "household"}} ->
          :confirmation

        _ ->
          lane(conn.method, conn.path_info)
      end

    case action do
      nil ->
        conn

      lane ->
        account =
          case {lane, conn.params, conn.assigns[:current_scope]} do
            {:signin, %{"user" => %{"email" => email}}, _} -> email
            {_, _, %{user: %{email: email}}} -> email
            _ -> nil
          end

        case checkout(lane, conn.remote_ip, account) do
          {:ok, ref} ->
            register_before_send(conn, fn response ->
              release(ref)
              response
            end)

          :limited ->
            conn
            |> put_resp_header("retry-after", "60")
            |> send_resp(429, "Please try again later.")
            |> halt()
        end
    end
  end

  defp lane("POST", ["users", "log-in"]), do: :signin

  defp lane("POST", ["users", "update-password"]),
    do: :confirmation

  defp lane("POST", ["mobile", "authorize"]), do: :confirmation

  defp lane(method, ["auth", "oidc", "link"]) when method in ["POST", "DELETE"],
    do: :confirmation

  defp lane("POST", ["settings", "account", "single-sign-on"]), do: :confirmation
  defp lane("POST", ["household", "accept", _]), do: :recovery
  defp lane("POST", ["api", "v1", "session", "exchange"]), do: :exchange
  defp lane("POST", ["auth", "oidc"]), do: :provider
  defp lane("GET", ["auth", "oidc", "callback"]), do: :provider
  defp lane(_, _), do: nil

  def checkout(lane, ip, email, server \\ __MODULE__) do
    account =
      if is_binary(email) and byte_size(email) in 1..640,
        do: :crypto.hash(:sha256, email |> String.trim() |> String.downcase())

    GenServer.call(server, {:checkout, lane, ip, account})
  end

  def release(ref, server \\ __MODULE__), do: GenServer.call(server, {:release, ref})

  @impl true
  def handle_call({:checkout, lane, ip, account}, {pid, _}, state) do
    now = System.monotonic_time(:second)
    counters = Map.get(state.counts, lane, %{})
    windows = [{{:ip, ip}, 60, 40}]

    windows =
      if account,
        do: [
          {{:account, account}, 60, 25},
          {{ip, account}, 10, 5},
          {{ip, account}, 300, 20} | windows
        ],
        else: windows

    keys =
      for {key, seconds, limit} <- windows,
          do: {{key, seconds, Integer.floor_div(now, seconds)}, limit * state.scale, seconds}

    capacity = if lane in [:recovery, :confirmation], do: 1, else: 3

    if Enum.count(state.slots, fn {_, held} -> held == lane end) < capacity and
         Enum.all?(keys, fn {key, limit, _} ->
           Map.get(counters, key, 0) < limit and
             (Map.has_key?(counters, key) or map_size(counters) < 4096)
         end) do
      ref = Process.monitor(pid)

      counts =
        Enum.reduce(keys, counters, fn {key, _, _}, acc -> Map.update(acc, key, 1, &(&1 + 1)) end)

      {:reply, {:ok, ref},
       %{
         state
         | counts: Map.put(state.counts, lane, counts),
           slots: Map.put(state.slots, ref, lane)
       }}
    else
      {:reply, :limited, %{state | denied: Map.update(state.denied, lane, 1, &(&1 + 1))}}
    end
  end

  def handle_call({:release, ref}, _from, state) do
    Process.demonitor(ref, [:flush])
    {:reply, :ok, %{state | slots: Map.delete(state.slots, ref)}}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _, _}, state),
    do: {:noreply, %{state | slots: Map.delete(state.slots, ref)}}

  def handle_info(:prune, state) do
    now = System.monotonic_time(:second)

    counts =
      Map.new(state.counts, fn {lane, entries} ->
        {lane,
         Map.reject(entries, fn {{_, seconds, bucket}, _} ->
           bucket < Integer.floor_div(now, seconds)
         end)}
      end)

    Process.send_after(self(), :prune, 60_000)

    Enum.each(state.denied, fn {lane, count} ->
      Parcelio.SecurityEvents.record(lane, :throttled, nil, nil, count)
    end)

    {:noreply, %{state | counts: counts, denied: %{}}}
  end
end
