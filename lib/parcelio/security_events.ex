defmodule Parcelio.SecurityEvents do
  @moduledoc "Credential-free structured authentication outcomes."
  require Logger

  def result(result, action, actor \\ nil, target \\ nil) do
    outcome = if match?({:ok, _}, result), do: :success, else: :failure
    record(action, outcome, actor, target)
    result
  end

  def record(action, outcome, actor \\ nil, target \\ nil, count \\ 1)
      when is_atom(action) and is_atom(outcome) do
    meta = %{
      action: action,
      outcome: outcome,
      actor_id: identifier(actor),
      target_id: identifier(target),
      request_id: Logger.metadata()[:request_id]
    }

    :telemetry.execute([:parcelio, :security, :outcome], %{count: count}, meta)

    Logger.info(fn ->
      Jason.encode!(Map.merge(meta, %{event: "parcelio.security", count: count}))
    end)

    :ok
  end

  defp identifier(%{user: %{id: id}}), do: identifier(id)
  defp identifier(id) when is_integer(id), do: id

  defp identifier(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id > 0 -> id
      _ -> nil
    end
  end

  defp identifier(_), do: nil
end
