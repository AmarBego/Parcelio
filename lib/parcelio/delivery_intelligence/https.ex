defmodule Parcelio.DeliveryIntelligence.HTTPS do
  @moduledoc false

  alias Mint.HTTP
  alias Req.{Request, Response, TransportError}

  @response_limit 65_536

  def compatible_base(url) when is_binary(url) do
    with {:ok, %URI{scheme: scheme, host: host, port: port} = uri} <- URI.new(String.trim(url)),
         true <- scheme in ["http", "https"] and is_binary(host) and port in 1..65_535,
         true <- is_nil(uri.userinfo) and is_nil(uri.query) and is_nil(uri.fragment),
         true <- valid_host?(host),
         path = uri.path || "",
         true <- Regex.match?(~r/\A[a-zA-Z0-9._\/~\-]*\z/, path),
         false <- Enum.any?(String.split(path, "/"), &(&1 in [".", ".."])),
         true <- allowed_literal?(scheme, host) do
      base = path |> String.trim_trailing("/") |> String.replace_suffix("/chat/completions", "")
      {:ok, URI.to_string(%{uri | path: base, host: String.downcase(host)})}
    else
      _ -> {:error, :invalid_endpoint}
    end
  end

  def compatible_base(_), do: {:error, :invalid_endpoint}

  # Finch emits the full request, including Authorization, in telemetry metadata.
  # Use its existing transport directly for the assessment APIs.
  def run(%Request{method: :post, url: uri} = request) do
    with {:ok, address} <- destination(uri) do
      headers =
        for header <- ~w(authorization x-api-key anthropic-version content-type),
            value <- Request.get_header(request, header),
            do: {header, value}

      run_pinned(request, address, headers, @response_limit, 25_000)
    else
      {:error, reason} -> {request, %TransportError{reason: reason}}
    end
  end

  def run_pinned(%Request{url: uri} = request, address, headers, limit, timeout) do
    scheme = if uri.scheme == "https", do: :https, else: :http
    transport = [timeout: 4_000, inet6: is_tuple(address) and tuple_size(address) == 8]

    transport =
      if scheme == :https, do: Keyword.put(transport, :verify, :verify_peer), else: transport

    case HTTP.connect(scheme, address, uri.port,
           hostname: uri.host,
           protocols: [:http1],
           mode: :passive,
           transport_opts: transport
         ) do
      {:ok, conn} ->
        try do
          case exchange(conn, request, headers, limit, timeout) do
            {:ok, response} -> {request, Response.new(Map.delete(response, :limit))}
            {:error, reason} -> {request, %TransportError{reason: reason}}
          end
        after
          HTTP.close(conn)
        end

      {:error, error} ->
        {request, %TransportError{reason: transport_reason(error)}}
    end
  end

  defp exchange(conn, request, headers, limit, timeout) do
    path = URI.to_string(%URI{path: request.url.path || "/", query: request.url.query})
    method = request.method |> to_string() |> String.upcase()

    case HTTP.request(conn, method, path, headers, request.body) do
      {:ok, conn, ref} ->
        until = System.monotonic_time(:millisecond) + timeout
        receive_body(conn, ref, %{status: nil, headers: [], body: "", limit: limit}, until)

      {:error, _, error} ->
        {:error, transport_reason(error)}
    end
  end

  defp destination(%URI{
         scheme: "https",
         host: "api.openai.com",
         port: 443,
         path: "/v1/responses"
       }),
       do: {:ok, "api.openai.com"}

  defp destination(%URI{
         scheme: "https",
         host: "api.anthropic.com",
         port: 443,
         path: "/v1/messages"
       }),
       do: {:ok, "api.anthropic.com"}

  defp destination(%URI{scheme: scheme, host: host} = uri) do
    with {:ok, _} <- compatible_base(URI.to_string(uri)),
         {:ok, addresses} <- resolve_addresses(host) do
      case Enum.find(addresses, &allowed_address?(scheme, &1)) do
        nil -> {:error, :invalid_endpoint}
        address -> {:ok, address}
      end
    end
  end

  def resolve_addresses(host) do
    host = String.to_charlist(host)

    case :inet.parse_address(host) do
      {:ok, address} ->
        {:ok, [address]}

      _ ->
        addresses =
          Enum.flat_map([:inet, :inet6], fn family ->
            case :inet.getaddrs(host, family, 2_000) do
              {:ok, addresses} -> addresses
              _ -> []
            end
          end)

        if addresses == [], do: {:error, :provider_transport}, else: {:ok, addresses}
    end
  end

  defp valid_host?(host) do
    Regex.match?(~r/\A[a-zA-Z0-9][a-zA-Z0-9.-]*\z/, host) or
      match?({:ok, _}, :inet.parse_address(String.to_charlist(host)))
  end

  defp allowed_literal?(scheme, host) do
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, address} -> allowed_address?(scheme, address)
      _ -> true
    end
  end

  defp allowed_address?(scheme, {0, 0, 0, 0, 0, 65_535, hi, lo}),
    do: allowed_address?(scheme, {div(hi, 256), rem(hi, 256), div(lo, 256), rem(lo, 256)})

  defp allowed_address?(_, {0, _, _, _}), do: false
  defp allowed_address?(_, {168, 63, 129, 16}), do: false
  defp allowed_address?(_, {169, 254, _, _}), do: false
  defp allowed_address?(_, {first, _, _, _}) when first >= 224, do: false
  defp allowed_address?(_, {0, 0, 0, 0, 0, 0, 0, 0}), do: false
  defp allowed_address?(_, {0xFD00, 0xEC2, 0, 0, 0, 0, 0, 0x254}), do: false
  defp allowed_address?(_, {first, _, _, _, _, _, _, _}) when first >= 0xFE80, do: false
  defp allowed_address?("https", _), do: true
  defp allowed_address?("http", {first, _, _, _}) when first in [10, 127], do: true
  defp allowed_address?("http", {172, second, _, _}) when second in 16..31, do: true
  defp allowed_address?("http", {192, 168, _, _}), do: true
  defp allowed_address?("http", {0, 0, 0, 0, 0, 0, 0, 1}), do: true

  defp allowed_address?("http", {first, _, _, _, _, _, _, _}) when first in 0xFC00..0xFDFF,
    do: true

  defp allowed_address?(_, _), do: false

  defp receive_body(conn, ref, response, until) do
    remaining = max(0, until - System.monotonic_time(:millisecond))

    case HTTP.recv(conn, 0, remaining) do
      {:ok, conn, events} ->
        case consume(events, ref, response) do
          {:more, response} -> receive_body(conn, ref, response, until)
          result -> result
        end

      {:error, _, error, _} ->
        {:error, transport_reason(error)}
    end
  end

  defp consume([{:status, ref, status} | rest], ref, response),
    do: consume(rest, ref, %{response | status: status})

  defp consume([{:headers, ref, headers} | rest], ref, response),
    do: consume(rest, ref, %{response | headers: headers})

  defp consume([{:data, ref, data} | rest], ref, %{body: body} = response) do
    if byte_size(body) + byte_size(data) <= response.limit,
      do: consume(rest, ref, %{response | body: body <> data}),
      else: {:error, :oversized_response}
  end

  defp consume([{:done, ref} | _], ref, response), do: {:ok, response}
  defp consume([{:error, ref, error} | _], ref, _), do: {:error, transport_reason(error)}
  defp consume([_ | rest], ref, response), do: consume(rest, ref, response)
  defp consume([], _, response), do: {:more, response}

  defp transport_reason(%{reason: :timeout}), do: :timeout
  defp transport_reason(_), do: :provider_transport
end
