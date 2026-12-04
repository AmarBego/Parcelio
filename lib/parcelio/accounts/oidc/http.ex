defmodule Parcelio.Accounts.OIDC.HTTP do
  @moduledoc false
  @behaviour :oidcc_http_adapter

  alias Parcelio.Accounts.OIDC.Settings

  @max_body 256 * 1024

  @impl true
  def request(method, {url, headers}, options, _request_options, _config),
    do: send_request(method, url, headers, "", options)

  def request(method, {url, headers, type, body}, options, _request_options, _config),
    do: send_request(method, url, [{~c"content-type", type} | headers], body, options)

  defp send_request(method, url, headers, body, options) do
    url = IO.iodata_to_binary(url)
    timeout = Keyword.fetch!(options, :timeout)

    if Settings.https_url?(url) do
      req = Application.get_env(:parcelio, :oidc_req_options, [])

      req =
        if Keyword.has_key?(req, :plug),
          do: req,
          else: Keyword.put(req, :adapter, &pinned_request/1)

      result =
        Req.request(req,
          method: method,
          url: url,
          headers:
            Enum.map(headers, fn {name, value} ->
              {to_string(name), IO.iodata_to_binary(value)}
            end),
          body: body,
          redirect: false,
          retry: false,
          raw: true,
          receive_timeout: timeout,
          connect_options: [timeout: timeout],
          into: &collect/2
        )

      case result do
        {:ok, %Req.Response{status: status, body: body, headers: headers}}
        when status in [200, 201] and is_binary(body) ->
          headers =
            for {name, values} <- headers, value <- values, do: {String.to_charlist(name), value}

          {:ok, {{~c"HTTP/1.1", status, []}, headers, body}}

        _ ->
          # Oidcc telemetry can include transport errors. Do not pass back response bodies,
          # request URLs or exception details (they can include authorization material).
          {:error, :oidc_http_error}
      end
    else
      {:error, :invalid_oidc_url}
    end
  end

  defp pinned_request(%Req.Request{url: uri} = req) do
    alias Parcelio.DeliveryIntelligence.HTTPS

    with {:ok, addresses} <- HTTPS.resolve_addresses(uri.host),
         {:ok, address} <- destination(uri, addresses) do
      headers = for {key, values} <- req.headers, value <- values, do: {key, value}
      HTTPS.run_pinned(req, address, headers, @max_body, 4_000)
    else
      _ -> {req, %Req.TransportError{reason: :eacces}}
    end
  end

  def destination(uri, [address | _] = resolved) do
    origin = URI.to_string(%{uri | path: nil, query: nil, fragment: nil})
    private = Application.get_env(:parcelio, :oidc_private_origins, [])

    if origin in private or (uri.port == 443 and Enum.all?(resolved, &public?/1)),
      do: {:ok, address},
      else: {:error, :egress_denied}
  end

  defp public?({a, b, c, _}) do
    a not in [0, 10, 127] and a < 224 and
      {a, b} not in [{169, 254}, {192, 168}, {198, 18}, {198, 19}] and
      !(a == 172 and b in 16..31) and !(a == 100 and b in 64..127) and
      {a, b, c} not in [{192, 0, 0}, {192, 0, 2}, {192, 88, 99}, {198, 51, 100}, {203, 0, 113}] and
      {a, b, c} != {168, 63, 129}
  end

  defp public?({prefix, next, _, _, _, _, _, _}),
    do:
      prefix in 0x2000..0x3FFF and prefix != 0x2002 and
        !(prefix == 0x2001 and (next <= 0x1FF or next == 0xDB8))

  defp collect({:data, data}, {req, resp}) do
    if resp.status in [200, 201] and byte_size(resp.body) + byte_size(data) <= @max_body,
      do: {:cont, {req, %{resp | body: resp.body <> data}}},
      else: {:halt, {req, %{resp | body: :discarded}}}
  end
end
