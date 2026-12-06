import Config

config :parcelio,
       :access_identity,
       {System.get_env("PARCELIO_ACCESS_TEAM_DOMAIN"), System.get_env("PARCELIO_ACCESS_AUDIENCE")}

config :parcelio,
       :oidc_required_emails,
       System.get_env("PARCELIO_OIDC_REQUIRED_EMAILS", "")
       |> String.split(",", trim: true)
       |> Enum.map(&String.downcase(String.trim(&1)))

config :parcelio,
       :oidc_required_acr,
       System.get_env("PARCELIO_OIDC_REQUIRED_ACR", "")
       |> String.split(",", trim: true)
       |> Enum.map(&String.trim/1)

config :parcelio,
       :oidc_private_origins,
       System.get_env("PARCELIO_OIDC_PRIVATE_ORIGINS", "")
       |> String.split(",", trim: true)
       |> Enum.map(&String.trim/1)

default_proxies =
  if System.get_env("PARCELIO_CONTAINER") == "1",
    do: "127.0.0.1,::1,cloudflared",
    else: "127.0.0.1,::1"

config :parcelio,
       :trusted_proxy_addresses,
       System.get_env("PARCELIO_TRUSTED_PROXIES", default_proxies)

container? = System.get_env("PARCELIO_CONTAINER") == "1"
scraper_url = String.trim(System.get_env("SCRAPER_URL", ""))
scraper_socket = String.trim(System.get_env("SCRAPER_SOCKET", ""))
default_scraper_url = if container?, do: "http://tracking", else: "http://127.0.0.1:8080"

config :parcelio,
  scraper_url:
    String.trim_trailing(if(scraper_url == "", do: default_scraper_url, else: scraper_url), "/"),
  scraper_socket: if(scraper_socket == "", do: nil, else: scraper_socket),
  scraper_token: System.get_env("SCRAPER_TOKEN"),
  scraper_cache_ms: max(1, String.to_integer(System.get_env("SCRAPER_CACHE_MS", "600000"))),
  scraper_failure_cache_ms:
    max(1, String.to_integer(System.get_env("SCRAPER_FAILURE_CACHE_MS", "60000"))),
  poll_seconds: max(120, String.to_integer(System.get_env("POLL_SECONDS", "3600"))),
  push_hosts: System.get_env("WEB_PUSH_EXTRA_HOSTS", "") |> String.split(",", trim: true)

config :web_push_ex, :vapid,
  public_key: System.get_env("VAPID_PUBLIC_KEY"),
  private_key: System.get_env("VAPID_PRIVATE_KEY"),
  subject: System.get_env("VAPID_SUBJECT")

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/parcelio start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :parcelio, ParcelioWeb.Endpoint, server: true
end

config :parcelio, ParcelioWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

if config_env() == :dev do
  config :parcelio, ParcelioWeb.Endpoint,
    url: [host: "localhost", port: String.to_integer(System.get_env("PORT", "4000"))]

  if path = System.get_env("DATABASE_PATH") do
    config :parcelio, Parcelio.Repo, database: path
  end

  # Reload browser tabs when matching files change.
  config :parcelio, ParcelioWeb.Endpoint,
    live_reload: [
      web_console_logger: false,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Gettext translations
        ~r"priv/gettext/.*\.po$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/parcelio_web/router\.ex$"E,
        ~r"lib/parcelio_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() == :prod do
  database_path =
    System.get_env("DATABASE_PATH") ||
      raise """
      environment variable DATABASE_PATH is missing.
      For example: /etc/parcelio/parcelio.db
      """

  config :parcelio, Parcelio.Repo,
    database: database_path,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "5")

  config :parcelio, :backup_path, Path.expand(System.get_env("BACKUP_PATH", "/backups"))

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  config :parcelio, ParcelioWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :parcelio, ParcelioWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means unsupported browsers
  # and clients may not work. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :parcelio, ParcelioWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end
