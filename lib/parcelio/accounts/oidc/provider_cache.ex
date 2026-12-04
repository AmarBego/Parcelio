defmodule Parcelio.Accounts.OIDC.ProviderCache do
  @moduledoc "Caches the single configured issuer and coalesces discovery and signing-key refreshes."
  use Agent

  def start_link(_), do: Agent.start_link(fn -> nil end, name: __MODULE__)

  def fetch(key, loader, refresh \\ false) do
    case cached(key, refresh) do
      {:hit, result} ->
        result

      :miss ->
        # The HTTP work stays in the request process. Only one loader can publish at a time.
        :global.trans(
          {__MODULE__, self()},
          fn ->
            case cached(key, refresh) do
              {:hit, result} -> result
              :miss -> load(key, loader, refresh)
            end
          end,
          [node()]
        )
    end
  end

  defp cached(key, refresh) do
    now = System.monotonic_time(:millisecond)

    case Agent.get(__MODULE__, & &1) do
      {^key, result, expires, next_refresh}
      when expires > now and (not refresh or next_refresh > now) ->
        {:hit, result}

      _ ->
        :miss
    end
  end

  defp load(key, loader, refresh) do
    now = System.monotonic_time(:millisecond)

    {result, ttl} =
      case loader.() do
        {:ok, provider, keys, lifetime} -> {{:ok, provider, keys}, min(lifetime, 300_000)}
        _ -> {{:error, :provider_unavailable}, 3_000}
      end

    next_refresh = if refresh or elem(result, 0) == :error, do: now + 5_000, else: now
    Agent.update(__MODULE__, fn _ -> {key, result, now + ttl, next_refresh} end)
    result
  end
end
