#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/../.."

legacy=$(docker image inspect --format '{{.Id}}' "${1:?Supply a local pre-maintenance Parcelio image}")
docker run --rm --network none --entrypoint sh "$legacy" -ec 'test ! -e /app/bin/parcelio-maintenance'

umask 077
fixture=$(mktemp -d /tmp/parcelio-legacy.XXXXXX)
prefix="parcelio-rollback-$(basename "$fixture" | tr '[:upper:].' '[:lower:]-')"
current="$prefix:maintenance"
export PHX_HOST=parcelio-rollback.example.test SECRET_KEY_BASE="$(openssl rand -hex 48)"
export PARCELIO_PORT=0 PARCELIO_IMAGE="$current"
source_stack=(docker compose --env-file /dev/null -p "$prefix")
target_stack=(docker compose --env-file /dev/null -p "$prefix-restored")
target_drill=("${target_stack[@]}" -f compose.yaml -f compose.recovery-drill.yaml)
release=/app/bin/parcelio
command_path=/app/bin/parcelio-maintenance

cleanup() {
  "${source_stack[@]}" down --volumes >/dev/null 2>&1 || true
  "${target_stack[@]}" down --volumes >/dev/null 2>&1 || true
  "${source_stack[@]}" -f "$fixture/legacy.yaml" down --volumes >/dev/null 2>&1 || true
  docker image rm "$current" >/dev/null 2>&1 || true
  rm -rf -- "$fixture"
}
trap cleanup EXIT

# The original image ran with just its data volume and used its default command.
cat > "$fixture/legacy.yaml" <<'YAML'
services:
  app:
    image: ${PARCELIO_IMAGE}
    environment:
      PHX_HOST: ${PHX_HOST}
      SECRET_KEY_BASE: ${SECRET_KEY_BASE}
    network_mode: none
    volumes:
      - parcelio_data:/data
volumes:
  parcelio_data:
YAML
legacy_source=("${source_stack[@]}" -f "$fixture/legacy.yaml")

legacy_ready() {
  local container
  container=$("$@" ps -q app)
  docker run --rm --network "container:$container" --entrypoint curl "$current" \
    -fsS --retry 20 --retry-all-errors --retry-delay 1 --max-time 3 \
    http://127.0.0.1:4000/users/log-in >/dev/null
}

docker build --tag "$current" --build-arg SOURCE_REVISION=legacy-rollback-test .
PARCELIO_IMAGE="$legacy" "${legacy_source[@]}" up -d --pull never
legacy_ready "${legacy_source[@]}"

"${legacy_source[@]}" exec -T app "$release" eval '
  alias Parcelio.{Accounts.User, Repo, Tracking.Parcel}
  {:ok, _, _} = Ecto.Migrator.with_repo(Repo, fn repo ->
    password = "Backup rollback fixture password"
    user =
      %User{role: :administrator}
      |> User.registration_changeset(%{
        display_name: "Restore fixture",
        email: "rollback@example.test",
        password: password,
        password_confirmation: password
      })
      |> repo.insert!()
    _ = Parcelio.Accounts.generate_user_session_token(user)
    prefs = %{tracking_number: "DEMO-LEGACY", name: "Restored legacy parcel", visibility: :private}
    %Parcel{user_id: user.id, next_refresh_at: DateTime.add(DateTime.utc_now(:second), 14, :day)}
    |> Parcel.changeset(prefs)
    |> repo.insert!()
  end)
'
"${legacy_source[@]}" stop app
"${source_stack[@]}" up -d --no-build --no-deps --wait --wait-timeout 45 app

backup=$("${source_stack[@]}" exec -T app "$command_path" list |
  python3 -c 'import json,sys; print(json.dumps(next(e for e in json.load(sys.stdin) if e["reason"] == "pre-upgrade")))')
id=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])' <<< "$backup")
migrations=$(python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["migrations"]))' <<< "$backup")
echo "Captured pre-upgrade schema $migrations"

"${target_drill[@]}" run --rm --no-deps -T -v "${prefix}_parcelio_backups:/import:ro" \
  app "$command_path" restore "/import/$id" --confirm
"${target_drill[@]}" run --rm --no-deps -T app "$release" eval '
  [expected] = System.argv()
  {:ok, versions} = Parcelio.Maintenance.Database.versions(Parcelio.Maintenance.database())
  ^versions = Jason.decode!(expected)
' "$migrations"

PARCELIO_IMAGE="$legacy" "${target_drill[@]}" up -d --no-build --pull never app
legacy_ready "${target_drill[@]}"
"${target_drill[@]}" exec -T app "$release" eval '
  alias Parcelio.{Accounts, Accounts.Scope, Accounts.UserToken, Repo, Tracking}
  [expected] = System.argv()
  {:ok, _, _} = Ecto.Migrator.with_repo(Repo, fn repo ->
    versions = repo.query!("SELECT version FROM schema_migrations ORDER BY version").rows |> List.flatten()
    ^versions = Jason.decode!(expected)
    %Accounts.User{role: :administrator, id: id} =
      user = Accounts.get_user_by_email_and_password("rollback@example.test", "Backup rollback fixture password")
    [%Tracking.Parcel{user_id: ^id, visibility: :private, name: "Restored legacy parcel"}] =
      Tracking.list(Scope.for_user(user), :active, "", %{})
    {:error, :initialized} = Accounts.Household.issue_setup()
    0 = repo.aggregate(UserToken, :count)
  end)
' "$migrations"
echo "The original image reopened the restored database with the exact old migration list"
