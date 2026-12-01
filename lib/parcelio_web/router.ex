defmodule ParcelioWeb.Router do
  use ParcelioWeb, :router

  import ParcelioWeb.UserAuth

  scope "/", ParcelioWeb do
    get "/livez", HealthController, :live, log: false
    get "/readyz", HealthController, :ready, log: false
  end

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {ParcelioWeb.Layouts, :root}
    plug :protect_from_forgery

    plug :put_secure_browser_headers, %{
      "cache-control" => "private, no-store",
      "referrer-policy" => "no-referrer"
    }

    plug :fetch_current_scope_for_user
  end

  scope "/", ParcelioWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_authenticated_user,
      on_mount: [{ParcelioWeb.UserAuth, :require_authenticated}] do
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

    post "/users/update-password", UserSessionController, :update_password
    delete "/users/log-out", UserSessionController, :delete
  end

  scope "/", ParcelioWeb do
    pipe_through [:browser, :require_authenticated_user, :require_administrator]

    post "/users/delivery-intelligence/key", DeliveryCredentialController, :save
    delete "/users/delivery-intelligence/key", DeliveryCredentialController, :delete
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
    post "/household/accept/:kind", HouseholdAccessController, :submit, log: false
    post "/users/log-in", UserSessionController, :create
  end
end
