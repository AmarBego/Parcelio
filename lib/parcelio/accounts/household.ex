defmodule Parcelio.Accounts.Household do
  @moduledoc "Installation setup, household membership and one-time account links."

  import Ecto.Query
  import Ecto.Changeset
  alias Parcelio.{Accounts, Repo}
  alias Parcelio.Accounts.{HouseholdLink, HouseholdState, OIDC, SignInPolicy, User}
  alias Parcelio.Accounts.OIDC.Identity

  def setup_available? do
    is_nil(Repo.get!(HouseholdState, 1).initialized_at) and not Repo.exists?(User)
  end

  def issue_setup do
    transaction(fn ->
      if setup_available?() do
        delete_links(:setup)
        issue(:setup)
      else
        {:error, :initialized}
      end
    end)
  end

  def select_administrator(email) do
    transaction(fn ->
      state = Repo.get!(HouseholdState, 1)

      with true <- state.admin_selection_pending,
           %User{status: :active} = user <- Accounts.get_user_by_email(email),
           {:ok, user} <- Repo.update(change(user, role: :administrator)),
           {:ok, _} <- Repo.update(change(state, admin_selection_pending: false)) do
        Accounts.revoke_browser_sessions(user.id)
        {:ok, user}
      else
        _ -> {:error, :selection_unavailable}
      end
    end)
  end

  def members(scope) do
    case Accounts.active_user(scope) do
      %User{role: :administrator} ->
        recovery = from l in unexpired(:recovery), select: %{user_id: l.user_id}, distinct: true

        Repo.all(
          from u in User,
            left_join: l in subquery(recovery),
            on: l.user_id == u.id,
            order_by: [asc: u.id],
            select: %{
              id: u.id,
              display_name: u.display_name,
              email: u.email,
              role: u.role,
              status: u.status,
              recovery_pending?: type(fragment("? IS NOT NULL", l.user_id), :boolean)
            }
        )

      %User{} ->
        Repo.all(
          from u in User,
            where: u.status == :active,
            order_by: [asc: u.id],
            select: %{
              id: u.id,
              display_name:
                coalesce(
                  u.display_name,
                  fragment("substr(?, 1, instr(?, '@') - 1)", u.email, u.email)
                ),
              email: nil,
              role: u.role,
              status: u.status
            }
        )

      nil ->
        []
    end
  end

  def invitations(scope) do
    if Accounts.administrator?(scope) do
      Repo.all(
        from l in unexpired(:invitation),
          order_by: [desc: l.id],
          select: map(l, [:id, :email, :inserted_at, :expires_at])
      )
    else
      []
    end
  end

  def invite(scope, email) when is_binary(email) do
    changeset = User.email_changeset(%User{}, %{email: email}, validate_unique: false)

    transaction(fn ->
      with :ok <- authorize(scope, :recent),
           {:ok, email} <- invitation_email(email, changeset),
           :ok <- available_invitation_email(email) do
        issue(:invitation, issuer_fields(scope) ++ [email: email])
      end
    end)
    |> Parcelio.SecurityEvents.result(:invitation_issue, scope)
    |> notify_household()
  end

  defp invitation_email(email, changeset) do
    cond do
      String.trim(email) == "" -> {:ok, nil}
      changeset.valid? -> {:ok, get_field(changeset, :email)}
      true -> {:error, :invalid_email}
    end
  end

  defp available_invitation_email(nil), do: :ok

  defp available_invitation_email(email) do
    if Accounts.get_user_by_email(email), do: {:error, :already_member}, else: :ok
  end

  def change_invitation(scope, id, action) when action in [:revoke, :replace] do
    transaction(fn ->
      with :ok <- authorize(scope, if(action == :replace, do: :recent, else: :any)),
           {:ok, id} <- Ecto.Type.cast(:id, id),
           %HouseholdLink{} = link <- Repo.get(unexpired(:invitation), id),
           {:ok, _} <- Repo.delete(link) do
        if action == :replace,
          do: issue(:invitation, issuer_fields(scope) ++ [email: link.email]),
          else: {:ok, :revoked}
      else
        {:error, _} = error -> error
        _ -> {:error, :not_found}
      end
    end)
    |> Parcelio.SecurityEvents.result(action, scope)
    |> notify_household()
  end

  def issue_recovery(scope, id) do
    transaction(fn ->
      with :ok <- authorize(scope, :recent),
           %User{status: :active} = user <- find_member(id) do
        replace_recovery(user, issuer_fields(scope))
      else
        {:error, _} = error -> error
        _ -> {:error, :not_found}
      end
    end)
    |> Parcelio.SecurityEvents.result(:recovery_issue, scope, id)
    |> notify_household()
  end

  def revoke_recovery(scope, id) do
    transaction(fn ->
      with :ok <- authorize(scope, :recent),
           %User{} = user <- find_member(id) do
        delete_links(:recovery, user.id)
        {:ok, :revoked}
      else
        {:error, _} = error -> error
        _ -> {:error, :not_found}
      end
    end)
    |> Parcelio.SecurityEvents.result(:recovery_revoke, scope, id)
    |> notify_household()
  end

  def recover_administrator(email) do
    transaction(fn ->
      case Accounts.get_user_by_email(email) do
        %User{role: :administrator, status: :active} = user -> replace_recovery(user, [])
        _ -> {:error, :not_found}
      end
    end)
  end

  defp replace_recovery(user, issuer) do
    delete_links(:recovery, user.id)
    issue(:recovery, issuer ++ [user_id: user.id])
  end

  def exchange(kind, token) when is_binary(token) and byte_size(token) == 43 do
    with {:ok, bytes} <- Base.url_decode64(token, padding: false),
         digest = :crypto.hash(:sha256, bytes),
         %HouseholdLink{} <- lookup(kind, digest) do
      {:ok, digest}
    else
      _ -> {:error, :invalid_link}
    end
  end

  def exchange(_, _), do: {:error, :invalid_link}

  def form_link(kind, digest) when is_binary(digest), do: lookup(kind, digest)
  def form_link(_, _), do: nil

  def register(kind, digest, attrs) when kind in [:setup, :invitation] do
    if form_link(kind, digest) do
      register_with_grant(kind, digest, attrs)
    else
      {:error, :invalid_link}
    end
  end

  defp register_with_grant(kind, digest, attrs) do
    role = if kind == :setup, do: :administrator, else: :member
    changeset = User.registration_changeset(%User{role: role}, attrs)

    transaction(fn ->
      with %HouseholdLink{} = link <- form_link(kind, digest),
           :ok <- registration_allowed(link, changeset),
           {:ok, user} <- Repo.insert(changeset),
           {:ok, _} <- Repo.delete(link) do
        {:ok, user}
      else
        {:error, _} = error -> error
        _ -> {:error, :invalid_link}
      end
    end)
    |> notify_household()
  end

  defp registration_allowed(%HouseholdLink{kind: :setup}, _changeset) do
    if setup_available?(), do: :ok, else: {:error, :invalid_link}
  end

  defp registration_allowed(%HouseholdLink{email: nil}, _changeset), do: :ok

  defp registration_allowed(%HouseholdLink{email: email}, changeset) do
    if get_field(changeset, :email) == email do
      :ok
    else
      {:error, add_error(changeset, :email, "must match the invitation")}
    end
  end

  def reset_password(digest, attrs) do
    with %HouseholdLink{user_id: id} <- form_link(:recovery, digest),
         %User{status: :active} = user <- Repo.get(User, id) do
      password = User.password_changeset(user, attrs, require_confirmation: true)

      transaction(fn ->
        with %HouseholdLink{user_id: ^id} <- form_link(:recovery, digest),
             %User{status: :active} = current <- Repo.get(User, id),
             {:ok, reset} <- apply_action(password, :update),
             {:ok, user} <-
               current
               |> change(
                 hashed_password: reset.hashed_password,
                 access_issuer: nil,
                 access_subject: nil
               )
               |> Repo.update() do
          Repo.delete_all(from identity in Identity, where: identity.user_id == ^id)
          tokens = Accounts.revoke_credentials(id)
          recovery = if SignInPolicy.protected?(user.email), do: OIDC.issue_recovery(user)
          {:ok, {user, tokens, recovery}}
        else
          {:error, _} = error -> error
          _ -> {:error, :invalid_link}
        end
      end)
      |> Parcelio.SecurityEvents.result(:password_recovery, nil, id)
      |> notify_household()
    else
      _ -> {:error, :invalid_link}
    end
  end

  def change_member(scope, id, action, transfer_to \\ nil) do
    result =
      transaction(fn ->
        with :ok <- authorize(scope, :recent),
             %User{} = user <- find_member(id),
             :ok <- protect_administrator(user, action) do
          apply_member_change(user, action, transfer_to)
        else
          {:error, _} = error -> error
          _ -> {:error, :not_found}
        end
      end)

    Parcelio.SecurityEvents.result(result, action, scope, id)

    case result do
      {:ok, {user, tokens}} ->
        ParcelioWeb.UserAuth.disconnect_sessions(tokens)
        if action == :remove, do: Parcelio.Tracking.refresh_household_views()
        notify_household({:ok, user})

      error ->
        error
    end
  end

  defp apply_member_change(user, action, _)
       when action in [:promote, :demote, :enable, :disable] do
    fields =
      case action do
        :promote -> [role: :administrator]
        :demote -> [role: :member]
        :enable -> [status: :active]
        :disable -> [status: :disabled]
      end

    with {:ok, user} <- Repo.update(change(user, fields)) do
      tokens =
        case action do
          :disable ->
            Parcelio.Tracking.pause_account(user.id)
            Accounts.revoke_credentials(user.id)

          action when action in [:promote, :demote] ->
            if action == :demote, do: Accounts.revoke_issued_grants(user.id)
            Accounts.revoke_browser_sessions(user.id)

          _ ->
            []
        end

      {:ok, {user, tokens}}
    end
  end

  defp apply_member_change(%User{status: :disabled} = user, :remove, transfer_to) do
    with :ok <- Parcelio.Tracking.prepare_account_removal(user.id, transfer_to) do
      :ok = Parcelio.DeliveryIntelligence.Usage.retain_totals(user.id)
      tokens = Accounts.revoke_credentials(user.id)
      with {:ok, user} <- Repo.delete(user), do: {:ok, {user, tokens}}
    end
  end

  defp apply_member_change(_user, :remove, _), do: {:error, :disable_first}
  defp apply_member_change(_, _, _), do: {:error, :not_found}

  defp protect_administrator(%User{role: :administrator, status: :active}, action)
       when action in [:disable, :demote, :remove] do
    if Repo.aggregate(
         from(u in User, where: u.role == :administrator and u.status == :active),
         :count
       ) > 1,
       do: :ok,
       else: {:error, :last_administrator}
  end

  defp protect_administrator(_, _), do: :ok

  defp find_member(id) do
    case Ecto.Type.cast(:id, id) do
      {:ok, id} -> Repo.get(User, id)
      :error -> nil
    end
  end

  defp authorize(scope, freshness) do
    cond do
      not match?(
        %User{role: :administrator, grant_generation: gen}
        when gen == scope.user.grant_generation,
        Accounts.active_user(scope)
      ) ->
        {:error, :forbidden}

      freshness == :recent and not Accounts.recent_authentication?(scope) ->
        {:error, :recent_authentication}

      true ->
        :ok
    end
  end

  defp notify_household({:ok, _} = result) do
    Phoenix.PubSub.broadcast(Parcelio.PubSub, "household_members", :household_members_changed)
    result
  end

  defp notify_household(error), do: error

  defp transaction(fun), do: Repo.transact(fun, mode: :immediate)

  defp issue(kind, fields \\ []) do
    Repo.delete_all(from l in HouseholdLink, where: l.expires_at <= ^DateTime.utc_now(:second))
    bytes = :crypto.strong_rand_bytes(32)
    seconds = if kind == :invitation, do: 86_400, else: 1_800

    record =
      struct!(
        %HouseholdLink{
          kind: kind,
          digest: :crypto.hash(:sha256, bytes),
          expires_at: DateTime.add(DateTime.utc_now(:second), seconds)
        },
        fields
      )

    with {:ok, _} <- Repo.insert(record), do: {:ok, Base.url_encode64(bytes, padding: false)}
  end

  defp issuer_fields(scope),
    do: [issuer_id: scope.user.id, issuer_generation: scope.user.grant_generation]

  defp delete_links(kind), do: Repo.delete_all(from l in HouseholdLink, where: l.kind == ^kind)

  defp delete_links(kind, id),
    do: Repo.delete_all(from l in HouseholdLink, where: l.kind == ^kind and l.user_id == ^id)

  defp lookup(kind, digest), do: Repo.get_by(unexpired(kind), digest: digest)

  defp unexpired(kind) do
    from l in HouseholdLink,
      left_join: issuer in assoc(l, :issuer),
      where: l.kind == ^kind and l.expires_at > ^DateTime.utc_now(:second),
      where:
        (is_nil(l.issuer_id) and l.kind in [:recovery, :setup]) or
          (issuer.status == :active and issuer.role == :administrator and
             issuer.grant_generation == l.issuer_generation)
  end
end
