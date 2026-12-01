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

  test "recovery expires every session and accepts only the new password" do
    user = user_fixture()
    first = Accounts.generate_user_session_token(user)
    second = Accounts.generate_user_session_token(user)

    assert {:ok, {updated, tokens}} =
             Accounts.update_user_password(user, %{password: "A replacement password"})

    assert MapSet.new(tokens, & &1.token) == MapSet.new([first, second])
    refute Accounts.get_user_by_session_token(first)
    refute Accounts.get_user_by_session_token(second)
    refute Accounts.get_user_by_email_and_password(user.email, valid_user_password())

    assert Accounts.get_user_by_email_and_password(user.email, "A replacement password").id ==
             updated.id
  end

  defp register(attrs) do
    attrs = Map.merge(attrs, %{display_name: "Test User", password_confirmation: attrs.password})
    %Accounts.User{} |> Accounts.User.registration_changeset(attrs) |> Repo.insert()
  end
end
