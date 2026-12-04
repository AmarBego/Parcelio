defmodule Parcelio.Accounts do
  @moduledoc "Local accounts and database-backed sessions."

  import Ecto.Query
  alias Parcelio.Accounts.{HouseholdLink, Scope, User, UserToken}
  alias Parcelio.Repo

  def get_user_by_email(email),
    do: Repo.get_by(User, email: email |> String.trim() |> String.downcase())

  def get_user_by_email_and_password(email, password)
      when is_binary(email) and is_binary(password) do
    user = get_user_by_email(email)
    if User.valid_password?(user, password) and match?(%User{status: :active}, user), do: user
  end

  def active_user(%Scope{user: %User{id: id}}), do: Repo.get_by(User, id: id, status: :active)
  def active_user(_), do: nil

  def save_accent(scope, color) when is_binary(color) do
    with true <- Regex.match?(~r/\A#[0-9a-f]{6}\z/, color),
         %User{} = user <- active_user(scope) do
      user |> Ecto.Changeset.change(accent_color: color) |> Repo.update()
    else
      _ -> {:error, :invalid_color}
    end
  end

  def administrator?(scope), do: match?(%User{role: :administrator}, active_user(scope))

  def recent_authentication?(%Scope{user: %User{authenticated_at: %DateTime{} = at}}) do
    DateTime.diff(DateTime.utc_now(), at, :second) in 0..600
  end

  def recent_authentication?(_), do: false

  def revoke_credentials(user_id) do
    sessions = session_query(user_id)
    tokens = Repo.all(sessions)
    Repo.delete_all(sessions)
    Repo.delete_all(from s in Parcelio.Notifications.Subscription, where: s.user_id == ^user_id)
    Repo.delete_all(from l in HouseholdLink, where: l.user_id == ^user_id and l.kind == :recovery)
    tokens
  end

  def sessions(user_id), do: Repo.all(session_query(user_id))
  defp session_query(user_id), do: from(t in UserToken, where: t.user_id == ^user_id)

  def update_user_password(user, attrs) do
    changeset = User.password_changeset(user, attrs)

    Repo.transact(
      fn ->
        with %User{status: :active, hashed_password: hash} when hash == user.hashed_password <-
               Repo.get(User, user.id),
             {:ok, user} <- Repo.update(changeset) do
          {:ok, {user, revoke_credentials(user.id)}}
        else
          {:error, _} = error -> error
          _ -> {:error, :stale}
        end
      end,
      mode: :immediate
    )
  end

  def generate_user_session_token(user) do
    {token, record} = UserToken.build_session_token(user)

    Repo.transact(
      fn ->
        case Repo.get(User, user.id) do
          %User{status: :active, hashed_password: hash} when hash == user.hashed_password ->
            Repo.insert!(record)
            {:ok, token}

          _ ->
            {:error, :stale}
        end
      end,
      mode: :immediate
    )
    |> case do
      {:ok, token} -> token
      {:error, :stale} -> nil
    end
  end

  def get_user_by_session_token(token) do
    {:ok, query} = UserToken.verify_session_token_query(token)
    Repo.one(query)
  end

  def delete_user_session_token(token) do
    Repo.delete_all(from t in UserToken, where: t.token == ^token and t.context == "session")
    :ok
  end
end
