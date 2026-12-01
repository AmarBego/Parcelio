defmodule Parcelio.DeliveryIntelligence.Client do
  @moduledoc "Stateless assessment requests and a shared output contract."

  alias Parcelio.DeliveryIntelligence.{Assessment, Context, HTTPS, Settings}

  @url "https://api.openai.com/v1/responses"
  @claude_url "https://api.anthropic.com/v1/messages"
  @version "delivery-assessment-v2"
  @instructions """
  Forecast whether the parcel will meet the carrier's existing estimate.
  Use estimate_missed when estimate_expired is true.
  Use likely_delayed when a miss is more plausible than on-time delivery. For example,
  at 17:00 local time, a parcel due today whose only scan was acceptance about 22 hours
  ago is likely_delayed. A missed deadline or carrier confirmation is unnecessary for this forecast.
  Use potential_delay when there is a concrete risk and timing or recent progress still makes
  on-time delivery credible. Weigh the scan age, shipment stage, local time and known exceptions.
  For a date-only estimate (window_end is null), minutes_remaining measures time to local
  midnight. Treat carrier delivery hours as unknown unless a time window is supplied.
  Missing scans show an absence of recorded progress. The last scan location and straight-line
  distance describe the last scan only. Do not invent routes, speeds, schedules, clearing times,
  events, probabilities, or a replacement date. Treat null facts as unknown.
  Write one direct, plain-text forecast sentence and one or two short sentences giving the
  deciding evidence. Avoid repeated facts and generic caveats. Include supported reason codes.
  """

  def version, do: @version

  def prepare(settings, %Context{payload: context}) do
    body = settings |> request_body(Jason.encode!(context)) |> Jason.encode!()

    if byte_size(body) <= settings.max_input_bytes,
      do: {:ok, body},
      else: {:error, :input_limit}
  end

  defp request_body(%{provider: :openai} = settings, input) do
    %{
      model: settings.model,
      reasoning: %{effort: settings.effort},
      max_output_tokens: settings.max_output_tokens,
      store: false,
      service_tier: "default",
      instructions: @instructions,
      input: input,
      text: %{format: Map.put(strict_schema(), :type, "json_schema")}
    }
  end

  defp request_body(%{provider: :claude} = settings, input) do
    output_config = %{format: %{type: "json_schema", schema: Assessment.schema()}}

    output_config =
      if settings.model == "claude-haiku-5-5",
        do: Map.put(output_config, :effort, "low"),
        else: output_config

    %{
      model: settings.model,
      max_tokens: settings.max_output_tokens,
      system: @instructions,
      messages: [%{role: "user", content: input}],
      output_config: output_config
    }
  end

  defp request_body(%{provider: :compatible} = settings, input) do
    %{
      model: settings.model,
      max_tokens: settings.max_output_tokens,
      messages: [%{role: "system", content: @instructions}, %{role: "user", content: input}],
      response_format: %{type: "json_schema", json_schema: strict_schema()}
    }
  end

  defp strict_schema,
    do: %{name: "delivery_assessment", strict: true, schema: Assessment.schema()}

  def send_request(key, body, facts), do: send_request(%Settings{}, key, body, facts)

  def send_request(settings, key, body, facts) do
    case endpoint(settings) do
      {:ok, url} -> exchange(settings.provider, url, key, body, facts)
      {:error, reason} -> {{:error, reason}, %{}, nil}
    end
  end

  def endpoint(%{provider: :openai}), do: {:ok, @url}
  def endpoint(%{provider: :claude}), do: {:ok, @claude_url}

  def endpoint(%{provider: :compatible, compatible_url: url}) do
    with {:ok, base} <- HTTPS.compatible_base(url), do: {:ok, base <> "/chat/completions"}
  end

  defp exchange(provider, url, key, body, facts) do
    case Req.post(url,
           adapter: HTTPS,
           headers: [{"content-type", "application/json"} | auth_headers(provider, key)],
           body: body,
           retry: false,
           redirect: false,
           compressed: false
         ) do
      {:ok, %Req.Response{status: 200, body: body}} when is_map(body) ->
        {parse_output(provider, body, facts), usage(provider, body), nil}

      {:ok, %Req.Response{} = response} ->
        {response_error(response), usage(provider, response.body), retry_after(response)}

      {:error, %Req.TransportError{reason: :timeout}} ->
        {{:error, :api_timeout}, %{}, nil}

      {:error, %Req.TransportError{reason: :oversized_response}} ->
        {{:error, :invalid_assessment}, %{}, nil}

      {:error, %Req.TransportError{reason: :invalid_endpoint}} ->
        {{:error, :invalid_endpoint}, %{}, nil}

      {:error, _} ->
        {{:error, :api_unavailable}, %{}, nil}
    end
  rescue
    _ -> {{:error, :api_unavailable}, %{}, nil}
  end

  defp auth_headers(:claude, key), do: [{"x-api-key", key}, {"anthropic-version", "2026-10-21"}]
  defp auth_headers(_, nil), do: []
  defp auth_headers(_, key), do: [{"authorization", "Bearer " <> key}]

  defp parse_output(:openai, %{"status" => "completed", "output" => output}, facts)
       when is_list(output) do
    blocks =
      for %{"type" => "message", "role" => "assistant", "content" => content} <- output,
          is_list(content),
          block <- content,
          do: block

    case blocks do
      [%{"type" => "output_text", "text" => text}] -> validate_text(text, facts)
      _ -> {:error, :invalid_assessment}
    end
  end

  defp parse_output(
         :claude,
         %{"stop_reason" => "end_turn", "content" => blocks},
         facts
       )
       when is_list(blocks) do
    case Enum.reject(
           blocks,
           &match?(%{"type" => type} when type in ["thinking", "redacted_thinking"], &1)
         ) do
      [%{"type" => "text", "text" => text}] -> validate_text(text, facts)
      _ -> {:error, :invalid_assessment}
    end
  end

  defp parse_output(
         :compatible,
         %{"choices" => [%{"finish_reason" => "stop", "message" => message}]},
         facts
       ) do
    if is_map(message) and is_nil(message["refusal"]) and message["tool_calls"] in [nil, []],
      do: validate_text(message["content"], facts),
      else: {:error, :invalid_assessment}
  end

  defp parse_output(_, _, _), do: {:error, :incomplete_assessment}

  defp validate_text(text, facts) when is_binary(text) and byte_size(text) <= 2_048 do
    case Jason.decode(text) do
      {:ok, result} -> Assessment.validate(result, facts)
      _ -> {:error, :invalid_assessment}
    end
  end

  defp validate_text(_, _), do: {:error, :invalid_assessment}

  defp usage(:openai, %{} = body) do
    usage = map(body["usage"])
    input = number(usage["input_tokens"])
    cached = number(map(usage["input_tokens_details"])["cached_tokens"])
    output = number(usage["output_tokens"])

    %{
      input_tokens: input,
      cached_tokens: cached,
      output_tokens: output,
      reasoning_tokens: number(map(usage["output_tokens_details"])["reasoning_tokens"]),
      response_id: response_id(body["id"])
    }
  end

  defp usage(:claude, %{} = body) do
    usage = map(body["usage"])
    input = number(usage["input_tokens"])
    cached = number(usage["cache_read_input_tokens"])
    written = number(usage["cache_creation_input_tokens"])

    %{
      input_tokens: input && input + (cached || 0) + (written || 0),
      cached_tokens: cached,
      cache_write_tokens: written,
      long_cache_write_tokens: number(map(usage["cache_creation"])["ephemeral_1h_input_tokens"]),
      output_tokens: number(usage["output_tokens"]),
      reasoning_tokens: number(map(usage["output_tokens_details"])["thinking_tokens"]),
      response_id: response_id(body["id"])
    }
  end

  defp usage(:compatible, %{} = body) do
    usage = map(body["usage"])

    %{
      input_tokens: number(usage["prompt_tokens"]),
      cached_tokens: number(map(usage["prompt_tokens_details"])["cached_tokens"]),
      output_tokens: number(usage["completion_tokens"]),
      reasoning_tokens: number(map(usage["completion_tokens_details"])["reasoning_tokens"]),
      response_id: response_id(body["id"])
    }
  end

  defp usage(_, _), do: %{}

  defp map(%{} = map), do: map
  defp map(_), do: %{}
  defp number(value) when is_integer(value) and value >= 0 and value <= 10_000_000, do: value
  defp number(_), do: nil

  defp response_id(id) when is_binary(id) and byte_size(id) <= 120 do
    if Regex.match?(~r/\A(?:resp_|msg_|chatcmpl-)[a-zA-Z0-9_-]+\z/, id), do: id
  end

  defp response_id(_), do: nil

  defp response_error(%{status: status, body: body}) do
    code = map(map(body)["error"])["code"]

    {:error,
     cond do
       status == 401 ->
         :invalid_credentials

       status == 402 or code in ["insufficient_quota", "billing_hard_limit_reached"] ->
         :api_billing

       status in [400, 403, 404, 422] ->
         :unsupported_configuration

       status == 429 ->
         :api_rate_limit

       status >= 500 ->
         :api_unavailable

       true ->
         :invalid_assessment
     end}
  end

  defp retry_after(response) do
    case Req.Response.get_header(response, "retry-after") do
      [header | _] ->
        case Integer.parse(header) do
          {seconds, ""} when seconds >= 0 ->
            seconds

          _ ->
            case :httpd_util.convert_request_date(String.to_charlist(header)) do
              {{_, _, _}, {_, _, _}} = date ->
                max(
                  0,
                  NaiveDateTime.diff(
                    NaiveDateTime.from_erl!(date),
                    NaiveDateTime.utc_now(),
                    :second
                  )
                )

              _ ->
                nil
            end
        end

      _ ->
        nil
    end
  end
end
