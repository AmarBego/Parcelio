defmodule ParcelioWeb.TrustedProxy.Peers do
  @moduledoc false
  use GenServer

  alias ParcelioWeb.TrustedProxy
  alias ParcelioWeb.TrustedProxy.DockerDNS

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  def addresses(table \\ __MODULE__) do
    :ets.lookup_element(table, :addresses, 2, [])
  rescue
    # Deny forwarding while the supervisor replaces the table owner.
    ArgumentError -> []
  end

  @impl true
  def init(opts) do
    entries = Keyword.fetch!(opts, :entries) |> String.split(",", trim: true)
    {ips, services} = Enum.reduce(entries, {[], []}, &parse_entry/2)
    table = Keyword.get(opts, :name, __MODULE__)
    :ets.new(table, [:named_table, :protected, read_concurrency: true])

    state = %{
      table: table,
      ips: ips,
      services: Enum.uniq(services),
      resolve: Keyword.get(opts, :resolve, &DockerDNS.addresses/1)
    }

    refresh(state)
    {:ok, state}
  end

  @impl true
  def handle_info(:refresh, state) do
    refresh(state)
    {:noreply, state}
  end

  defp parse_entry(text, {ips, services}) do
    value = String.trim(text)

    case TrustedProxy.address(value) do
      {:ok, ip} ->
        {[ip | ips], services}

      _ ->
        unless Regex.match?(~r/\A(?=[a-z0-9_-]*[a-z])[a-z0-9][a-z0-9_-]{0,62}\z/i, value) do
          raise ArgumentError,
                "PARCELIO_TRUSTED_PROXIES accepts IP addresses or Docker service names"
        end

        {ips, [String.downcase(value) | services]}
    end
  end

  defp refresh(%{table: table, ips: ips, services: []}) do
    :ets.insert(table, {:addresses, ips})
  end

  defp refresh(state) do
    addresses = state.resolve.(state.services)
    :ets.insert(state.table, {:addresses, Enum.uniq(state.ips ++ addresses)})
    Process.send_after(self(), :refresh, :timer.seconds(5))
  end
end
