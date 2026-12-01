defmodule Parcelio.AccountsFixtures do
  import Ecto.Query
  alias Parcelio.Accounts
  alias Parcelio.Accounts.Scope

  def unique_user_email, do: "user#{System.unique_integer([:positive])}@example.com"
  def valid_user_password, do: "A test password only"

  def user_fixture(attrs \\ %{}) do
    defaults = %{email: unique_user_email(), password: valid_user_password()}
    role = Map.get(attrs, :role, :administrator)

    {:ok, user} =
      %Accounts.User{role: role}
      |> Accounts.User.email_changeset(Map.merge(defaults, attrs))
      |> Accounts.User.password_changeset(Map.merge(defaults, attrs))
      |> Accounts.User.confirm_changeset()
      |> Parcelio.Repo.insert()

    user
  end

  def user_scope_fixture, do: Scope.for_user(user_fixture())

  def override_token_authenticated_at(token, timestamp) do
    Parcelio.Repo.update_all(
      from(t in Accounts.UserToken, where: t.token == ^token),
      set: [authenticated_at: timestamp]
    )
  end

  def offset_user_token(token, amount, unit) do
    timestamp = DateTime.add(DateTime.utc_now(:second), amount, unit)

    Parcelio.Repo.update_all(
      from(t in Accounts.UserToken, where: t.token == ^token),
      set: [inserted_at: timestamp, authenticated_at: timestamp]
    )
  end
end
