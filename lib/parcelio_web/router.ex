defmodule ParcelioWeb.Router do
  use ParcelioWeb, :router

  import ParcelioWeb.MobileAuth
  import ParcelioWeb.UserAuth

  scope "/", ParcelioWeb do
    get "/livez", HealthController, :live, log: false
    get "/readyz", HealthController, :ready, log: false
  end

  defp bind_login_browser(%{method: "GET"} = conn, _) do
    if ParcelioWeb.RequestParsers.decoded_path(conn) != ["users", "log-in"] or
         not is_nil(get_session(conn, :oidc_browser)),
       do: conn,
       else:
         put_session(
           conn,
           :oidc_browser,
           Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
         )
  end

  defp bind_login_browser(conn, _), do: conn

  defp admit_authentication(conn, opts), do: ParcelioWeb.AuthAdmission.call(conn, opts)

  defp maybe_access_login(conn, opts), do: ParcelioWeb.AccessController.maybe_login(conn, opts)

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :bind_login_browser
    plug :fetch_live_flash
    plug :put_root_layout, html: {ParcelioWeb.Layouts, :root}
    plug :protect_from_forgery

    plug :put_secure_browser_headers, %{
      "cache-control" => "private, no-store",
      "referrer-policy" => "no-referrer",
      "content-security-policy" =>
        "default-src 'self'; base-uri 'none'; object-src 'none'; frame-ancestors 'none'; " <>
          "frame-src 'none'; form-action 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; " <>
          "img-src 'self' data:; font-src 'self'; connect-src 'self' ws: wss:; worker-src 'self'; " <>
          "manifest-src 'self'"
    }

    plug :fetch_current_scope_for_user
    plug :admit_authentication
    plug :maybe_access_login
  end

  pipeline :mobile_api do
    plug :accepts, ["json"]
    plug :no_store
    plug :admit_authentication
  end

  pipeline :mobile_device do
    plug :require_device

    plug Plug.Parsers,
      length: 1_400_000,
      parsers: [:urlencoded, :json],
      pass: ["*/*"],
      json_decoder: Phoenix.json_library()
  end

  scope "/api", ParcelioWeb.Mobile do
    pipe_through :mobile_api

    get "/compatibility", CompatibilityController, :show, log: false
  end

  scope "/api/v1", ParcelioWeb.Mobile do
    pipe_through :mobile_api

    post "/session/exchange", SessionController, :exchange,
      log: false,
      private: %{auth_admission: :exchange}
  end

  scope "/api/v1", ParcelioWeb.Mobile do
    pipe_through [:mobile_api, :mobile_device]

    get "/session", SessionController, :show
    delete "/session", SessionController, :delete
    get "/returns", ReturnReceiptController, :index, log: false
    get "/parcels/:id/receipt", ReturnReceiptController, :show, log: false
    put "/parcels/:id/receipt", ReturnReceiptController, :update, log: false
    get "/follow-ups", FollowUpController, :index, log: false
    post "/follow-ups/:operation", FollowUpController, :update, log: false
    get "/reminders", NotificationController, :reminders, log: false
    get "/notifications", NotificationController, :index, log: false
    post "/notifications/start", NotificationController, :start, log: false
    put "/notifications/subscription", SessionController, :register_push, log: false
    delete "/notifications/subscription", SessionController, :remove_push
    get "/parcels", ParcelController, :index, log: false
    post "/parcels/lookup", ParcelController, :lookup, log: false
    post "/parcels", ParcelController, :create, log: false
    get "/parcels/:id", ParcelController, :show
    post "/parcels/:id/refresh", ParcelController, :refresh
    put "/parcels/:id/missing", ParcelController, :missing
    put "/parcels/:id/pickup-claim", ParcelController, :claim_pickup
    delete "/parcels/:id/pickup-claim", ParcelController, :release_pickup
  end

  scope "/", ParcelioWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_authenticated_user,
      on_mount: [
        {ParcelioWeb.UserAuth, :require_authenticated},
        ParcelioWeb.BrowserAlerts
      ] do
      live "/", ParcelLive.Index, :active
      live "/welcome", UserLive.Welcome, :index
      live "/settings/household", UserLive.Household, :index
      live "/parcels/new", ParcelLive.Index, :new
      live "/parcels/:id", ParcelLive.Show, :show
      live "/parcels/:id/edit", ParcelLive.Show, :edit
      live "/delivered", ParcelLive.Index, :delivered
      live "/archived", ParcelLive.Index, :archived
      live "/users/settings", UserLive.Settings, :overview
      live "/settings", UserLive.Settings, :overview
      live "/settings/appearance", UserLive.Settings, :appearance
      live "/settings/tracking", UserLive.Settings, :tracking
      live "/settings/maintenance", UserLive.Settings, :maintenance
      live "/settings/delivery-intelligence", UserLive.Settings, :intelligence
      live "/settings/delivery-intelligence/connection", UserLive.Settings, :connection
      live "/settings/delivery-intelligence/advanced", UserLive.Settings, :advanced
      live "/settings/delivery-intelligence/usage", UserLive.Settings, :usage
      live "/settings/delivery-intelligence/privacy", UserLive.Settings, :privacy
      live "/settings/notifications", UserLive.Settings, :notifications
      live "/settings/devices", UserLive.Settings, :devices
      live "/settings/devices/setup", UserLive.Settings, :push_setup
      live "/settings/account", UserLive.Settings, :account
      live "/settings/account/password", UserLive.Settings, :password
    end

    post "/users/update-password", UserSessionController, :update_password,
      private: %{auth_admission: :confirmation}

    get "/mobile/authorize", MobileDeviceController, :authorize, log: false

    post "/mobile/authorize", MobileDeviceController, :approve,
      log: false,
      private: %{auth_admission: :confirmation}

    get "/parcels/:id/receipt", ReturnReceiptController, :show, log: false

    get "/carriers/directory", CarrierDirectoryController, :show,
      private: %{store_return_to: false}

    get "/settings/devices/android/qr", MobileDeviceController, :qr
    get "/settings/devices/android", MobileDeviceController, :index
    post "/settings/devices/android/:id/revoke", MobileDeviceController, :revoke

    post "/auth/access/link", AccessController, :link,
      log: false,
      private: %{auth_admission: :confirmation}

    delete "/auth/access/link", AccessController, :unlink,
      log: false,
      private: %{auth_admission: :confirmation}

    post "/auth/oidc/link", OIDCController, :link,
      log: false,
      private: %{auth_admission: :confirmation}

    delete "/auth/oidc/link", OIDCController, :unlink,
      log: false,
      private: %{auth_admission: :confirmation}
  end

  scope "/", ParcelioWeb do
    pipe_through [:browser, :require_authenticated_user, :require_administrator]

    post "/users/delivery-intelligence/key", DeliveryCredentialController, :save
    delete "/users/delivery-intelligence/key", DeliveryCredentialController, :delete
    get "/settings/account/single-sign-on", OIDCController, :settings

    post "/settings/account/single-sign-on", OIDCController, :configure,
      log: false,
      private: %{auth_admission: :confirmation}
  end

  scope "/", ParcelioWeb do
    pipe_through :browser

    live_session :current_user, on_mount: [{ParcelioWeb.UserAuth, :mount_current_scope}] do
      live "/users/log-in", UserLive.Login, :new
    end

    get "/setup", HouseholdAccessController, :welcome
    get "/household/link/:kind", HouseholdAccessController, :link
    post "/household/link/:kind", HouseholdAccessController, :exchange, log: false
    get "/household/accept/:kind", HouseholdAccessController, :form

    post "/household/accept/:kind", HouseholdAccessController, :submit,
      log: false,
      private: %{auth_admission: :recovery}

    delete "/users/log-out", UserSessionController, :delete
    post "/users/log-in", UserSessionController, :create, private: %{auth_admission: :signin}

    post "/auth/access", AccessController, :login,
      log: false,
      private: %{auth_admission: :provider}

    post "/auth/oidc", OIDCController, :start, log: false, private: %{auth_admission: :provider}

    get "/auth/oidc/recovery", OIDCController, :recovery, log: false

    post "/auth/oidc/recovery", OIDCController, :start_recovery,
      log: false,
      private: %{auth_admission: :provider}

    get "/auth/oidc/callback", OIDCController, :callback,
      log: false,
      private: %{auth_admission: :provider}
  end
end
