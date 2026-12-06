defmodule ParcelioWeb.CarrierDirectoryControllerTest do
  use ParcelioWeb.ConnCase

  alias Parcelio.Tracking
  alias Parcelio.Tracking.Engine

  setup do
    key = {Engine, :catalog}
    previous = :persistent_term.get(key, nil)
    :persistent_term.erase(key)

    on_exit(fn ->
      if previous, do: :persistent_term.put(key, previous), else: :persistent_term.erase(key)
    end)
  end

  test "a signed-out background fetch preserves the page to return to after login", %{conn: conn} do
    response =
      conn |> init_test_session(%{user_return_to: "/parcels/new"}) |> get(~p"/carriers/directory")

    assert redirected_to(response) == ~p"/users/log-in"
    assert get_session(response, :user_return_to) == "/parcels/new"
  end

  test "the full directory is available to empty accounts and accounts using only one carrier",
       context do
    %{conn: conn, scope: scope} = register_and_log_in_user(context)
    assert Tracking.carriers(scope, :active) == []

    cold = get(conn, ~p"/carriers/directory")
    assert %{"error" => _} = json_response(cold, 503)
    assert get_resp_header(cold, "cache-control") == ["no-store"]
    assert get_resp_header(cold, "etag") == []

    options = Req.default_options()
    on_exit(fn -> Req.default_options(options) end)
    Req.default_options(plug: {Req.Test, __MODULE__})

    Req.Test.expect(__MODULE__, 1, fn conn ->
      Req.Test.json(conn, %{
        "yamato" => %{
          "displayName" => "Yamato Transport",
          "selectable" => true,
          "aliases" => ["Kuroneko"]
        },
        "ups" => %{"displayName" => "UPS", "selectable" => true},
        "retired" => %{"displayName" => "Retired carrier", "selectable" => false}
      })
    end)

    assert :ok = Engine.load_catalog()

    first = cold |> recycle() |> get(~p"/carriers/directory")

    assert json_response(first, 200) == [
             ["ups", "UPS", []],
             ["yamato", "Yamato Transport", ["Kuroneko"]]
           ]

    assert get_resp_header(first, "cache-control") == ["private, max-age=300"]
    assert ["W/" <> _ = etag] = get_resp_header(first, "etag")

    assert {:ok, _} =
             Tracking.create(scope, %{
               "tracking_number" => "DIR12345",
               "carrier_override" => "ups"
             })

    assert Tracking.carriers(scope, :active) == [{"UPS", "ups"}]

    after_add = first |> recycle() |> get(~p"/carriers/directory")
    assert json_response(after_add, 200) == json_response(first, 200)

    cached =
      first |> recycle() |> put_req_header("if-none-match", etag) |> get(~p"/carriers/directory")

    assert response(cached, 304) == ""
    assert get_resp_header(cached, "etag") == [etag]
    Req.Test.verify!(__MODULE__)
  end

  @tag :tmp_dir
  test "the bundled catalog is searchable before the scraper answers and survives a failed refresh",
       %{tmp_dir: tmp_dir} = context do
    %{conn: conn} = register_and_log_in_user(context)
    path = Path.join(tmp_dir, "catalog.json")
    carrier = %{"displayName" => "Česká pošta", "selectable" => true, "aliases" => ["Czech Post"]}
    File.write!(path, Jason.encode!(%{"ceska-posta" => carrier}))
    assert :ok = Engine.load_catalog_file(path)

    File.write!(path, "{}")
    assert :error = Engine.load_catalog_file(path)
    first = get(conn, ~p"/carriers/directory")
    assert json_response(first, 200) == [["ceska-posta", "Česká pošta", ["Czech Post"]]]
  end
end
