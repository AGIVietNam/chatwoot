#!/usr/bin/env bash
# Runs ON THE SERVER, fed through `ssh host bash -s -- <args>` by the deploy job, right after a healthy deploy.
# Prunes old rollback tags so the disk cannot fill up with one image per deploy: every successful deploy tags a
# `rollback-<ts>` for its own rollback path, and nothing removes them. 2026-12-11 the dev server hit 100% disk
# partly because 31 rollback images (about 20 GB) had accumulated.
#
#   args  : keep (number of newest rollback tags to keep per repository; the running image is never touched)
# Safety:
#   - only tags named exactly `rollback-YYYYMMDD-HHMMSS` are pruned (never `develop`, `sha-*`, `<none>`);
#   - the newest $keep per repository are kept (lexical sort on the timestamp == chronological);
#   - the image any container is running, and the newest rollback tag per repo, are skipped explicitly.
set -euo pipefail

keep="${1:-2}"
case "$keep" in ''|*[!0-9]*) echo "invalid keep: $keep" >&2; exit 2;; esac

# Image ids every container references (short and long forms), to skip.
running_ids=$(for c in $(docker ps -a -q); do docker inspect -f '{{.Image}}' "$c"; done | sort -u)

# Newest rollback tag per repository, to keep regardless of the count.
newest=$(docker images --format '{{.Repository}}|{{.Tag}}' \
  | awk -F'|' '$2 ~ /^rollback-[0-9]{8}-[0-9]{6}$/' \
  | sort -t'|' -k1,1 -k2,2r \
  | awk -F'|' '!seen[$1]++ { print $1"|"$2 }')

pruned=0
while IFS='|' read -r repo tag; do
  [ -n "$repo" ] || continue
  id=$(docker images -q --no-trunc "$repo:$tag")
  [ -n "$id" ] || continue
  # Skip anything a container is running, and the newest per repo.
  echo "$running_ids" | grep -qx "$id" && continue
  echo "$newest" | grep -qx "$repo|$tag" && continue
  if docker rmi "$repo:$tag" >/dev/null 2>&1; then
    echo "pruned rollback $repo:$tag"
    pruned=$((pruned + 1))
  else
    echo "skip (in use or gone) $repo:$tag"
  fi
done < <(docker images --format '{{.Repository}}|{{.Tag}}' \
  | awk -F'|' '$2 ~ /^rollback-[0-9]{8}-[0-9]{6}$/' \
  | sort -t'|' -k1,1 -k2,2r \
  | awk -F'|' -v k="$keep" '{ n[$1]++; if (n[$1] > k) print $1"|"$2 }')

echo "rollback prune: removed $pruned image(s), kept the newest $keep per repository"
