set dotenv-load := false

dev_compose := "docker compose --env-file /dev/null -f compose.dev.yaml"

default:
    @just --list

# Start the scraper, set up the dev database and assets, and run Phoenix.
dev:
    #!/usr/bin/env bash
    set -euo pipefail
    export MIX_ENV=dev
    if [[ -z "${SCRAPER_URL:-}" ]]; then
      just scraper
      export SCRAPER_URL="http://127.0.0.1:${PARCELIO_SCRAPER_PORT:-8080}"
    fi
    mix setup
    just check-scraper
    exec mix phx.server

# Start the loopback-only development scraper and wait for it to be healthy.
scraper:
    {{ dev_compose }} up -d --wait --wait-timeout 45 scraper

# Verify Phoenix can read the carrier catalog with the current settings.
check-scraper:
    #!/usr/bin/env bash
    set -euo pipefail
    export MIX_ENV=dev
    export SCRAPER_URL="${SCRAPER_URL:-http://127.0.0.1:${PARCELIO_SCRAPER_PORT:-8080}}"
    mix run --no-start -e '
      alias Parcelio.Tracking.Engine
      {:ok, _} = Application.ensure_all_started(:req)

      case Engine.load_catalog() do
        :ok ->
          IO.puts("Carrier catalog ready (#{length(Engine.carrier_options())} selectable carriers).")

        {:error, %{message: message}} ->
          Mix.raise(message <> " Run just scraper or check SCRAPER_URL and SCRAPER_TOKEN.")

        :error ->
          Mix.raise("The scraper returned an invalid carrier catalog. Check SCRAPER_URL.")
      end
    '

# Stop the development scraper.
stop-scraper:
    {{ dev_compose }} down

# Compile, format, and run tests.
check:
    MIX_ENV=test mix precommit

# Print a one-time setup link for the running local installation.
setup-admin:
    MIX_ENV=dev mix run --no-start -e 'Parcelio.Release.setup()'
