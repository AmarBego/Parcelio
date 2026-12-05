defmodule ParcelioWeb.CarrierDirectoryControllerTest do
  use ParcelioWeb.ConnCase

  alias Parcelio.Tracking.Engine

  test "a signed-out background fetch preserves the page to return to after login", %{conn: conn} do
    response =
      conn |> init_test_session(%{user_return_to: "/parcels/new"}) |> get(~p"/carriers/directory")

    assert redirected_to(response) == ~p"/users/log-in"
    assert get_session(response, :user_return_to) == "/parcels/new"
  end

  test "serves selectable names and aliases from the loaded catalog and revalidates by content",
       context do
    %{conn: conn} = register_and_log_in_user(context)
    key = {Engine, :catalog}
    previous = :persistent_term.get(key, nil)
    options = Req.default_options()

    on_exit(fn ->
      Req.default_options(options)
      if previous, do: :persistent_term.put(key, previous), else: :persistent_term.erase(key)
    end)

    Req.default_options(plug: {Req.Test, __MODULE__})

    Req.Test.expect(__MODULE__, 1, fn conn ->
      Req.Test.json(conn, %{
        "swiss-post" => %{
          "displayName" => "Swiss Post",
          "selectable" => true,
          "aliases" => ["Die Post"]
        },
        "ups" => %{"displayName" => "UPS", "selectable" => true},
        "retired" => %{"displayName" => "Legacy", "selectable" => false}
      })
    end)

    assert :ok = Engine.load_catalog()

    first = get(conn, ~p"/carriers/directory")

    assert json_response(first, 200) == [
             ["swiss-post", "Swiss Post", ["Die Post"]],
             ["ups", "UPS", []]
           ]

    assert get_resp_header(first, "cache-control") == ["private, max-age=300"]
    assert ["W/" <> _ = etag] = get_resp_header(first, "etag")

    cached =
      first |> recycle() |> put_req_header("if-none-match", etag) |> get(~p"/carriers/directory")

    assert response(cached, 304) == ""
    assert get_resp_header(cached, "etag") == [etag]
    Req.Test.verify!(__MODULE__)
  end
end
