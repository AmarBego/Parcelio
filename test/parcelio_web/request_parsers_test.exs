defmodule ParcelioWeb.RequestParsersTest do
  use ExUnit.Case, async: true
  alias ParcelioWeb.RequestParsers
  import Plug.Conn

  test "auth routes accept small forms or API JSON and reject unsupported bodies" do
    opts = RequestParsers.init([])

    request = fn path, type, body ->
      Plug.Test.conn(:post, path, body)
      |> put_req_header("content-type", type)
      |> RequestParsers.call(opts)
    end

    assert %{"field" => "value"} =
             request.("/users/log-in", "application/x-www-form-urlencoded", "field=value").body_params

    assert %{"code" => "test"} =
             request.("/api/v1/session/exchange", "application/json", ~s({"code":"test"})).body_params

    assert_raise Plug.Parsers.UnsupportedMediaTypeError, fn ->
      request.("/users/log-in", "multipart/form-data", "")
    end

    assert_raise Plug.Parsers.RequestTooLargeError, fn ->
      request.(
        "/users/log-in",
        "application/x-www-form-urlencoded",
        String.duplicate("a", 16_385)
      )
    end
  end
end
