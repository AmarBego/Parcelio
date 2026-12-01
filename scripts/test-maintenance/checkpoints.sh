#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/../.."

umask 077
fixture=$(mktemp -d /tmp/parcelio-checkpoints.XXXXXX)
prefix="parcelio-cut-$(basename "$fixture" | tr '[:upper:].' '[:lower:]-')"
image="$prefix:checkpoints"
export PHX_HOST=parcelio-checkpoints.example.test
export SECRET_KEY_BASE="$(openssl rand -hex 48)"
export PARCELIO_PORT=0 PARCELIO_IMAGE="$image"
source_stack=(docker compose --env-file /dev/null -p "$prefix")
target_stack=(docker compose --env-file /dev/null -p "$prefix-restore")
target_drill=("${target_stack[@]}" -f compose.yaml -f compose.recovery-drill.yaml)
command_path=/app/bin/parcelio-maintenance
release=/app/bin/parcelio

cleanup() {
  docker rm -f "$prefix-worker" >/dev/null 2>&1 || true
  "${source_stack[@]}" down --volumes >/dev/null 2>&1 || true
  "${target_stack[@]}" down --volumes >/dev/null 2>&1 || true
  docker image rm "$image" >/dev/null 2>&1 || true
  rm -rf -- "$fixture"
}
trap cleanup EXIT

cp -a Dockerfile .dockerignore LICENSE config mix.exs mix.lock assets lib priv rel "$fixture/"
cp scripts/test-maintenance/checkpoints.c "$fixture/"
cat >> "$fixture/Dockerfile" <<'DOCKER'

FROM build AS checkpoint-build
COPY checkpoints.c /tmp/checkpoints.c
RUN cc -Wall -Wextra -Werror -fPIC -shared -o /tmp/checkpoints.so /tmp/checkpoints.c -ldl

FROM runtime AS checkpoints
COPY --from=checkpoint-build /tmp/checkpoints.so /app/checkpoints.so
DOCKER
docker build --tag "$image" "$fixture"

json_id() {
  python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])'
}

inventory() {
  "${source_stack[@]}" exec -T app "$command_path" list
}

assert_rejected() {
  local reason=$1
  local output
  shift
  if output=$("$@" 2>&1) || [[ "$output" != *"Parcelio maintenance: $reason"* ]]; then
    printf 'Expected rejection %s, received:\n%s\n' "$reason" "$output" >&2
    return 1
  fi
}

kill_at() {
  local checkpoint=$1
  shift
  local -a stack
  if [[ "$checkpoint" == *restore* ]]; then
    stack=("${target_drill[@]}")
  else
    stack=("${source_stack[@]}")
  fi
  "${stack[@]}" run --no-deps -d --name "$prefix-worker" \
    -e LD_PRELOAD=/app/checkpoints.so -e PARCELIO_TEST_CHECKPOINT="$checkpoint" "$@" >/dev/null

  for ((attempt=0; attempt<100; attempt++)); do
    if [[ "$(docker exec "$prefix-worker" cat /tmp/parcelio-checkpoint 2>/dev/null || true)" == "$checkpoint" ]]; then
      docker kill "$prefix-worker" >/dev/null
      [[ "$(docker wait "$prefix-worker")" == 137 ]]
      docker rm "$prefix-worker" >/dev/null
      echo "Killed container at $checkpoint"
      return
    fi
    if [[ "$(docker inspect -f '{{.State.Running}}' "$prefix-worker")" != true ]]; then
      break
    fi
    sleep 0.2
  done
  docker logs "$prefix-worker" >&2
  echo "Checkpoint was not reached: $checkpoint" >&2
  return 1
}

"${source_stack[@]}" up --no-build --no-deps -d --wait --wait-timeout 45 app
"${source_stack[@]}" exec -T app "$release" eval '
  {:ok, _, _} = Ecto.Migrator.with_repo(Parcelio.Repo, fn repo ->
    repo.insert!(%Parcelio.Maintenance.Preferences{id: 1, automatic: false, daily: 1, weekly: 0, monthly: 0})
  end)
'
original=$("${source_stack[@]}" exec -T app "$command_path" backup | json_id)

kill_at sqlite-page-written app "$command_path" backup
python3 -c 'import json,sys; assert [e["id"] for e in json.load(sys.stdin)] == [sys.argv[1]]' "$original" <<< "$(inventory)"
"${source_stack[@]}" exec -T app "$command_path" verify "$original" >/dev/null
"${source_stack[@]}" exec -T app sh -ec 'test -s "$(find /backups -path "/backups/.parcelio-snapshot-*/database.sqlite3" -print -quit)"'

kill_at backup-renamed app "$command_path" backup
second=$(inventory | python3 -c 'import json,sys; ids={e["id"] for e in json.load(sys.stdin)}; assert len(ids)==2; ids.remove(sys.argv[1]); print(ids.pop())' "$original")
"${source_stack[@]}" exec -T app "$command_path" verify "$second" >/dev/null

# Hold a shared lock while only one file has been copied, then complete the export.
"${source_stack[@]}" exec -T app sh -ec '
  umask 077
  mkdir /tmp/parcelio-export
  exec 9</backups/.maintenance.lock
  flock -s -w 30 9
  cp "/backups/$1/manifest.json" /tmp/parcelio-export/
  for i in $(seq 1 150); do
    if test -f /tmp/parcelio-copy-rest; then
      cp "/backups/$1/database.sqlite3" /tmp/parcelio-export/
      exit
    fi
    sleep 0.2
  done
  exit 1
' sh "$original" &
copy_pid=$!
for ((attempt=0; attempt<100; attempt++)); do
  if "${source_stack[@]}" exec -T app test -f /tmp/parcelio-export/manifest.json; then
    break
  fi
  sleep 0.2
done
"${source_stack[@]}" exec -T app test -f /tmp/parcelio-export/manifest.json
assert_rejected invalid_manifest "${source_stack[@]}" exec -T app "$command_path" verify-path /tmp/parcelio-export
assert_rejected operation_in_progress "${source_stack[@]}" exec -T app "$command_path" remove "$original" --confirm
assert_rejected operation_in_progress "${source_stack[@]}" exec -T app "$command_path" backup
"${source_stack[@]}" exec -T app touch /tmp/parcelio-copy-rest
wait "$copy_pid"
[[ "$("${source_stack[@]}" exec -T app "$command_path" verify-path /tmp/parcelio-export | json_id)" == "$original" ]]
echo "The shared lock protected the source, and verification rejected the partial copy"

kill_at retention-file-deleted app "$command_path" backup
latest=$(inventory | python3 -c 'import json,sys; entries=json.load(sys.stdin); assert len(entries)==2; print(entries[0]["id"])')
"${source_stack[@]}" exec -T app "$command_path" verify "$latest" >/dev/null
"${source_stack[@]}" exec -T app sh -ec 'test "$(find /backups/.parcelio-retired-* -type f | wc -l)" -eq 1'
"${source_stack[@]}" exec -T app "$command_path" backup >/dev/null
"${source_stack[@]}" exec -T app sh -ec 'test -z "$(find /backups -maxdepth 1 -name ".parcelio-retired-*" -print -quit)"'
latest=$(inventory | python3 -c 'import json,sys; entries=json.load(sys.stdin); assert len(entries)==1; print(entries[0]["id"])')
"${source_stack[@]}" exec -T app "$command_path" verify "$latest" >/dev/null
"${source_stack[@]}" exec -T app test ! -e "/backups/$original"
[[ "$("${source_stack[@]}" exec -T app "$command_path" verify-path /tmp/parcelio-export | json_id)" == "$original" ]]

import_volume=(-v "${prefix}_parcelio_backups:/import:ro")
kill_at before-restore-link "${import_volume[@]}" app "$command_path" restore "/import/$latest" --confirm
"${target_drill[@]}" run --rm --no-deps -T app sh -ec 'test ! -e /data/parcelio.db'
kill_at restore-linked "${import_volume[@]}" app "$command_path" restore "/import/$latest" --confirm
assert_rejected restore_requires_empty_volume "${target_drill[@]}" run --rm --no-deps -T "${import_volume[@]}" app "$command_path" restore "/import/$latest" --confirm
"${target_drill[@]}" up --no-build -d --wait --wait-timeout 45 app
"${target_drill[@]}" exec -T app "$release" eval '
  {:ok, versions} = Parcelio.Maintenance.Database.verify(Parcelio.Maintenance.database())
  ^versions = Parcelio.Maintenance.Database.known_migrations()
'
echo "All snapshot, publication, retention, and restore interruption checks passed"
