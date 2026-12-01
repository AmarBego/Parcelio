defmodule Parcelio.Tracking.Cooldown do
  @moduledoc "Persists shared Retry-After limits across parcels and restarts."

  use Ecto.Schema
  import Ecto.Query

  alias Parcelio.Repo
  alias Parcelio.Tracking.Engine

  @primary_key {:source, :string, autogenerate: false}
  schema "tracking_cooldowns" do
    field :retry_at, :utc_datetime
  end

  def retry_at(carrier \\ nil) do
    sources = if carrier, do: ["sidecar", "carrier:" <> carrier], else: ["sidecar"]

    Repo.one(from c in __MODULE__, where: c.source in ^sources, select: max(c.retry_at))
  end

  def record({:ok, body, _status}, now), do: record_attempts(body, now)

  def record({:error, error}, now) do
    body = error[:body] || %{}
    record_attempts(body, now)

    cond do
      error[:sidecar_limited] == true ->
        store("sidecar", error[:retry], now)

      match?(%{"hint" => %{"kind" => "rate_limited"}}, body) and is_binary(error[:carrier]) ->
        store("carrier:" <> error.carrier, error[:retry], now)

      true ->
        :ok
    end
  end

  def record(_, _now), do: :ok

  defp record_attempts(%{"attempts" => attempts}, now) when is_list(attempts) do
    Enum.each(attempts, fn
      %{"source" => source, "kind" => "rate_limited", "retryAfterMs" => ms}
      when is_binary(source) ->
        store("carrier:" <> source, Engine.seconds_from_ms(ms), now)

      _ ->
        :ok
    end)
  end

  defp record_attempts(_, _), do: :ok

  defp store(source, seconds, now) when is_integer(seconds) and seconds > 0 do
    retry_at = DateTime.add(now, seconds, :second)

    Repo.insert_all(__MODULE__, [%{source: source, retry_at: retry_at}],
      conflict_target: [:source],
      on_conflict:
        from(c in __MODULE__, where: c.retry_at < ^retry_at, update: [set: [retry_at: ^retry_at]])
    )

    :ok
  end

  defp store(_, _, _), do: :ok
end
