defmodule Parcelio.TrackingEngineTest do
  use ExUnit.Case

  alias Parcelio.Tracking.{Engine, Parcel}
  import Plug.Conn, only: [put_resp_header: 3, read_body: 1, send_resp: 3]

  setup do
    previous = Req.default_options()
    status_key = {Engine, :status}
    catalog_key = {Engine, :catalog}
    previous_status = :persistent_term.get(status_key, nil)
    previous_catalog = :persistent_term.get(catalog_key, nil)
    :persistent_term.erase(status_key)
    Req.default_options(plug: {Req.Test, __MODULE__})

    on_exit(fn ->
      Req.default_options(previous)

      if previous_status,
        do: :persistent_term.put(status_key, previous_status),
        else: :persistent_term.erase(status_key)

      if previous_catalog,
        do: :persistent_term.put(catalog_key, previous_catalog),
        else: :persistent_term.erase(catalog_key)
    end)
  end

  test "reports whether the tracking engine can refresh its carrier directory" do
    Req.Test.expect(__MODULE__, fn conn ->
      Req.Test.json(conn, %{"ups" => %{"displayName" => "UPS", "selectable" => true}})
    end)

    assert Engine.status().state == :starting
    assert :ok = Engine.load_catalog()

    assert %{state: :ready, checked_at: %DateTime{}, last_success_at: %DateTime{}} =
             Engine.status()

    Req.Test.expect(__MODULE__, fn conn -> send_resp(conn, 503, "unavailable") end)
    assert {:error, _} = Engine.load_catalog()
    assert %{state: :unavailable, last_success_at: %DateTime{}} = Engine.status()
  end

  test "ambiguous detection leaves the choice to the account" do
    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.request_path == "/v1/detect"

      Req.Test.json(conn, %{
        trackingNumber: "123456789012",
        carrier: "fedex",
        confidence: "low",
        candidates: ["fedex", "ups"],
        preferred: [],
        source: "number"
      })
    end)

    assert {:error, %{needs_input: true, candidates: ["fedex", "ups"]}} =
             Engine.lookup(%Parcel{tracking_number: "123456789012"})
  end

  test "passes manual input to track and takes the longest upstream retry interval" do
    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.request_path == "/v1/track"
      {:ok, raw, conn} = read_body(conn)

      assert %{"carrier" => "swiss-post", "number" => "TEST1234", "postcode" => "3000"} =
               Jason.decode!(raw)

      conn
      |> put_resp_header("content-type", "application/json")
      |> put_resp_header("retry-after", "300")
      |> send_resp(
        429,
        Jason.encode!(%{
          hint: %{kind: "rate_limited", retryAfterMs: 200_000},
          attempts: [%{kind: "rate_limited", retryAfterMs: 450_101}]
        })
      )
    end)

    assert {:error, %{retry: 451, status: 429, carrier: "swiss-post"}} =
             Engine.lookup(%Parcel{
               tracking_number: "TEST1234",
               carrier_override: "swiss-post",
               postcode: "3000"
             })
  end

  test "recognizes a sidecar-wide hold and accepts a Retry-After HTTP date" do
    deadline = NaiveDateTime.utc_now(:second) |> NaiveDateTime.add(900, :second)

    header = Calendar.strftime(deadline, "%a, %d %b %Y %H:%M:%S GMT")

    Req.Test.stub(__MODULE__, fn conn ->
      conn
      |> put_resp_header("content-type", "application/json")
      |> put_resp_header("retry-after", header)
      |> send_resp(429, Jason.encode!(%{error: "Rate limit exceeded"}))
    end)

    assert {:error, %{sidecar_limited: true, retry: seconds}} =
             Engine.lookup(%Parcel{tracking_number: "TEST1234", carrier_override: "swiss-post"})

    assert seconds in 895..900
  end

  test "honors the catalog's per-stage minimum and the configured cache floor" do
    key = {Engine, :catalog}
    previous = :persistent_term.get(key, nil)

    on_exit(fn ->
      if previous, do: :persistent_term.put(key, previous), else: :persistent_term.erase(key)
    end)

    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.request_path == "/v1/carriers"

      Req.Test.json(conn, %{
        "swiss-post" => %{
          "displayName" => "Swiss Post",
          "selectable" => true,
          "tracking" => %{
            "refresh" => %{
              "minMinutes" => 30,
              "outForDeliveryMinutes" => 5,
              "afterFailureMinutes" => 45
            }
          }
        }
      })
    end)

    assert :ok = Engine.load_catalog()
    assert Engine.success_floor_seconds("swiss-post", "in_transit") == 1_800
    assert Engine.success_floor_seconds("swiss-post", "out_for_delivery") == 600
    assert Engine.failure_floor_seconds("swiss-post", "out_for_delivery") == 2_700
  end
end
