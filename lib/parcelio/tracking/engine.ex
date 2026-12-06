defmodule Parcelio.Tracking.Engine do
  @moduledoc "HTTP client for the pinned Universal Parcel Scraper sidecar."

  @catalog_key {__MODULE__, :catalog}
  @status_key {__MODULE__, :status}

  @swiss %{
    "displayName" => "Swiss Post",
    "selectable" => true,
    "trackingUrlTemplate" =>
      "https://www.post.ch/swisspost-tracking?formattedParcelCodes={trackingNumber}"
  }

  defp cached_catalog, do: :persistent_term.get(@catalog_key, %{"swiss-post" => @swiss})

  def status do
    :persistent_term.get(@status_key, %{
      state: :starting,
      checked_at: nil,
      last_success_at: nil
    })
  end

  def catalog do
    case cached_catalog() do
      {carriers, _directory} -> carriers
      carriers -> carriers
    end
  end

  @doc "The weak ETag and JSON picker data, or :unavailable until a catalog has loaded."
  def carrier_directory do
    case cached_catalog() do
      {_carriers, directory} -> directory
      _ -> :unavailable
    end
  end

  def load_catalog do
    result =
      with {:ok, carriers, _} <- request(:get, "/v1/carriers", receive_timeout: 5_000) do
        store_catalog(carriers)
      end

    record_status(result)
    result
  end

  def load_bundled_catalog do
    :parcelio
    |> Application.app_dir("priv/carrier-catalog.json")
    |> load_catalog_file()
  end

  def load_catalog_file(path) do
    with {:ok, json} <- File.read(path),
         {:ok, carriers} <- Jason.decode(json) do
      store_catalog(carriers)
    end
  end

  def carrier_name(nil), do: nil
  def carrier_name(id), do: get_in(catalog(), [id, "displayName"]) || id

  def carrier_options, do: carrier_options(catalog())

  defp carrier_options(carriers) do
    carriers
    |> Enum.flat_map(fn
      {id, %{"selectable" => true, "displayName" => name}} when is_binary(name) -> [{name, id}]
      _ -> []
    end)
    |> Enum.sort_by(fn {name, id} -> {id != "swiss-post", String.downcase(name), id} end)
  end

  defp store_catalog(carriers) when is_map(carriers) do
    rows =
      for {name, id} <- carrier_options(carriers) do
        [id, name, Enum.filter(List.wrap(carriers[id]["aliases"]), &is_binary/1)]
      end

    if rows == [] do
      :error
    else
      json = Jason.encode!(rows)
      digest = :crypto.hash(:sha256, json) |> Base.url_encode64(padding: false)
      :persistent_term.put(@catalog_key, {carriers, {~s(W/"#{digest}"), json}})
      :ok
    end
  end

  defp store_catalog(_), do: :error

  defp record_status(result) do
    now = DateTime.utc_now(:second)
    previous = status()

    value =
      if result == :ok do
        %{state: :ready, checked_at: now, last_success_at: now}
      else
        %{state: :unavailable, checked_at: now, last_success_at: previous.last_success_at}
      end

    :persistent_term.put(@status_key, value)
  end

  def carrier_url(carrier, number) do
    entry = Map.get(catalog(), carrier, %{})

    url =
      case entry["trackingUrlTemplate"] do
        template when is_binary(template) ->
          String.replace(
            template,
            "{trackingNumber}",
            URI.encode(number, &URI.char_unreserved?/1)
          )

        _ ->
          entry["trackingSearchUrl"]
      end

    case URI.parse(url || "") do
      %URI{scheme: "https", host: host, userinfo: nil} when is_binary(host) -> url
      _ -> nil
    end
  end

  def refresh_seconds(carrier, stage) do
    policy = get_in(catalog(), [carrier, "tracking", "refresh"]) || %{}

    case {stage, policy} do
      {:failure, %{"afterFailureMinutes" => minutes}} -> minutes * 60
      {"out_for_delivery", %{"outForDeliveryMinutes" => minutes}} -> minutes * 60
      {_, %{"minMinutes" => minutes}} -> minutes * 60
      _ -> 0
    end
  end

  def carrier_zone(id), do: get_in(catalog(), [id, "timezone"])

  def success_floor_seconds(carrier, stage) do
    Enum.max([120, cache_seconds(:scraper_cache_ms, 600_000), refresh_seconds(carrier, stage)])
  end

  def failure_floor_seconds(carrier, stage) do
    Enum.max([
      cache_seconds(:scraper_failure_cache_ms, 60_000),
      refresh_seconds(carrier, stage),
      refresh_seconds(carrier, :failure)
    ])
  end

  defp cache_seconds(key, default),
    do: seconds_from_ms(Application.get_env(:parcelio, key, default))

  def lookup(parcel, available_at \\ fn _carrier -> nil end) do
    with {:ok, carrier, number} <- resolve_carrier(parcel),
         nil <- available_at.(carrier) do
      payload = %{
        "number" => number,
        "carrier" => carrier,
        "postcode" => parcel.postcode,
        "phoneDigits" => parcel.phone_digits,
        "budgetMs" => 45_000
      }

      case request(:post, "/v1/track",
             json: Map.reject(payload, fn {_key, val} -> is_nil(val) end)
           ) do
        {:ok, %{"carrier" => id, "result" => result} = body, status}
        when is_binary(id) and is_map(result) ->
          if meaningful?(result) do
            {:ok, body, status}
          else
            {:error,
             %{
               message: "The carrier returned no tracking status or scans.",
               retry: 0,
               body: body,
               status: status,
               carrier: carrier
             }}
          end

        {:ok, body, status} ->
          {:error,
           %{
             message: "The tracking service returned an unexpected response.",
             retry: 0,
             body: body,
             status: status,
             carrier: carrier
           }}

        {:error, error} ->
          {:error, put_in(error.carrier, error.carrier || carrier)}
      end
    else
      %DateTime{} = retry_at -> {:defer, retry_at}
      {:error, _} = error -> error
    end
  end

  defp meaningful?(result) do
    Enum.any?(
      ~w(current_stage status last_status_text expected_delivery delivered_at dimensions_text service_name),
      fn key ->
        is_binary(result[key]) and result[key] not in ["", "unknown"]
      end
    ) or
      match?([%{} | _], result["events"]) or
      is_number(result["weight_kg"]) or is_map(result["import_charges"]) or
      result["expected_delivery_withdrawn"] == true
  end

  defp resolve_carrier(%{carrier_override: carrier, tracking_number: number})
       when is_binary(carrier),
       do: {:ok, carrier, number}

  defp resolve_carrier(%{carrier: carrier, tracking_number: number, last_synced_at: synced})
       when is_binary(carrier) and not is_nil(synced),
       do: {:ok, carrier, number}

  defp resolve_carrier(%{tracking_number: number}) do
    case request(:post, "/v1/detect", json: %{"text" => number}, receive_timeout: 4_000) do
      {:ok,
       %{"trackingNumber" => parsed, "carrier" => carrier, "candidates" => candidates} = body,
       status}
      when is_binary(parsed) and is_list(candidates) ->
        chosen =
          case body do
            %{"preferred" => [preferred]} when is_binary(preferred) ->
              preferred

            %{"confidence" => "high"} when is_binary(carrier) and candidates == [carrier] ->
              carrier

            _ ->
              nil
          end

        if chosen do
          {:ok, chosen, parsed}
        else
          message =
            if candidates == [],
              do: "No carrier was detected. Choose a carrier to continue.",
              else: "This number could match multiple carriers. Choose one to continue."

          {:error,
           %{
             message: message,
             retry: 0,
             body: body,
             status: status,
             carrier: nil,
             candidates: candidates,
             needs_input: true
           }}
        end

      {:ok, body, status} ->
        {:error,
         %{
           message: "Carrier detection returned an unexpected response.",
           retry: 0,
           body: body,
           status: status,
           carrier: nil
         }}

      {:error, error} ->
        {:error, error}
    end
  end

  defp request(method, route, options) do
    defaults = [
      method: method,
      url: Application.fetch_env!(:parcelio, :scraper_url) <> route,
      receive_timeout: 50_000,
      connect_options: [timeout: 3_000],
      redirect: false,
      retry: false
    ]

    opts =
      case Application.get_env(:parcelio, :scraper_token) do
        token when is_binary(token) and token != "" ->
          Keyword.put(defaults, :auth, {:bearer, token})

        _ ->
          defaults
      end

    opts = Keyword.merge(opts, options)

    opts =
      case Application.get_env(:parcelio, :scraper_socket) do
        socket when is_binary(socket) and socket != "" -> Keyword.put(opts, :unix_socket, socket)
        _ -> opts
      end

    case Req.request(opts) do
      {:ok, %{status: status, body: body}} when status in 200..299 and is_map(body) ->
        {:ok, body, status}

      {:ok, response} ->
        {:error, response_error(response)}

      {:error, %Req.TransportError{reason: :timeout}} ->
        {:error, %{message: "The tracking request timed out.", retry: 0, carrier: nil}}

      {:error, _} ->
        {:error,
         %{message: "The tracking service is temporarily unavailable.", retry: 0, carrier: nil}}
    end
  end

  defp response_error(response) do
    body = if is_map(response.body), do: response.body, else: %{}
    hint = if is_map(body["hint"]), do: body["hint"], else: %{}
    field = hint["field"] || body["field"]
    status = response.status

    message =
      case {hint["kind"], status, field} do
        {_, 400, field} when field in ["postcode", "phoneDigits"] ->
          "This carrier requires #{if(field == "postcode", do: "a postal code", else: "the last digits of the recipient’s phone number")}. Edit the parcel to continue."

        {"input_required", _, _} ->
          "This carrier requires additional tracking information. Check the carrier’s tracking page."

        {_, 400, _} ->
          "Check the tracking number and carrier."

        {_, 401, _} ->
          "The tracking service rejected its access token."

        {_, 404, _} ->
          "The carrier could not find this parcel yet."

        {_, 429, _} ->
          "The tracking service asked us to slow down."

        {"budget", _, _} ->
          "The carrier did not answer before the tracking deadline."

        _ ->
          "The carrier is temporarily unavailable."
      end

    retry = max(seconds_from_ms(hint["retryAfterMs"]), attempt_retry_seconds(body))

    %{
      message: message,
      status: status,
      body: body,
      carrier: hint["carrier"] || body["carrier"],
      retry: max(retry, retry_header(response)),
      needs_input: status == 400,
      sidecar_limited:
        status in [429, 503] and map_size(hint) == 0 and not is_list(body["attempts"])
    }
  end

  def attempt_retry_seconds(%{"attempts" => attempts}) when is_list(attempts) do
    attempts
    |> Enum.flat_map(fn
      %{"retryAfterMs" => milliseconds} -> [seconds_from_ms(milliseconds)]
      _ -> []
    end)
    |> Enum.max(fn -> 0 end)
  end

  def attempt_retry_seconds(_), do: 0

  def seconds_from_ms(ms) when is_integer(ms) and ms >= 0, do: div(ms + 999, 1_000)
  def seconds_from_ms(_), do: 0

  defp retry_header(response) do
    case Req.Response.get_header(response, "retry-after") do
      [header | _] ->
        case Integer.parse(header) do
          {seconds, ""} when seconds >= 0 ->
            seconds

          _ ->
            case :httpd_util.convert_request_date(String.to_charlist(header)) do
              {{_, _, _}, {_, _, _}} = value ->
                value
                |> NaiveDateTime.from_erl!()
                |> NaiveDateTime.diff(NaiveDateTime.utc_now())
                |> max(0)

              _ ->
                0
            end
        end

      _ ->
        0
    end
  end
end
