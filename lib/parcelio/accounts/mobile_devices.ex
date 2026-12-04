defmodule Parcelio.Accounts.MobileDevices do
  @moduledoc "Single-use Android pairing codes and revocable per-device sessions."

  import Ecto.Query
  alias Parcelio.Accounts.{Scope, User, UserToken}
  alias Parcelio.Repo

  @pairing "mobile_pairing"
  @session "mobile_session"
  @pairing_minutes 5
  @session_days 90

  def valid_nonce?(value) when is_binary(value) and byte_size(value) == 43 do
    case Base.url_decode64(value, padding: false) do
      {:ok, bytes} -> encode(bytes) == value
      :error -> false
    end
  end

  def valid_nonce?(_), do: false

  def approve(%Scope{user: %User{} = user}, challenge, browser_token) do
    if valid_nonce?(challenge) and
         Parcelio.Accounts.SignInPolicy.allowed?(user.email, user.auth_method, user.auth_acr) do
      Repo.transact(
        fn ->
          case Parcelio.Accounts.get_user_by_session_token(browser_token) do
            {%User{id: id, hashed_password: hash} = session_user, _}
            when id == user.id and hash == user.hashed_password ->
              expired = DateTime.add(DateTime.utc_now(:second), -@pairing_minutes, :minute)

              from(t in UserToken,
                where: t.context == @pairing and t.inserted_at <= ^expired
              )
              |> Repo.delete_all()

              code = nonce()

              Repo.insert!(%{
                token(user.id, @pairing, digest([code, challenge]))
                | auth_method: session_user.auth_method,
                  auth_acr: session_user.auth_acr
              })

              {:ok, code}

            _ ->
              {:error, :unauthorized}
          end
        end,
        mode: :immediate
      )
    else
      {:error, :invalid_pairing}
    end
  end

  def exchange(code, verifier) do
    if valid_nonce?(code) and valid_nonce?(verifier) do
      pairing_digest = digest([code, encode(digest(verifier))])

      query =
        from t in UserToken,
          join: u in assoc(t, :user),
          where:
            t.context == @pairing and t.token == ^pairing_digest and
              t.inserted_at > ago(@pairing_minutes, "minute") and u.status == :active

      query = allowed_credentials(query)
      if Repo.exists?(query), do: redeem(query), else: {:error, :invalid_pairing}
    else
      {:error, :invalid_pairing}
    end
  end

  defp redeem(query) do
    Repo.transact(
      fn ->
        case Repo.one(query) do
          %UserToken{} = pairing ->
            Repo.delete!(pairing)
            credential = nonce()

            Repo.insert!(%{
              token(pairing.user_id, @session, digest(credential))
              | auth_method: pairing.auth_method,
                auth_acr: pairing.auth_acr
            })

            {:ok, credential}

          nil ->
            {:error, :invalid_pairing}
        end
      end,
      mode: :immediate
    )
  end

  def authenticate(credential) do
    if valid_nonce?(credential) do
      case Repo.one(
             from t in valid_sessions(),
               join: u in assoc(t, :user),
               where: t.token == ^digest(credential) and u.status == :active,
               select: {t.id, %{u | auth_method: t.auth_method, auth_acr: t.auth_acr}}
           ) do
        {id, user} ->
          if Parcelio.Accounts.SignInPolicy.allowed?(user.email, user.auth_method, user.auth_acr),
            do: {:ok, id, Scope.for_user(user)},
            else: :error

        nil ->
          :error
      end
    else
      :error
    end
  end

  def list(%Scope{user: user}) do
    Repo.all(
      from t in valid_sessions(),
        where: t.user_id == ^user.id,
        order_by: [desc: t.inserted_at, desc: t.id],
        select: %{id: t.id, inserted_at: t.inserted_at}
    )
  end

  def revoke(%Scope{user: user}, id) when is_integer(id) do
    {count, _} =
      Repo.delete_all(from t in valid_sessions(), where: t.user_id == ^user.id and t.id == ^id)

    Parcelio.SecurityEvents.record(
      :device_revoke,
      if(count == 1, do: :success, else: :missing),
      user.id
    )
  end

  def active_session?(scope, id),
    do: Repo.exists?(from t in active_session_ids(scope), where: t.id == ^id)

  def active_session_ids(%Scope{user: user}) do
    allowed_credentials(
      from t in valid_sessions(),
        join: u in assoc(t, :user),
        where: t.user_id == ^user.id and u.status == :active,
        select: t.id
    )
  end

  defp allowed_credentials(query) do
    protected = Application.get_env(:parcelio, :oidc_required_emails, [])
    acr = Application.get_env(:parcelio, :oidc_required_acr, [])
    any_acr = acr == []

    from [credential, user] in query,
      where:
        user.email not in ^protected or
          (credential.auth_method == "oidc" and (^any_acr or credential.auth_acr in ^acr))
  end

  defp valid_sessions do
    from t in UserToken,
      where: t.context == @session and t.inserted_at > ago(@session_days, "day")
  end

  defp token(user_id, context, hash),
    do: %UserToken{user_id: user_id, context: context, token: hash}

  defp nonce, do: encode(:crypto.strong_rand_bytes(32))
  defp digest(data), do: :crypto.hash(:sha256, data)
  defp encode(data), do: Base.url_encode64(data, padding: false)
end
