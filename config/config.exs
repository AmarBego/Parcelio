# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :elixir, :time_zone_database, Tz.TimeZoneDatabase

config :parcelio, Parcelio.Repo, journal_mode: :wal, busy_timeout: 5_000, log: false

config :phoenix, :filter_parameters, [
  "password",
  "image",
  "api_key",
  "sealed_key",
  "key_ciphertext",
  "client_secret",
  "token",
  "tracking_number",
  "phone_digits",
  "postcode",
  "endpoint",
  "auth",
  "p256dh",
  "merchant",
  "notes",
  "code",
  "state",
  "verifier",
  "challenge"
]

config :parcelio, :scopes,
  user: [
    default: true,
    module: Parcelio.Accounts.Scope,
    assign_key: :current_scope,
    access_path: [:user, :id],
    schema_key: :user_id,
    schema_type: :id,
    schema_table: :users,
    test_data_fixture: Parcelio.AccountsFixtures,
    test_setup_helper: :register_and_log_in_user
  ]

config :parcelio,
  ecto_repos: [Parcelio.Repo],
  generators: [timestamp_type: :utc_datetime]

# Configure the endpoint
config :parcelio, ParcelioWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: ParcelioWeb.ErrorHTML, json: ParcelioWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Parcelio.PubSub,
  live_view: [signing_salt: "xJlWyTkU"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  parcelio: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.3",
  parcelio: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
