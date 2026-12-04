import Config

config :parcelio, :automatic_web_push, false

# The HTTP suite shares the loopback client. Admission policy tests use production limits.
config :parcelio, :auth_rate_scale, 20

config :parcelio, :scheduler_enabled, false

# Only in tests, remove the complexity from the password hashing algorithm
config :bcrypt_elixir, :log_rounds, 1

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :parcelio, Parcelio.Repo,
  database: Path.expand("../parcelio_test.db", __DIR__),
  pool_size: 5,
  pool: Ecto.Adapters.SQL.Sandbox

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :parcelio, ParcelioWeb.Endpoint,
  url: [scheme: "https", host: "parcelio.example.test", port: 443],
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "FSVi6RxFgseyWdx8PlQ/YcZxK9n2e5JiUA0v7EWUCCh446XHCFerZ1zdU3maB2qh",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
