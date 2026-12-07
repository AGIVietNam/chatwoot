#!/usr/bin/env bash
# Runs ON THE SERVER, fed through `ssh host bash -s -- <args>` by the deploy job (after two `export` lines).
# Same shape as the Avory backends: nothing is installed on the server, it uses the existing project directory
# <base>/<name> (holds the .env that is not in git) and docker compose.
#   args : base name sha ref project services keep
#   env  : GHCR_USER GHCR_TOKEN (short-lived, pull only) - COMPOSE_B64 (docker-compose.yml of the built commit)
#          INFRA        compose services that must be up first, never recreated (database, cache)
#          MIGRATE_CMD  command run with the NEW image before the swap (empty = the app migrates itself at boot)
# Project: cwz/chatwoot (rails + sidekiq roll; postgres + redis are INFRA).
set -euo pipefail

base="$1"; name="$2"; sha="$3"; ref="$4"; project="$5"; services="$6"; keep="$7"
dir="$base/$name"; wait_s="${DEPLOY_TIMEOUT:-300}"; ts=$(date +%Y%m%d-%H%M%S)
read -r -a svc <<< "${services//,/ }"
read -r -a infra <<< "${INFRA:-}"

cd "$dir" 2>/dev/null || { echo "no directory $dir; nothing changed"; exit 5; }
exec 9>"/tmp/deploy-$name.lock"
flock -w 900 9 || { echo "LOCK BUSY: another deploy of $name is running; nothing changed"; exit 3; }
[ -f .env ] || { echo "missing $dir/.env (server-side env file, not in git); nothing changed"; exit 2; }

dc() { docker compose -p "$project" -f docker-compose.yml --env-file .env "$@"; }
cids() { dc ps -a -q "${svc[@]}" 2>/dev/null || true; }
running_ref() {
  local c
  for c in $(cids); do docker inspect -f '{{.Config.Image}}' "$c"; return 0; done
  return 0
}
healthy_all() {
  local ids c st
  ids=$(cids); [ -n "$ids" ] || return 1
  for c in $ids; do
    st=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$c" 2>/dev/null || echo none)
    [ "$st" = healthy ] || [ "$st" = running ] || return 1
  done
}

old_ref=$(running_ref)
if [ "$old_ref" = "$ref" ] && healthy_all; then
  echo "SAME $project is already on ${ref#*@}; nothing to do"; exit 0
fi

# 1. image: pull by digest with a throw-away docker config, so the server's own registry login is never touched
cfg=$(mktemp -d); trap 'rm -rf "$cfg"' EXIT
[ -d "$HOME/.docker/cli-plugins" ] && ln -s "$HOME/.docker/cli-plugins" "$cfg/cli-plugins"
printf '%s' "$GHCR_TOKEN" | DOCKER_CONFIG="$cfg" docker login ghcr.io -u "$GHCR_USER" --password-stdin >/dev/null
t0=$(date +%s)
if ! DOCKER_CONFIG="$cfg" docker pull -q "$ref" >/dev/null; then
  echo "PULL FAIL for ${ref#*@} -> nothing stopped, nothing changed"; exit 1
fi
t1=$(date +%s)

# 2. keep the running image reachable by a tag so it is the rollback target and can never be pruned
rollback=""
first=$(cids | head -n1)
if [ -n "$first" ]; then
  rollback="$project:rollback-$ts"
  docker tag "$(docker inspect -f '{{.Image}}' "$first")" "$rollback"
fi

# 3. the compose file of the built commit replaces the one on the server (the old one is kept next to it)
printf '%s' "$COMPOSE_B64" | base64 -d > docker-compose.yml.new
if cmp -s docker-compose.yml.new docker-compose.yml 2>/dev/null; then
  rm -f docker-compose.yml.new
else
  [ -f docker-compose.yml ] && cp -p docker-compose.yml "docker-compose.yml.bak-$ts"
  mv docker-compose.yml.new docker-compose.yml
  echo "compose: replaced (previous kept as docker-compose.yml.bak-$ts)"
fi
export CHATWOOT_IMAGE="$ref"
restore_compose() { [ -f "docker-compose.yml.bak-$ts" ] && cp -p "docker-compose.yml.bak-$ts" docker-compose.yml || true; }
dc config -q || { echo "compose config invalid with the server .env; restoring compose"; restore_compose; exit 1; }

# 3a. infra (database, cache): started if missing, NEVER recreated, so data and uptime are untouched
if [ "${#infra[@]}" -gt 0 ]; then
  dc up -d --no-recreate --no-deps "${infra[@]}" >/dev/null
  for _ in $(seq 1 60); do
    bad=0
    for c in $(dc ps -q "${infra[@]}"); do
      st=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$c")
      [ "$st" = healthy ] || [ "$st" = running ] || bad=1
    done
    [ "$bad" = 0 ] && break
    sleep 2
  done
  [ "$bad" = 0 ] || { echo "INFRA not healthy -> nothing swapped"; restore_compose; exit 1; }
fi

# 3b. migrate BEFORE the swap with the new image and the server .env; the old container keeps serving. A failed
# migration aborts here and nothing is swapped. -T and < /dev/null: this script is read by bash from stdin, and
# without them the container would swallow the rest of the script and the deploy would end silently with exit 0.
if [ -n "${MIGRATE_CMD:-}" ]; then
  echo "migrate: $MIGRATE_CMD"
  # shellcheck disable=SC2086
  if ! timeout "$wait_s" docker compose -p "$project" -f docker-compose.yml --env-file .env run -T --rm --no-deps --pull never \
       "${svc[0]}" $MIGRATE_CMD < /dev/null; then
    echo "MIGRATE FAIL -> nothing swapped, old container untouched"
    restore_compose
    exit 4
  fi
fi

# 4. swap only the listed services; infra and every other container stay untouched
dc up -d --no-deps --pull never "${svc[@]}" >/dev/null

# 5. wait until healthy, otherwise roll back to the previous image
ok=0
for _ in $(seq 1 $((wait_s / 2))); do
  if healthy_all; then ok=1; break; fi
  for c in $(cids); do
    [ "$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$c")" = unhealthy ] && break 2
  done
  sleep 2
done
if [ "$ok" != 1 ]; then
  echo "FAIL -> rollback to ${rollback:-none}"
  for c in $(cids); do docker logs --tail 30 "$c" 2>&1 | cut -c1-200; done
  restore_compose
  if [ -n "$rollback" ]; then export CHATWOOT_IMAGE="$rollback"; dc up -d --no-deps --pull never "${svc[@]}" >/dev/null; fi
  exit 1
fi
t2=$(date +%s)
echo "OK $project sha=${sha:0:7} digest=${ref#*@} pull=$((t1 - t0))s swap_to_healthy=$((t2 - t1))s rollback_tag=${rollback:-none}"

# 6. disk: drop old images of this repo that no container uses, keep the newest $keep (0 = skip)
if [ "$keep" -gt 0 ]; then
  repo="${ref%@*}"
  used=$(for c in $(docker ps -a -q); do docker inspect -f '{{.Image}}' "$c"; done | sed 's/^sha256://' | cut -c1-12 | sort -u)
  n=0
  for id in $(docker images --no-trunc --format '{{.ID}}' "$repo" | sed 's/^sha256://' | cut -c1-12); do
    n=$((n + 1))
    if grep -qx "$id" <<< "$used"; then continue; fi
    if [ "$n" -le "$keep" ]; then continue; fi
    if docker rmi "$id" >/dev/null 2>&1; then echo "pruned $id"; fi
  done
fi
