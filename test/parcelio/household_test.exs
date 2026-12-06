defmodule Parcelio.HouseholdTest do
  use Parcelio.DataCase

  import Parcelio.AccountsFixtures
  alias Parcelio.{Accounts, DeliveryIntelligence, Repo, Tracking}
  alias Parcelio.Accounts.{Access, Household, HouseholdLink, HouseholdState, OIDC, Scope, User}
  alias Parcelio.Accounts.OIDC.Identity
  alias Parcelio.DeliveryIntelligence.{Settings, SharedProvider, Usage}

  test "setup stores a digest, replaces unused links, and stays closed after user deletion" do
    assert Household.setup_available?()
    assert {:ok, previous} = Household.issue_setup()
    assert {:ok, setup} = Household.issue_setup()
    assert {:error, :invalid_link} = Household.exchange(:setup, previous)
    assert {:error, :invalid_link} = Household.exchange(:setup, "wrong")
    assert {:ok, digest} = Household.exchange(:setup, setup)
    assert Repo.one!(HouseholdLink).digest == digest
    refute digest == setup

    assert {:ok, admin} = Household.register(:setup, digest, registration("alex@example.com"))
    assert admin.role == :administrator
    assert admin.display_name == "Alex"
    refute Household.setup_available?()

    assert {:error, :invalid_link} =
             Household.register(:setup, digest, registration("next@example.com"))

    assert {:error, :initialized} = Household.issue_setup()
    assert {:ok, _} = Repo.delete(admin)
    assert {:error, :initialized} = Household.issue_setup()
  end

  test "missing instance state is a database failure" do
    Repo.delete_all(HouseholdState)
    assert_raise Ecto.NoResultsError, fn -> Household.issue_setup() end
    assert Repo.aggregate(Accounts.User, :count) == 0
  end

  test "expiry, revocation, intended email, and existing account checks are enforced" do
    admin = recent_administrator()
    member = member_scope()
    assert {:error, :forbidden} = Household.invite(member, "")
    assert {:ok, expired} = Household.invite(admin, "")
    link = Repo.one!(HouseholdLink)

    Repo.update!(
      Ecto.Changeset.change(link, expires_at: DateTime.add(DateTime.utc_now(:second), -1))
    )

    assert {:error, :invalid_link} = Household.exchange(:invitation, expired)
    assert Household.invitations(admin) == []

    assert {:ok, token} = Household.invite(admin, " MIA@example.com ")
    assert {:ok, old_digest} = Household.exchange(:invitation, token)
    assert [%{id: link_id}] = Household.invitations(admin)
    assert {:ok, replacement} = Household.change_invitation(admin, link_id, :replace)

    assert {:error, :invalid_link} =
             Household.register(:invitation, old_digest, registration("mia@example.com"))

    assert {:ok, digest} = Household.exchange(:invitation, replacement)

    assert {:error, mismatch} =
             Household.register(:invitation, digest, registration("other@example.com"))

    assert errors_on(mismatch).email

    assert {:error, duplicate} =
             Household.register(:invitation, digest, registration(member.user.email))

    assert errors_on(duplicate).email
    assert {:ok, mia} = Household.register(:invitation, digest, registration("MIA@example.com"))
    assert mia.role == :member
    assert Household.invitations(admin) == []

    assert {:ok, open} = Household.invite(admin, "")
    assert {:ok, open_digest} = Household.exchange(:invitation, open)

    assert {:error, duplicate} =
             Household.register(:invitation, open_digest, registration(mia.email))

    assert errors_on(duplicate).email
    assert [%{id: link_id}] = Household.invitations(admin)
    assert {:ok, :revoked} = Household.change_invitation(admin, link_id, :revoke)
    assert {:error, :invalid_link} = Household.exchange(:invitation, open)
  end

  test "recovery requires recent admin authentication and invalidates credentials and other links" do
    admin = recent_administrator()
    member = member_scope()
    token = Accounts.generate_user_session_token(member.user)
    access_identity = {"https://example.cloudflareaccess.com", "household-member"}
    assert {:ok, _} = Access.change_link(member, token, valid_user_password(), access_identity)

    subscription =
      Repo.insert!(%Parcelio.Notifications.Subscription{
        user_id: member.user.id,
        endpoint: "https://push.example.test/household",
        auth: "test",
        p256dh: "test",
        label: "Browser"
      })

    identity =
      Repo.insert!(%Identity{
        user_id: member.user.id,
        issuer: "https://idp.example.test",
        subject: "external-test-user"
      })

    old_auth = %{admin.user | authenticated_at: DateTime.add(DateTime.utc_now(), -601)}

    assert {:error, :recent_authentication} = Household.invite(Scope.for_user(old_auth), "")

    assert {:error, :recent_authentication} =
             Household.change_invitation(Scope.for_user(old_auth), 1, :replace)

    assert {:error, :recent_authentication} =
             Household.issue_recovery(Scope.for_user(old_auth), member.user.id)

    assert {:error, :forbidden} = Household.issue_recovery(member, admin.user.id)
    assert {:ok, first} = Household.issue_recovery(admin, member.user.id)
    assert {:ok, second} = Household.issue_recovery(admin, member.user.id)
    assert {:error, :invalid_link} = Household.exchange(:recovery, first)
    assert {:ok, digest} = Household.exchange(:recovery, second)
    attrs = %{password: "Replacement password", password_confirmation: "Replacement password"}

    assert {:ok, {updated, [%{account_id: account_id}], nil}} =
             Household.reset_password(digest, attrs)

    assert account_id == member.user.id
    assert updated.id == member.user.id
    refute Accounts.get_user_by_session_token(token)
    refute Repo.get(Identity, identity.id)
    refute Access.linked_user(access_identity)
    refute Repo.get(Parcelio.Notifications.Subscription, subscription.id)
    refute Accounts.get_user_by_email_and_password(member.user.email, valid_user_password())

    assert Accounts.get_user_by_email_and_password(member.user.email, attrs.password).id ==
             updated.id

    assert {:error, :invalid_link} = Household.reset_password(digest, attrs)
    assert {:error, :not_found} = Household.recover_administrator(member.user.email)
    assert {:ok, console_link} = Household.recover_administrator(admin.user.email)
    assert {:ok, _} = Household.exchange(:recovery, console_link)
  end

  test "recovery issues a short-lived relink credential for an OIDC-required account" do
    admin = recent_administrator()
    member = member_scope()
    previous = Application.get_env(:parcelio, :oidc_required_emails, [])
    Application.put_env(:parcelio, :oidc_required_emails, [member.user.email])
    on_exit(fn -> Application.put_env(:parcelio, :oidc_required_emails, previous) end)

    assert {:ok, link} = Household.issue_recovery(admin, member.user.id)
    assert {:ok, digest} = Household.exchange(:recovery, link)
    attrs = %{password: "Replacement password", password_confirmation: "Replacement password"}

    assert {:ok, {_user, [%{account_id: id}], recovery}} =
             Household.reset_password(digest, attrs)

    assert id == member.user.id
    assert byte_size(recovery) == 43
    assert OIDC.recovery_user(recovery).id == member.user.id
    refute Accounts.generate_user_session_token(member.user)
  end

  test "disabling pauses work, revokes sessions, and removal transfers only shared parcels" do
    admin = recent_administrator()
    member = member_scope()
    recipient = member_scope()
    member_token = Accounts.generate_user_session_token(member.user)
    assert {:error, :last_administrator} = Household.change_member(admin, admin.user.id, :disable)
    assert {:error, :last_administrator} = Household.change_member(admin, admin.user.id, :demote)
    assert {:error, :disable_first} = Household.change_member(admin, member.user.id, :remove)

    old_session = Accounts.generate_user_session_token(recipient.user)
    assert {:ok, promoted} = Household.change_member(admin, recipient.user.id, :promote)
    assert promoted.role == :administrator
    refute Accounts.get_user_by_session_token(old_session)
    refute Accounts.generate_user_session_token(recipient.user, old_session, :renew)
    assert {:ok, demoted} = Household.change_member(admin, recipient.user.id, :demote)
    assert demoted.role == :member

    {:ok, private} = Tracking.create(member, %{tracking_number: "MEMBERPRIVATE1"})

    {:ok, shared} =
      Tracking.create(member, %{tracking_number: "MEMBERSHARED1", visibility: :household})

    assert {:ok, _} = Tracking.follow(recipient, shared.id, true)
    assert {:ok, _} = Household.change_member(admin, member.user.id, :disable)
    refute Accounts.get_user_by_session_token(member_token)
    refute Accounts.get_user_by_email_and_password(member.user.email, valid_user_password())
    assert Tracking.get(member, shared.id) == nil
    assert Tracking.get(admin, private.id) == nil
    assert {:ok, nil} = Tracking.Refresh.claim_next()
    assert :idle = DeliveryIntelligence.Work.run_next()

    assert {:ok, _} = Household.change_member(admin, member.user.id, :enable)
    assert Tracking.get(member, private.id)
    refute Accounts.get_user_by_session_token(member_token)
    assert {:ok, _} = Household.change_member(admin, member.user.id, :disable)
    assert {:ok, _} = Household.change_member(admin, member.user.id, :remove, recipient.user.id)
    refute Repo.get(Tracking.Parcel, private.id)
    refute Repo.get(User, member.user.id)
    assert Tracking.get_owned(recipient, shared.id)
    refute Repo.get_by(Tracking.Follow, parcel_id: shared.id, user_id: recipient.user.id)
  end

  test "private updates stay account-scoped and tracking numbers can repeat across accounts" do
    owner = member_scope()
    viewer = member_scope()
    Tracking.subscribe(viewer)

    assert {:ok, parcel} = Tracking.create(owner, %{tracking_number: "SAME12345"})
    refute_receive {:parcel_changed, _}, 20
    refute_received :household_parcels_changed
    assert Tracking.get(viewer, parcel.id) == nil

    assert {:ok, second} = Tracking.create(viewer, %{tracking_number: "SAME12345"})
    second_id = second.id
    assert_receive {:parcel_changed, ^second_id}
    assert {:ok, _} = Tracking.update(owner, parcel.id, %{visibility: :household})
    assert_receive :household_parcels_changed
    assert Tracking.counts(viewer).active == 2
    assert Tracking.counts(viewer, "household").active == 1
    assert Tracking.counts(viewer, "mine").active == 1
  end

  test "an old credential is dormant until moved and shared limits cover independent consents" do
    admin = recent_administrator()
    member = member_scope()
    other = member_scope()
    key = "sk-fixture-legacy-credential"
    assert {:ok, encrypted} = Settings.seal(admin.user.id, key)
    Repo.insert!(%Settings{user_id: admin.user.id, key_ciphertext: encrypted, daily_limit: 1})
    refute DeliveryIntelligence.settings(member).key_configured?
    assert {:error, :forbidden} = DeliveryIntelligence.move_legacy_openai_key(member)
    assert {:error, :forbidden} = DeliveryIntelligence.save_key(member, key)

    assert {:error, :forbidden} =
             DeliveryIntelligence.save_settings(member, %{"daily_limit" => 1000})

    assert {:ok, _} = DeliveryIntelligence.move_legacy_openai_key(admin)
    assert Settings.open(SharedProvider.get()) == {:ok, key}
    refute DeliveryIntelligence.personal_configuration(admin.user.id).key_ciphertext
    assert DeliveryIntelligence.settings(member).usage == nil
    assert DeliveryIntelligence.settings(member).config.key_ciphertext == nil

    assert {:ok, _} =
             DeliveryIntelligence.save_settings(member, %{"mode" => "ai", "consent" => true})

    refute Settings.consent?(DeliveryIntelligence.configuration(other.user.id))
    now = Tracking.now()
    provider = SharedProvider.get()
    assert {:ok, _} = provider |> Ecto.Changeset.change(verified_at: now) |> Repo.update()
    config = DeliveryIntelligence.configuration(member.user.id)
    assert {:ok, request} = Usage.reserve(config, "assessment", "{}", now)
    Usage.finish(request, {:ok, %{}}, %{input_tokens: 10, output_tokens: 10}, now)

    assert {:ok, _} =
             DeliveryIntelligence.save_settings(other, %{"mode" => "ai", "consent" => true})

    assert {:error, :daily_limit} =
             Usage.reserve(
               DeliveryIntelligence.configuration(other.user.id),
               "assessment",
               "{}",
               now
             )

    assert {:ok, _} =
             DeliveryIntelligence.save_settings(member, %{"consent" => false, "mode" => "local"})

    assert {:error, :configuration_changed} = Usage.authorized(config, "assessment", nil)
    assert {:ok, _} = DeliveryIntelligence.disable_provider(admin)
    assert DeliveryIntelligence.assessment_configuration(other.user.id).mode == :local
    assert {:ok, _} = Household.change_member(admin, member.user.id, :disable)
    assert {:ok, _} = Household.change_member(admin, member.user.id, :remove)
    assert DeliveryIntelligence.settings(admin).usage.daily == 1
  end

  test "withdrawing an issuer also invalidates grants already opened by another browser" do
    issuer = recent_administrator()
    owner = recent_administrator()
    member = member_scope()
    {:ok, invitation} = Household.invite(issuer, "")
    {:ok, digest} = Household.exchange(:invitation, invitation)
    {:ok, recovery} = Household.issue_recovery(issuer, member.user.id)
    {:ok, recovery_digest} = Household.exchange(:recovery, recovery)
    assert {:ok, _} = Household.change_member(owner, issuer.user.id, :demote)
    refute Household.form_link(:invitation, digest)
    refute Household.form_link(:recovery, recovery_digest)
  end

  defp recent_administrator do
    Scope.for_user(%{user_fixture() | authenticated_at: DateTime.utc_now(:second)})
  end

  defp member_scope, do: Scope.for_user(user_fixture(%{role: :member}))

  defp registration(email) do
    %{
      email: email,
      display_name: "Alex",
      password: valid_user_password(),
      password_confirmation: valid_user_password(),
      role: :administrator
    }
  end
end
