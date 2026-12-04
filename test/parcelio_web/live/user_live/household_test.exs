defmodule ParcelioWeb.UserLive.HouseholdTest do
  use ParcelioWeb.ConnCase

  import Parcelio.AccountsFixtures
  import Phoenix.LiveViewTest

  alias Parcelio.Accounts
  alias Parcelio.Accounts.{Household, Scope}

  setup %{conn: conn} do
    administrator = user_fixture()
    member = user_fixture(%{role: :member})
    %{conn: log_in_user(conn, administrator), administrator: administrator, member: member}
  end

  test "confirmation precedes account changes and removal has an explicit parcel choice", %{
    conn: conn,
    administrator: administrator,
    member: member
  } do
    {:ok, view, _} = live(conn, ~p"/settings/household")
    assert has_element?(view, "table #household-member-list #members-#{member.id}")
    assert has_element?(view, "#member-actions-#{member.id}[popovertarget]")
    refute has_element?(view, "#member-disable-#{administrator.id}")
    refute has_element?(view, "#member-demote-#{administrator.id}")

    view |> element("#member-disable-#{member.id}") |> render_click()
    assert has_element?(view, "#household-dialog[data-household-dialog=member_action]")
    assert Accounts.get_user_by_email(member.email).status == :active

    view |> element("#household-dialog-cancel") |> render_click()
    refute has_element?(view, "#confirm-household-action")

    view |> element("#member-disable-#{member.id}") |> render_click()
    view |> element("#confirm-household-action") |> render_click()
    assert has_element?(view, "#members-#{member.id} .household-status.is-disabled")
    assert has_element?(view, "#member-enable-#{member.id}")

    view |> element("#member-remove-#{member.id}") |> render_click()
    view |> form("#household-remove-form", removal: %{transfer_to: ""}) |> render_submit()
    assert has_element?(view, "#household-dialog-error")
    assert Accounts.get_user_by_email(member.email).status == :disabled

    view |> form("#household-remove-form", removal: %{transfer_to: "delete"}) |> render_submit()
    refute has_element?(view, "#members-#{member.id}")
    refute Accounts.get_user_by_email(member.email)
  end

  test "invitations can be replaced and revoked from their table row", %{
    conn: conn,
    administrator: administrator
  } do
    {:ok, view, _} = live(conn, ~p"/settings/household")
    assert has_element?(view, "#no-pending-invitations")
    view |> element("#invite-member") |> render_click()

    view
    |> form("#household-invite-form", invite: %{email: "guest@example.com"})
    |> render_submit()

    first = invitation_code(view)
    scope = Scope.for_user(administrator)
    assert [%{id: invitation_id}] = Household.invitations(scope)
    view |> element("#household-dialog-cancel") |> render_click()
    refute has_element?(view, "#household-new-link")

    view |> element("#invitation-replace-#{invitation_id}") |> render_click()
    assert {:ok, _} = Household.exchange(:invitation, first)
    view |> element("#confirm-household-action") |> render_click()
    second = invitation_code(view)
    assert {:error, :invalid_link} = Household.exchange(:invitation, first)
    assert [%{id: replacement_id}] = Household.invitations(scope)
    view |> element("#household-dialog-cancel") |> render_click()

    view |> element("#invitation-revoke-#{replacement_id}") |> render_click()
    view |> element("#confirm-household-action") |> render_click()
    assert {:error, :invalid_link} = Household.exchange(:invitation, second)
    assert has_element?(view, "#no-pending-invitations")
  end

  test "password confirmation returns to the same action without applying it", %{
    administrator: administrator,
    member: member
  } do
    conn =
      log_in_user(build_conn(), administrator,
        token_authenticated_at: DateTime.add(DateTime.utc_now(:second), -601)
      )

    {:ok, view, _} = live(conn, ~p"/settings/household")
    view |> element("#member-recovery-#{member.id}") |> render_click()
    assert has_element?(view, "#household-confirm-password")
    refute has_element?(view, "#confirm-household-action")

    params = %{
      confirm: "household",
      action: "recovery",
      member: to_string(member.id),
      user: %{password: valid_user_password()}
    }

    response = post(conn, ~p"/users/log-in", params)
    target = ~p"/settings/household?#{%{member: member.id, action: "recovery"}}"
    assert redirected_to(response) == target
    assert {:ok, view, _} = live(recycle(response), target)
    assert has_element?(view, "#confirm-household-action")
    refute has_element?(view, "#household-new-link")

    view |> element("#confirm-household-action") |> render_click()
    assert has_element?(view, "#household-new-link")
    assert has_element?(view, "#member-revoke_recovery-#{member.id}")

    assert value(view, "household-link-value") ==
             ParcelioWeb.HouseholdAccessController.link_url(:recovery)

    refute has_element?(view, "#invitation-backup")
    assert {:ok, _} = Household.exchange(:recovery, value(view, "household-code-value"))

    view |> element("#household-dialog-cancel") |> render_click()
    assert_patch(view, ~p"/settings/household")
  end

  defp invitation_code(view) do
    assert has_element?(view, "#share-household-invitation")
    assert has_element?(view, "#invitation-backup:not([open]) #copy-invitation-backup")
    link = value(view, "household-link-value")
    code = value(view, "household-code-value")
    address = value(view, "invitation-backup-address")
    assert address == ParcelioWeb.HouseholdAccessController.link_url(:invitation)
    uri = URI.parse(link)
    assert %{uri | query: nil, fragment: nil} == URI.parse(address)
    assert %{"code_part" => first} = URI.decode_query(uri.query)
    <<left::binary-size(16), right::binary-size(16)>> = Base.url_decode64!(code, padding: false)
    assert Base.decode16!(first, case: :lower) == left
    assert Base.decode16!(uri.fragment, case: :lower) == right
    refute String.contains?(link, code)
    assert {:error, :invalid_link} = Household.exchange(:invitation, first)
    assert {:error, :invalid_link} = Household.exchange(:invitation, uri.fragment)
    code
  end

  defp value(view, id) do
    [value] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query_by_id(id)
      |> LazyHTML.attribute("value")

    value
  end
end
