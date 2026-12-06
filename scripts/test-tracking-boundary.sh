#!/usr/bin/env bash
set -euo pipefail

suffix="$$-$RANDOM"
image="${PARCELIO_TRACKING_TEST_IMAGE:-parcelio-tracking-boundary:test}"
container="parcelio-tracking-boundary-$suffix"
volume="parcelio-tracking-boundary-$suffix"
network="parcelio-tracking-boundary-$suffix"
passed=false

cleanup() {
  if [[ "$passed" != true ]]; then
    docker logs "$container" 2>/dev/null || true
  fi

  docker rm -f "$container" >/dev/null 2>&1 || true
  docker volume rm "$volume" >/dev/null 2>&1 || true
  docker network rm "$network" >/dev/null 2>&1 || true
}
trap cleanup EXIT

docker build --tag "$image" -f Dockerfile.tracking .
docker volume create "$volume" >/dev/null
docker network create "$network" >/dev/null
docker run -d --name "$container" \
  --network "$network" \
  --read-only \
  --tmpfs /tmp:size=64m,mode=1777 \
  --tmpfs /run/lock:size=1m,mode=0755 \
  --cap-drop ALL \
  --cap-add NET_ADMIN \
  --cap-add SETUID \
  --cap-add SETGID \
  --cap-add SETPCAP \
  --security-opt no-new-privileges:true \
  --pids-limit 256 \
  --memory 768m \
  --mount "type=volume,source=$volume,target=/run/parcelio" \
  "$image" >/dev/null

for _ in $(seq 1 30); do
  health=$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$container")
  [[ "$health" == healthy ]] && break
  [[ "$health" == unhealthy ]] && exit 1
  sleep 1
done

[[ "${health:-}" == healthy ]]
docker exec "$container" sh -ec '
  awk '\''/^Uid:/ {if ($2 != 1000) exit 1} /^CapEff:/ {if ($2 != "0000000000000000") exit 1} /^NoNewPrivs:/ {if ($2 != 1) exit 1}'\'' /proc/1/status
  test -S /run/parcelio/tracking.sock
  test "$(stat -c %a /run/parcelio/tracking.sock)" = 666
  awk '\''NR > 1 && $2 ~ /:1F90$/ && $4 == "0A" {exit 1}'\'' /proc/net/tcp /proc/net/tcp6
'
docker exec --user 1000:1000 "$container" \
  node /usr/local/lib/parcelio-tracking/health.mjs
docker exec --user 1000:1000 "$container" node -e '
  fetch("https://example.com", {signal: AbortSignal.timeout(10000)})
    .then(response => process.exit(response.ok ? 0 : 1))
    .catch(() => process.exit(1))
'

if docker exec --user 1000:1000 "$container" node -e '
  fetch("http://169.254.169.254/latest/meta-data/", {signal: AbortSignal.timeout(3000)})
    .then(() => process.exit(0))
    .catch(() => process.exit(1))
'; then
  echo "tracking engine reached a blocked metadata address" >&2
  exit 1
fi

passed=true
echo "Tracking boundary is healthy, unprivileged, socket-only, and blocks metadata egress"
