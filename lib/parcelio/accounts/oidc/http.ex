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
        {:ok, %Req.Response{status: status, body: body, headers: headers}} when status in [200, 201] and is_binary(body) ->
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

  defp collect({:data, data}, {req, resp}) do
    if resp.status in [200, 201] and byte_size(resp.body) + byte_size(data) <= @max_body,
      do: {:cont, {req, %{resp | body: resp.body <> data}}},
      else: {:halt, {req, %{resp | body: :discarded}}}
  end
end
