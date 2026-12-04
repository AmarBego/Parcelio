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
    case {conn.method, decoded_path(conn)} do
      # The mobile_device pipeline reads these bodies after authenticating the device.
      {"PUT", ["api", "v1", "parcels", _id, "receipt"]} ->
        conn

      {"POST", ["api", "v1", "parcels"]} ->
        conn

      {method, ["api", "v1", "parcels", _id, "pickup-claim"]} when method in ["PUT", "DELETE"] ->
        conn

      {"PUT", ["api", "v1", "notifications", "subscription"]} ->
        conn

      {_, ["api", "v1", "session", "exchange"]} ->
        Plug.Parsers.call(conn, parsers.api)

      {_, ["users", "delivery-intelligence", "key"]} ->
        Plug.Parsers.call(conn, parsers.other)

      {_, [area | _]} when area in ["auth", "household", "mobile", "users"] ->
        Plug.Parsers.call(conn, parsers.form)

      {_, ["settings", "account", "single-sign-on"]} ->
        Plug.Parsers.call(conn, parsers.form)

      _ ->
        Plug.Parsers.call(conn, parsers.other)
    end
  end

  def read_body(conn, options) do
    case Plug.Conn.read_body(conn, options) do
      {:ok, body, next} when byte_size(body) > @limit -> {:more, "", next}
      result -> result
    end
  end
end
