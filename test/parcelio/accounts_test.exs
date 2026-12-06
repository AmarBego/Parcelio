defmodule Parcelio.AccountsTest do
  use Parcelio.DataCase

  import Parcelio.AccountsFixtures
  alias Parcelio.Accounts

  test "provisions a local password account with case-insensitive lookup" do
    user = user_fixture(%{email: "Local@Test.Example"})
    assert user.email == "local@test.example"
    assert user.hashed_password != valid_user_password()

    assert Accounts.get_user_by_email_and_password("LOCAL@Test.Example", valid_user_password()).id ==
             user.id

    refute Accounts.get_user_by_email_and_password(user.email, "incorrect")
  end

  test "blocks duplicate addresses and short passwords" do
    user = user_fixture()

    assert {:error, duplicate} =
             register(%{email: user.email, password: valid_user_password()})

    assert errors_on(duplicate).email

    assert {:error, invalid} =
             register(%{email: unique_user_email(), password: "short"})

    assert errors_on(invalid).password
  end

  test "a password change expires every session and accepts only the new password" do
    user = user_fixture()
    first = Accounts.generate_user_session_token(user)
    second = Accounts.generate_user_session_token(user)

    assert {:ok, {updated, tokens}} =
             Accounts.update_user_password(
               Accounts.Scope.for_user(user),
               %{password: "A replacement password"},
               first
             )

    assert tokens == [%{account_id: user.id}]
    refute Accounts.get_user_by_session_token(first)
    refute Accounts.get_user_by_session_token(second)
    refute Accounts.get_user_by_email_and_password(user.email, valid_user_password())

    assert Accounts.get_user_by_email_and_password(user.email, "A replacement password").id ==
             updated.id
  end

  test "a password change requires a live session belonging to the account" do
    scope = user_scope_fixture()
    live = Accounts.generate_user_session_token(scope.user)
    revoked = Accounts.generate_user_session_token(scope.user)
    Accounts.delete_user_session_token(revoked)
    other = Accounts.generate_user_session_token(user_fixture())

    for token <- [revoked, other] do
      assert {:error, :stale} =
               Accounts.update_user_password(scope, %{password: "A replacement password"}, token)
    end

    assert Accounts.get_user_by_session_token(live)
    assert Accounts.get_user_by_email_and_password(scope.user.email, valid_user_password())
  end

  test "rejects unsupported bcrypt input before creating or checking a hash" do
    user = user_fixture()

    for password <- [valid_user_password() <> <<0>>, String.duplicate("é", 37)] do
      changeset = Accounts.User.password_changeset(%Accounts.User{}, %{password: password})
      refute changeset.valid?
      refute Ecto.Changeset.get_change(changeset, :hashed_password)
      refute Accounts.User.valid_password?(user, password)
      refute Accounts.User.valid_password?(nil, password)
      refute Accounts.get_user_by_email_and_password(user.email, password)
      refute Accounts.get_user_by_email_and_password("unknown@example.test", password)
    end
  end

  test "an unknown well-formed pairing code uses only a lookup" do
    ref = make_ref()
    owner = self()

    :telemetry.attach(
      ref,
      [:parcelio, :repo, :query],
      fn _, _, meta, _ ->
        send(owner, {:pairing_query, meta.query})
      end,
      nil
    )

    try do
      nonce = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
      assert {:error, :invalid_pairing} = Accounts.MobileDevices.exchange(nonce, nonce)
      assert_receive {:pairing_query, "SELECT" <> _}
      refute_received {:pairing_query, _}
    after
      :telemetry.detach(ref)
    end
  end

  test "new passwords require 15 characters and pass the local common-password check" do
    for password <- ["Fourteen chars", "PasswordPassword"] do
      assert {:error, changeset} = register(%{email: unique_user_email(), password: password})
      assert errors_on(changeset).password
    end
  end

  test "pruning removes expired browser and recovery credentials and preserves current logins" do
    user = user_fixture()
    old = Accounts.generate_user_session_token(user)
    current = Accounts.generate_user_session_token(user)
    offset_user_token(old, -15, :day)
    recovery = Accounts.OIDC.issue_recovery(user)

    Accounts.UserToken
    |> Repo.get_by!(context: "oidc_recovery")
    |> Ecto.Changeset.change(
      inserted_at: DateTime.add(DateTime.utc_now(:second), -11 * 60, :second)
    )
    |> Repo.update!()

    assert {2, _} = Accounts.prune_expired_sessions()
    assert Accounts.get_user_by_session_token(current)
    refute Accounts.OIDC.recovery_user(recovery)
  end

  defp register(attrs) do
    attrs = Map.merge(attrs, %{display_name: "Test User", password_confirmation: attrs.password})
    %Accounts.User{} |> Accounts.User.registration_changeset(attrs) |> Repo.insert()
  end
end
