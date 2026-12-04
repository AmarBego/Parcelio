defmodule ParcelioWeb.MobileDeviceController do
  use ParcelioWeb, :controller

  import Phoenix.Component, only: [to_form: 2]

  alias Parcelio.Accounts
  alias Parcelio.Accounts.MobileDevices
  alias ParcelioWeb.HouseholdRateLimit

  def authorize(conn, params) do
    case pairing(params) do
      {:ok, values} ->
        approval_form(conn, values)

      :error ->
        send_resp(conn, :bad_request, "Open a new pairing request in Parcelio for Android.")
    end
  end

  def approve(conn, %{"pairing" => params}) when is_map(params) do
    scope = conn.assigns.current_scope

    with {:ok, values} <- pairing(params),
         {:ok, confirmed_scope} <- confirm(scope, params["password"]),
         {:ok, code} <-
           MobileDevices.approve(
             confirmed_scope,
             values["challenge"],
             get_session(conn, :user_token)
           ) do
      app_url =
        "io.github.amarbego.parcelio:/pair?" <>
          URI.encode_query(code: code, state: values["state"])

      render(conn, :approved, page_title: "Return to Parcelio", app_url: app_url)
    else
      {:error, :password} ->
        {:ok, values} = pairing(params)

        conn
        |> put_status(:unprocessable_content)
        |> put_flash(:error, "The password is incorrect.")
        |> approval_form(values)

      _ ->
        send_resp(conn, :bad_request, "Open a new pairing request in Parcelio for Android.")
    end
  end

  def approve(conn, _), do: send_resp(conn, :bad_request, "Invalid pairing request.")

  defp confirm(scope, password) do
    cond do
      Accounts.recent_authentication?(scope) ->
        {:ok, scope}

      Parcelio.Accounts.SignInPolicy.protected?(scope.user.email) ->
        {:error, :password}

      is_binary(password) and byte_size(password) <= 1024 and
          HouseholdRateLimit.allow?({:mobile_pairing, scope.user.id}) ->
        case Accounts.get_user_by_email_and_password(scope.user.email, password) do
          %{id: id} = user when id == scope.user.id -> {:ok, Accounts.Scope.for_user(user)}
          _ -> {:error, :password}
        end

      true ->
        {:error, :password}
    end
  end

  def qr(conn, _) do
    image =
      ParcelioWeb.Endpoint.url() |> EQRCode.encode() |> EQRCode.png() |> IO.iodata_to_binary()

    conn |> put_resp_content_type("image/png") |> send_resp(200, image)
  end

  def index(conn, _params) do
    render(conn, :index,
      page_title: "Android sessions",
      devices: MobileDevices.list(conn.assigns.current_scope),
      revoke_form: to_form(%{}, as: :device)
    )
  end

  def revoke(conn, %{"id" => id}) do
    case Integer.parse(id) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 ->
        MobileDevices.revoke(conn.assigns.current_scope, id)
        redirect(conn, to: ~p"/settings/devices/android")

      _ ->
        send_resp(conn, :not_found, "Session not found.")
    end
  end

  defp pairing(%{"challenge" => challenge, "state" => state}) do
    if MobileDevices.valid_nonce?(challenge) and MobileDevices.valid_nonce?(state),
      do: {:ok, %{"challenge" => challenge, "state" => state}},
      else: :error
  end

  defp pairing(_), do: :error

  defp approval_form(conn, params) do
    render(conn, :authorize,
      page_title: "Connect Parcelio for Android",
      form: to_form(params, as: :pairing),
      confirm_password?: !Accounts.recent_authentication?(conn.assigns.current_scope)
    )
  end
end
