defmodule ParcelioWeb.HouseholdAccessController do
  use ParcelioWeb, :controller

  import Phoenix.Component, only: [to_form: 2]

  alias Parcelio.Accounts.Household
  alias ParcelioWeb.{DeliveryCredentialController, HouseholdRateLimit, UserAuth}

  @setup_command ~s|/app/bin/parcelio eval "Parcelio.Release.setup()"|
  @exchange_label "parcelio/household-link/v1"

  def link_url(kind) when kind in [:setup, :invitation, :recovery] do
    configured_origin()
    |> URI.merge("/household/link/#{kind}")
    |> URI.to_string()
  end

  def invitation_url(code) do
    # An HTTP request and a fragment inherited by a sign-in redirect each carry
    # only half of the 256-bit invitation. Both are needed to open it.
    <<address::binary-size(16), fragment::binary-size(16)>> =
      Base.url_decode64!(code, padding: false)

    configured_origin()
    |> URI.merge(
      ~p"/household/link/invitation?#{%{code_part: Base.encode16(address, case: :lower)}}"
    )
    |> Map.put(:fragment, Base.encode16(fragment, case: :lower))
    |> URI.to_string()
  end

  defp configured_origin do
    url = Application.fetch_env!(:parcelio, ParcelioWeb.Endpoint) |> Keyword.fetch!(:url)
    %URI{scheme: url[:scheme] || "http", host: url[:host], port: url[:port]}
  end

  def welcome(conn, _) do
    if Household.setup_available?() do
      render(conn, :welcome, page_title: "Welcome", command: @setup_command)
    else
      redirect(conn, to: ~p"/users/log-in")
    end
  end

  def link(conn, %{"kind" => kind}) when kind in ~w(setup invitation recovery) do
    render(conn, :open_link,
      page_title: title(kind),
      kind: kind,
      public_key: DeliveryCredentialController.form_public_key()
    )
  end

  def link(conn, _), do: invalid(conn)

  def exchange(conn, %{"kind" => kind, "sealed_key" => sealed})
      when kind in ~w(setup invitation recovery) do
    with :ok <- rate_limit(conn),
         {:ok, token} <- DeliveryCredentialController.open_form_key(sealed, @exchange_label),
         {:ok, digest} <- Household.exchange(String.to_existing_atom(kind), token) do
      conn
      |> put_session(:household_grant, {kind, digest, System.system_time(:second) + 600})
      |> redirect(to: ~p"/household/accept/#{kind}")
    else
      {:error, :rate_limit} ->
        too_many(conn)

      _ ->
        conn
        |> delete_session(:household_grant)
        |> redirect(to: ~p"/household/accept/#{kind}")
    end
  end

  def exchange(conn, _), do: invalid(conn)

  def form(conn, %{"kind" => kind}) when kind in ~w(setup invitation recovery) do
    with {:ok, digest} <- grant(conn, kind),
         %{} = link <- Household.form_link(String.to_existing_atom(kind), digest) do
      render_form(conn, kind, to_form(%{"email" => link.email}, as: :user), link.email)
    else
      _ -> invalid(conn)
    end
  end

  def form(conn, _), do: invalid(conn)

  def submit(conn, %{"kind" => kind, "user" => attrs})
      when kind in ~w(setup invitation recovery) and is_map(attrs) do
    with :ok <- rate_limit(conn),
         {:ok, digest} <- grant(conn, kind) do
      handle_result(conn, kind, digest, redeem(kind, digest, attrs))
    else
      {:error, :rate_limit} -> too_many(conn)
      _ -> invalid(conn)
    end
  end

  def submit(conn, _), do: invalid(conn)

  defp redeem("recovery", digest, attrs), do: Household.reset_password(digest, attrs)

  defp redeem(kind, digest, attrs),
    do: Household.register(String.to_existing_atom(kind), digest, attrs)

  defp handle_result(conn, "recovery", _digest, {:ok, {_user, tokens, nil}}) do
    UserAuth.disconnect_sessions(tokens)

    conn
    |> delete_session(:household_grant)
    |> UserAuth.log_out_user()
    |> put_flash(:info, "Your password is ready. Sign in to continue.")
  end

  defp handle_result(conn, "recovery", _digest, {:ok, {_user, tokens, recovery}}) do
    UserAuth.disconnect_sessions(tokens)

    conn
    |> UserAuth.reset_user_session()
    |> put_session(:oidc_recovery, recovery)
    |> put_flash(:info, "Your password is ready. Reconnect your required sign-in provider.")
    |> redirect(to: ~p"/auth/oidc/recovery")
  end

  defp handle_result(conn, kind, _digest, {:ok, user}) do
    target = if kind == "setup", do: ~p"/welcome", else: ~p"/"

    conn
    |> delete_session(:household_grant)
    |> put_session(:user_return_to, target)
    |> UserAuth.log_in_user(user)
  end

  defp handle_result(conn, kind, digest, {:error, %Ecto.Changeset{} = changeset}) do
    case Household.form_link(String.to_existing_atom(kind), digest) do
      %{email: email} ->
        conn
        |> put_status(:unprocessable_content)
        |> render_form(kind, to_form(changeset, as: :user, action: :validate), email)

      _ ->
        invalid(conn)
    end
  end

  defp handle_result(conn, _, _, _), do: invalid(conn)

  defp grant(conn, kind) do
    case get_session(conn, :household_grant) do
      {^kind, digest, expires} ->
        if expires > System.system_time(:second), do: {:ok, digest}, else: :error

      _ ->
        :error
    end
  end

  defp render_form(conn, kind, form, email) do
    render(conn, :account_form,
      page_title: title(kind),
      kind: kind,
      form: form,
      bound_email: email
    )
  end

  defp invalid(conn) do
    conn
    |> delete_session(:household_grant)
    |> put_status(:gone)
    |> render(:invalid,
      page_title: "Link unavailable",
      invitation?: conn.path_params["kind"] == "invitation"
    )
  end

  defp rate_limit(conn) do
    if HouseholdRateLimit.allow?(conn.remote_ip), do: :ok, else: {:error, :rate_limit}
  end

  defp too_many(conn) do
    conn
    |> put_resp_header("retry-after", "60")
    |> send_resp(429, "Please wait a minute and try again.")
  end

  defp title("setup"), do: "Create your administrator account"
  defp title("invitation"), do: "You’ve been invited to Parcelio."
  defp title("recovery"), do: "Choose a new password"
end
