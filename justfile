set dotenv-load := false

dev_compose := "docker compose --env-file /dev/null -f compose.dev.yaml"
android_dir := "parcelio_app"
adb := env_var_or_default("ADB", `if [ -n "${WSL_DISTRO_NAME:-}" ] && command -v adb.exe >/dev/null 2>&1; then echo adb.exe; elif command -v adb >/dev/null 2>&1; then echo adb; elif command -v adb.exe >/dev/null 2>&1; then echo adb.exe; else echo adb; fi`)
default:
    @just --list

# ── Backend ────────────────────────────────────────────

# Start the Phoenix development server.
[group('Backend')]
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

# Run backend quality checks and tests.
[group('Backend')]
check:
    MIX_ENV=test mix precommit

# Generate an administrator setup link.
[group('Backend')]
setup-admin:
    MIX_ENV=dev mix run --no-start -e 'Parcelio.Release.setup()'


# ── Scraper ────────────────────────────────────────────

# Start the development scraper.
[group('Scraper')]
scraper:
    {{dev_compose}} up -d --wait --wait-timeout 45 scraper

# Stop the development scraper.
[group('Scraper')]
stop-scraper:
    {{dev_compose}} down

# Verify the scraper's carrier catalog.
[group('Scraper')]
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


# ── Android ────────────────────────────────────────────

# Build the Android debug APK.
[group('Android')]
android-build:
    cd {{android_dir}} && ./gradlew :app:assembleDebug

# Build and install on a connected Android device.
[group('Android')]
android-debug: android-build
    #!/usr/bin/env bash
    set -euo pipefail

    apk="$(realpath "{{android_dir}}/app/build/outputs/apk/debug/app-debug.apk")"

    if [[ "{{adb}}" == *.exe ]] && command -v wslpath >/dev/null; then
      apk="$(wslpath -w "$apk")"
    fi

    "{{adb}}" install -r "$apk"

# Run Android unit tests and lint.
[group('Android')]
android-check:
    cd {{android_dir}} && ./gradlew :app:testDebugUnitTest :app:lintDebug
