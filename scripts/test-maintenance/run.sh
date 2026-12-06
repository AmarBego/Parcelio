#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/../.."

umask 077
fixture=$(mktemp -d /tmp/parcelio-maintenance-test.XXXXXX)
prefix="parcelio-recovery-$(basename "$fixture" | tr '[:upper:].' '[:lower:]-')"
base="$prefix:healthy"
broken="$prefix:broken"
tracking="$prefix:tracking"
export PHX_HOST=parcelio.example.test
export SECRET_KEY_BASE="$(openssl rand -hex 48)"
export PARCELIO_PORT=0 PARCELIO_IMAGE="$base"
export PARCELIO_TRACKING_IMAGE="$tracking"
unset PARCELIO_TRUSTED_PROXIES
export COMPOSE_PROJECT_NAME="$prefix"
source_stack=(docker compose --env-file /dev/null -p "$prefix")
target_stack=(docker compose --env-file /dev/null -p "$prefix-restored")
target_drill=("${target_stack[@]}" -f compose.yaml -f compose.recovery-drill.yaml)

cleanup() {
  # These project names and volumes were created exclusively by this test.
  docker rm -f "$prefix-interrupted" >/dev/null 2>&1 || true
  "${source_stack[@]}" down --volumes >/dev/null 2>&1 || true
  "${target_stack[@]}" down --volumes >/dev/null 2>&1 || true
  docker image rm "$base" "$broken" "$tracking" >/dev/null 2>&1 || true
  rm -rf -- "$fixture"
}
trap cleanup EXIT

command_path=/app/bin/parcelio-maintenance
eval_path=/app/bin/parcelio
fixture_eval='Code.eval_string(IO.read(:stdio, :eof))'
fixture_source=scripts/test-maintenance/fixture.exs

docker build --tag "$base" --build-arg SOURCE_REVISION=maintenance-test .
docker build --tag "$tracking" -f Dockerfile.tracking .
mkdir "$fixture/image"
cp -a Dockerfile .dockerignore LICENSE config mix.exs mix.lock assets lib priv rel "$fixture/image/"
cat > "$fixture/image/priv/repo/migrations/20990101000000_test_committed_step.exs" <<'ELIXIR'
defmodule Parcelio.Repo.Migrations.TestCommittedStep do
  use Ecto.Migration
  def change, do: execute("CREATE TABLE maintenance_test_step (id INTEGER)")
end
ELIXIR
cat > "$fixture/image/priv/repo/migrations/20990101000001_test_failed_step.exs" <<'ELIXIR'
defmodule Parcelio.Repo.Migrations.TestFailedStep do
  use Ecto.Migration
  def up do
    if System.get_env("PARCELIO_TEST_INTERRUPT_MIGRATION") == "1" do
      File.touch!("/data/.test-migration-active")
      receive do
      after
        60_000 -> raise "test did not interrupt the migration in time"
      end
    end
    raise "intentional test migration failure"
  end
end
ELIXIR
docker build --tag "$broken" --build-arg SOURCE_REVISION=maintenance-test-failure "$fixture/image"
wait_ready() {
  local endpoint
  endpoint=$("$@" port app 4000)
  curl -fsS --retry 20 --retry-delay 1 --retry-all-errors --max-time 3 "http://$endpoint/readyz" >/dev/null
}

json_field() {
  python3 -c 'import json, sys; data = json.load(sys.stdin); print(data[sys.argv[1]])' "$1"
}

expect_failure() {
  if "$@"; then
    echo "Expected command to exit unsuccessfully" >&2
    return 1
  fi
}

"${target_stack[@]}" up --no-build --pull never -d --wait --wait-timeout 60
wait_ready "${target_stack[@]}"
origin="http://$("${target_stack[@]}" port app 4000)"
redirect=$(curl -sS --max-time 5 -H "Host: $PHX_HOST" -o /dev/null -w '%{http_code} %{redirect_url}' "$origin/")
if [[ "$redirect" != "301 https://$PHX_HOST/" ]]; then
  echo "Expected the public page to redirect to HTTPS, got $redirect" >&2
  exit 1
fi

# A separate tunnel on the private network must reach the mobile API using
# Docker's service name, even when the connector starts after Parcelio.
proxy_network="${prefix}-restored_default"
tunnel_request=(--silent --show-error --max-time 5 -H 'X-Forwarded-Proto: https'
  -H "Host: $PHX_HOST" http://app:4000/api/compatibility)
untrusted_status=$(docker run --rm --network "$proxy_network" --entrypoint curl "$base" \
  -o /dev/null -w '%{http_code}' "${tunnel_request[@]}")
[[ "$untrusted_status" == "503" ]]
docker run --rm --network "$proxy_network" --network-alias cloudflared --entrypoint curl "$base" \
  --fail --retry 12 --retry-delay 1 "${tunnel_request[@]}" |
  python3 -c 'import json,sys; assert 1 in json.load(sys.stdin)["api_versions"]'

# Exercise the origin as a TLS-terminating proxy on its trusted loopback peer.
proxy_get() {
  "${target_stack[@]}" exec -T app curl -fsSL --max-redirs 4 --max-time 10 \
    -H 'X-Forwarded-Proto: https' -H "Host: $PHX_HOST" "http://127.0.0.1:4000$1"
}

page=$(proxy_get /)
if [[ "$page" != *'<link rel="manifest" href="/manifest.webmanifest" crossorigin="use-credentials"'* ]]; then
  echo "The release page must link to the stable PWA manifest URL with credentials" >&2
  exit 1
fi
[[ "$(proxy_get /manifest.webmanifest | json_field display)" == "standalone" ]]
for asset in images/parcelio-192.png images/parcelio-512.png sw.js; do
  proxy_get "/$asset" >/dev/null
done
"${target_stack[@]}" exec -T app sh -ec '! grep -qs "^epmd$" /proc/[0-9]*/comm'
"${target_stack[@]}" exec -T app curl --unix-socket /run/parcelio/tracking.sock \
  -fsS --retry 15 --retry-all-errors --retry-delay 1 --max-time 3 http://tracking/health >/dev/null
"${target_stack[@]}" down --volumes
echo "Fresh installation reached readiness and served PWA assets"

"${source_stack[@]}" run --rm --no-deps -T app "$eval_path" eval "$fixture_eval" pre_upgrade < "$fixture_source"
cat > "$fixture/read-only.yaml" <<'YAML'
services:
  app:
    volumes:
      - parcelio_backups:/backups:ro
YAML
expect_failure "${source_stack[@]}" -f compose.yaml -f "$fixture/read-only.yaml" run --rm --no-deps -T app
state=$("${source_stack[@]}" run --rm --no-deps -T app "$command_path" inspect)
python3 -c 'import json,sys; assert json.load(sys.stdin)["startup"]["phase"] == "upgrade-blocked"' <<< "$state"
"${source_stack[@]}" up --no-build --pull never -d
wait_ready "${source_stack[@]}"
"${source_stack[@]}" exec -T app "$eval_path" eval "$fixture_eval" seed < "$fixture_source"

# Allow the existing scheduler to complete a real automatic backup.
for attempt in {1..30}; do
  inventory=$("${source_stack[@]}" exec -T app "$command_path" list)
  if python3 -c 'import json,sys; sys.exit(not any(e["reason"] == "automatic" for e in json.load(sys.stdin)))' <<< "$inventory"; then
    break
  fi
  if [[ "$attempt" == 30 ]]; then
    echo "Automatic backup did not complete" >&2
    exit 1
  fi
  sleep 1
done
id=$("${source_stack[@]}" exec -T app "$command_path" backup | json_field id)
"${source_stack[@]}" exec -T app "$command_path" verify "$id" >/dev/null
protected_before=$("${source_stack[@]}" exec -T app "$command_path" list |
  python3 -c 'import json,sys; print(sum(e["reason"] == "pre-upgrade" for e in json.load(sys.stdin)))')
"${source_stack[@]}" restart app
wait_ready "${source_stack[@]}"
protected_after=$("${source_stack[@]}" exec -T app "$command_path" list |
  python3 -c 'import json,sys; print(sum(e["reason"] == "pre-upgrade" for e in json.load(sys.stdin)))')
[[ "$protected_before" == 1 && "$protected_after" == 1 ]]
expect_failure "${source_stack[@]}" exec -T app "$command_path" restore "/backups/$id" --confirm
expect_failure "${source_stack[@]}" run --rm --no-deps -T app

"${source_stack[@]}" stop app
PARCELIO_IMAGE="$broken" "${source_stack[@]}" run --rm --no-deps -T app "$command_path" inspect >/dev/null
expect_failure env PARCELIO_IMAGE="$broken" "${source_stack[@]}" run --rm --no-deps -T app

state=$("${source_stack[@]}" run --rm --no-deps -T app "$command_path" inspect)
id=$(python3 -c 'import json,sys; s=json.load(sys.stdin)["startup"]; assert s["phase"] == "migrating"; print(s["recovery_point"])' <<< "$state")
expect_failure "${source_stack[@]}" run --rm --no-deps -T app
"${source_stack[@]}" cp "app:/backups/$id" "$fixture/recovery"
"${source_stack[@]}" down --volumes
export PHX_HOST=parcelio-recovered.example.test

restore_started=$SECONDS
mkdir "$fixture/import"
mv "$fixture/recovery" "$fixture/import/$id"

# Transfer the two files as the release UID without exposing the fixture directory
# with world-readable permissions or relying on host UID mappings.
"${target_drill[@]}" run --rm --no-deps -T app sh -ec 'umask 077; mkdir -p "/backups/$1"; cat >"/backups/$1/manifest.json"' sh "$id" < "$fixture/import/$id/manifest.json"
"${target_drill[@]}" run --rm --no-deps -T app sh -ec 'umask 077; cat >"/backups/$1/database.sqlite3"' sh "$id" < "$fixture/import/$id/database.sqlite3"

import_artifact=(-v "${prefix}-restored_parcelio_backups:/import:ro")
expect_failure env SECRET_KEY_BASE="$(openssl rand -hex 48)" "${target_drill[@]}" run --rm --no-deps -T "${import_artifact[@]}" app "$command_path" restore "/import/$id" --confirm
"${target_drill[@]}" run --rm --no-deps -T "${import_artifact[@]}" app "$command_path" restore "/import/$id" --confirm
expect_failure "${target_drill[@]}" run --rm --no-deps -T "${import_artifact[@]}" app "$command_path" restore "/import/$id" --confirm
"${target_drill[@]}" up --no-build --pull never -d --wait --wait-timeout 60 app
container=$("${target_drill[@]}" ps -q app)
[[ "$(docker inspect -f '{{.HostConfig.NetworkMode}} {{len .HostConfig.PortBindings}}' "$container")" == "none 0" ]]
"${target_drill[@]}" exec -T app curl -fsS --max-time 3 \
  http://127.0.0.1:4000/readyz >/dev/null
expect_failure "${target_drill[@]}" exec -T app curl -fsS --noproxy '*' --max-time 2 http://192.0.2.1
echo "The restored app is ready on loopback with no published ports or outbound network"
"${target_drill[@]}" exec -T app "$eval_path" eval "$fixture_eval" verify-restored < "$fixture_source"
printf 'Disposable recovery took %d seconds from local files to verified application state\n' "$((SECONDS - restore_started))"

"${target_drill[@]}" stop app
PARCELIO_IMAGE="$broken" "${target_drill[@]}" run --no-deps -d \
  --name "$prefix-interrupted" -e PARCELIO_TEST_INTERRUPT_MIGRATION=1 app
for attempt in {1..20}; do
  if docker exec "$prefix-interrupted" test -f /data/.test-migration-active; then
    break
  fi
  [[ "$attempt" != 20 ]]
  sleep 1
done
docker kill "$prefix-interrupted" >/dev/null
[[ "$(docker wait "$prefix-interrupted")" == 137 ]]
docker rm "$prefix-interrupted" >/dev/null
state=$("${target_drill[@]}" run --rm --no-deps -T app "$command_path" inspect)
id=$(python3 -c 'import json,sys; s=json.load(sys.stdin)["startup"]; assert s["phase"] == "migrating"; print(s["recovery_point"])' <<< "$state")
"${target_drill[@]}" run --rm --no-deps -T app "$command_path" verify "$id" >/dev/null
"${target_drill[@]}" run --rm --no-deps -T app "$eval_path" eval '
  {:ok, versions} = Parcelio.Maintenance.Database.versions(Parcelio.Maintenance.database())
  20990101000000 = List.last(versions)
'
if startup=$("${target_drill[@]}" run --rm --no-deps -T app 2>&1) || [[ "$startup" != *":recovery_required"* ]]; then
  printf 'Expected recovery_required after the migration was interrupted:\n%s\n' "$startup" >&2
  exit 1
fi
echo "An interrupted migration blocked ordinary startup"
