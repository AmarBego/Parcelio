defmodule Parcelio.Accounts do
  @moduledoc "Local accounts and database-backed sessions."

  import Ecto.Query
  alias Parcelio.Accounts.{HouseholdLink, Scope, SignInPolicy, User, UserToken}
  alias Parcelio.Repo

  def get_user_by_email(email),
    do: Repo.get_by(User, email: email |> String.trim() |> String.downcase())

  def get_user_by_email_and_password(email, password)
      when is_binary(email) and byte_size(email) in 1..640 do
    if User.supported_password?(password) do
      user = get_user_by_email(email)
      if User.valid_password?(user, password) and match?(%User{status: :active}, user), do: user
    end
  end

  def get_user_by_email_and_password(_, _), do: nil

  def active_user(%Scope{user: %User{id: id}}), do: Repo.get_by(User, id: id, status: :active)
  def active_user(_), do: nil

  def save_display_name(scope, name) when is_binary(name) do
    with %User{} = user <- active_user(scope) do
      user
      |> Ecto.Changeset.cast(%{"display_name" => String.trim(name)}, [:display_name])
      |> Ecto.Changeset.validate_length(:display_name, max: 80)
      |> Repo.update()
    end
  end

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

  def revoke_issued_grants(user_id) do
    Repo.update_all(from(u in User, where: u.id == ^user_id), inc: [grant_generation: 1])
    Repo.delete_all(from l in HouseholdLink, where: l.issuer_id == ^user_id)
  end

  def revoke_credentials(user_id) do
    revoke_issued_grants(user_id)
    sessions = session_query(user_id)
    Repo.delete_all(sessions)
    Repo.delete_all(from s in Parcelio.Notifications.Subscription, where: s.user_id == ^user_id)
    Repo.delete_all(from l in HouseholdLink, where: l.user_id == ^user_id and l.kind == :recovery)
    [%{account_id: user_id}]
  end

  def revoke_browser_sessions(user_id) do
    query = from t in session_query(user_id), where: t.context in ["session", "retired_session"]
    Repo.delete_all(query)
    [%{account_id: user_id}]
  end

  def prune_expired_sessions do
    expired =
      from t in UserToken,
        where:
          (t.context == "session" and t.inserted_at <= ago(14, "day")) or
            (t.context in ["retired_session", "session"] and t.family_started_at <= ago(30, "day")) or
            (t.context == "mobile_session" and t.inserted_at <= ago(90, "day")) or
            (t.context == "mobile_pairing" and t.inserted_at <= ago(5, "minute")) or
            (t.context == "oidc_recovery" and t.inserted_at <= ago(10, "minute")),
        limit: 200,
        select: t.id

    Repo.delete_all(from t in UserToken, where: t.id in subquery(expired))
  end

  defp session_query(user_id), do: from(t in UserToken, where: t.user_id == ^user_id)

  @doc "Rechecks the initiating browser session and its current sign-in policy inside a security change."
  def user_for_security_change(%Scope{user: %User{id: id, hashed_password: hash}}, token) do
    with {%User{id: ^id, hashed_password: ^hash} = user, _} <- get_user_by_session_token(token),
         true <- SignInPolicy.fresh_for_changes?(Scope.for_user(user)) do
      user
    else
      _ -> nil
    end
  end

  def user_for_security_change(_, _), do: nil

  def update_user_password(%Scope{user: user} = scope, attrs, session) do
    changeset = User.password_changeset(user, attrs)

    Repo.transact(
      fn ->
        with %User{} <- user_for_security_change(scope, session),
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

  def generate_user_session_token(user, previous \\ nil, mode \\ :login) do
    {token, record} = UserToken.build_session_token(user)

    record =
      case mode do
        {:access, _} -> %{record | auth_method: "access"}
        {:oidc, _, _} -> %{record | auth_method: "oidc", auth_acr: user.auth_acr}
        :renew -> %{record | auth_method: user.auth_method, auth_acr: user.auth_acr}
        :login -> record
      end

    Repo.transact(
      fn ->
        with %User{status: :active, hashed_password: hash, role: role}
             when hash == user.hashed_password and role == user.role <- Repo.get(User, user.id),
             true <- valid_login?(user.id, mode),
             true <-
               Parcelio.Accounts.SignInPolicy.allowed?(
                 user.email,
                 record.auth_method,
                 record.auth_acr
               ),
             {:ok, record} <- rotate_parent(record, previous, mode) do
          Repo.insert!(record)
          {:ok, token}
        else
          {:current, current} -> {:ok, current}
          _ -> {:error, :stale}
        end
      end,
      mode: :immediate
    )
    |> case do
      {:ok, current} -> current
      {:error, :stale} -> nil
    end
  end

  defp valid_login?(id, {:access, identity}),
    do: match?(%User{id: ^id}, Parcelio.Accounts.Access.linked_user(identity))

  defp valid_login?(id, {:oidc, config, subject}),
    do: Parcelio.Accounts.OIDC.linked_user?(id, config, subject)

  defp valid_login?(_, mode), do: mode in [:login, :renew]

  defp rotate_parent(record, nil, mode) when mode != :renew, do: {:ok, record}

  defp rotate_parent(record, previous, mode) when is_binary(previous) do
    with {user, _} when user.id == record.user_id <- get_user_by_session_token(previous) do
      parent = Repo.get_by!(UserToken, token: previous, context: "session")
      Repo.update!(Ecto.Changeset.change(parent, context: "retired_session"))

      {:ok,
       %{
         record
         | session_family: parent.session_family,
           family_started_at: parent.family_started_at
       }}
    else
      _ when mode == :renew ->
        # A concurrent request may already have rotated this browser's cookie.
        query =
          from old in UserToken,
            join: current in UserToken,
            on: current.session_family == old.session_family,
            where:
              old.token == ^previous and old.context == "retired_session" and
                current.user_id == ^record.user_id and current.context == "session" and
                current.inserted_at > ago(10, "second"),
            select: current

        case Repo.one(query) do
          %UserToken{authenticated_at: at, token: token} when at == record.authenticated_at ->
            {:current, token}

          _ ->
            {:error, :stale}
        end

      _ ->
        {:error, :stale}
    end
  end

  def get_user_by_session_token(token) when is_binary(token) and byte_size(token) == 32 do
    {:ok, query} = UserToken.verify_session_token_query(token)

    case Repo.one(query) do
      {user, _} = result ->
        if Parcelio.Accounts.SignInPolicy.allowed?(user.email, user.auth_method, user.auth_acr),
          do: result

      _ ->
        nil
    end
  end

  def get_user_by_session_token(_), do: nil

  def delete_user_session_token(token) do
    {:ok, sessions} =
      Repo.transact(
        fn ->
          case Repo.one(
                 from t in UserToken,
                   where: t.token == ^token and t.context in ["session", "retired_session"],
                   select: t.session_family
               ) do
            nil ->
              {:ok, []}

            family ->
              query = from t in UserToken, where: t.session_family == ^family

              active =
                Repo.all(
                  from t in query, where: t.context == "session", select: %{token: t.token}
                )

              Repo.delete_all(query)
              {:ok, active}
          end
        end,
        mode: :immediate
      )

    sessions
  end
end
