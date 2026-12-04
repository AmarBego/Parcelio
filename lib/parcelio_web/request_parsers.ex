defmodule ParcelioWeb.RequestParsers do
  @moduledoc false
  @behaviour Plug
  @limit 16_384

  @impl true
  def init(_) do
    opts = [
      length: @limit,
      read_length: @limit,
      query_string_length: 8192,
      read_timeout: 5000,
      body_reader: {__MODULE__, :read_body, []},
      json_decoder: Jason
    ]

    %{
      api: Plug.Parsers.init([parsers: [:json]] ++ opts),
      form: Plug.Parsers.init([parsers: [:urlencoded]] ++ opts),
      other: Plug.Parsers.init([parsers: [:urlencoded, :json]] ++ opts)
    }
  end

  # Route paths use Phoenix's segment decoding before choosing a body parser.
  def decoded_path(conn), do: Enum.map(conn.path_info, &URI.decode/1)

  @impl true
  def call(conn, parsers) do
    kind =
      case decoded_path(conn) do
        ["api" | _] -> :api
        [area | _] when area in ["auth", "household", "mobile", "users"] -> :form
        ["settings", "account", "single-sign-on"] -> :form
        _ -> :other
      end

    Plug.Parsers.call(conn, Map.fetch!(parsers, kind))
  end

  def read_body(conn, options) do
    case Plug.Conn.read_body(conn, options) do
      {:ok, body, next} when byte_size(body) > @limit -> {:more, "", next}
      result -> result
    end
  end
end
