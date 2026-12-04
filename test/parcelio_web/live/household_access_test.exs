defmodule ParcelioWeb.HouseholdAccessTest do
  use ParcelioWeb.ConnCase

  import Parcelio.AccountsFixtures
  import Phoenix.LiveViewTest
  alias Parcelio.Tracking
  alias Parcelio.Accounts.{Household, Scope}

  test "first-run accepts a sealed setup link then lands on authenticated onboarding", %{
    conn: conn
  } do
    assert {:error, {:redirect, %{to: "/setup"}}} = live(conn, ~p"/users/log-in")
    assert get(conn, ~p"/household/accept/setup").status == 410
    assert {:ok, token} = Household.issue_setup()
    page = get(conn, ~p"/setup")
    assert page.status == 200

    assert LazyHTML.from_document(page.resp_body)
           |> LazyHTML.query("#setup-command")
           |> Enum.count() == 1

    exchanged =
      conn
      |> post(~p"/household/link/setup", %{"sealed_key" => seal(token)})

    assert redirected_to(exchanged) == ~p"/household/accept/setup"
    assert get_resp_header(exchanged, "referrer-policy") == ["no-referrer"]
    form = exchanged |> recycle() |> get(~p"/household/accept/setup")
    assert form.status == 200

    assert LazyHTML.from_document(form.resp_body)
           |> LazyHTML.query(
             "#household-account-form #toggle-join-password[aria-controls='join-password']"
           )
           |> Enum.count() == 1

    result =
      form
      |> recycle()
      |> post(~p"/household/accept/setup", %{
        "user" => %{
          "display_name" => "Alex",
          "email" => "alex@example.com",
          "password" => valid_user_password(),
          "password_confirmation" => valid_user_password()
        }
      })

    assert redirected_to(result) == ~p"/welcome"
    assert {:ok, view, _} = live(recycle(result), ~p"/welcome")
    assert has_element?(view, "#household-onboarding")
    assert {:error, :initialized} = Household.issue_setup()
  end

  test "an invalid invitation exchange lands away from the link route", %{conn: conn} do
    exchanged = post(conn, ~p"/household/link/invitation", %{"sealed_key" => seal("bad token")})

    assert redirected_to(exchanged) == ~p"/household/accept/invitation"
    invalid = exchanged |> recycle() |> get(~p"/household/accept/invitation")
    assert invalid.status == 410

    assert invalid.resp_body
           |> LazyHTML.from_document()
           |> LazyHTML.query_by_id("enter-backup-code")
           |> LazyHTML.attribute("href") == [~p"/household/link/invitation"]
  end

  test "members cannot open administration or craft invitation events", %{conn: conn} do
    admin = user_fixture()
    member = user_fixture(%{role: :member})
    conn = log_in_user(conn, member)
    assert {:ok, view, _} = live(conn, ~p"/settings/household")
    refute has_element?(view, "#invite-member")
    refute has_element?(view, "#household-invitations")
    refute has_element?(view, "#members-#{admin.id} .household-identity p")
    render_submit(view, "invite", %{"invite" => %{"email" => "test@example.com"}})
    assert Household.invitations(Scope.for_user(admin)) == []

    assert {:error, {:redirect, %{to: "/settings"}}} =
             live(conn, ~p"/settings/delivery-intelligence/connection")

    assert conn
           |> delete(~p"/users/delivery-intelligence/key")
           |> response(403) =~ "household administrator"
  end

  test "private links and crafted shared parcel mutations are denied, including to administrators",
       %{conn: conn} do
    owner = user_fixture(%{role: :member})
    admin = user_fixture()
    reader = user_fixture(%{role: :member})
    scope = Scope.for_user(owner)

    {:ok, private} =
      Tracking.create(scope, %{tracking_number: "INVISIBLE123", name: "Hidden scanner"})

    {:ok, shared} =
      Tracking.create(scope, %{
        tracking_number: "SHARED456",
        name: "Shared scanner",
        visibility: :household
      })

    admin_conn = log_in_user(conn, admin)
    reader_conn = log_in_user(conn, reader)

    assert {:error, {:live_redirect, %{to: "/"}}} = live(admin_conn, ~p"/parcels/#{private.id}")
    assert {:error, {:live_redirect, %{to: "/"}}} = live(reader_conn, ~p"/parcels/#{private.id}")

    assert {:error, {:live_redirect, %{to: "/"}}} =
             live(reader_conn, ~p"/parcels/#{shared.id}/edit")

    assert {:ok, overview, _} = live(reader_conn, ~p"/")
    assert has_element?(overview, "#shipment-#{shared.id}")
    refute has_element?(overview, "#shipment-#{private.id}")
    overview |> element("#shipment-scope-mine") |> render_click()
    refute has_element?(overview, "#shipment-#{shared.id}")
    overview |> element("#shipment-scope-household") |> render_click()
    assert has_element?(overview, "#shipment-#{shared.id}")

    assert {:ok, crafted, _} = live(reader_conn, ~p"/parcels/#{shared.id}")
    refute has_element?(crafted, "#refresh-parcel")
    assert {:error, {:live_redirect, %{to: "/"}}} = render_click(crafted, "archive", %{})
    assert is_nil(Tracking.get_owned(scope, shared.id).archived_at)

    assert {:ok, open_record, _} = live(reader_conn, ~p"/parcels/#{shared.id}")
    open_record |> element("#toggle-parcel-follow") |> render_click()
    assert has_element?(open_record, "#parcel-preferences")

    assert {:ok, _} = Tracking.update(scope, shared.id, %{visibility: :private})
    assert_redirect(open_record, ~p"/")
    refute has_element?(overview, "#shipment-#{shared.id}")
    assert Tracking.counts(Scope.for_user(reader)).active == 0
    assert Tracking.list(Scope.for_user(admin), :active, "INVISIBLE123") == []
    assert Tracking.counts(scope).active == 2
  end

  defp seal(token) do
    key = ParcelioWeb.DeliveryCredentialController.form_public_key() |> Base.decode64!()

    {:SubjectPublicKeyInfo, key, :not_encrypted}
    |> :public_key.pem_entry_decode()
    |> then(
      &:public_key.encrypt_public(token, &1,
        rsa_padding: :rsa_pkcs1_oaep_padding,
        rsa_oaep_md: :sha256,
        rsa_mgf1_md: :sha256,
        rsa_oaep_label: "parcelio/household-link/v1"
      )
    )
    |> Base.encode64()
  end
end
