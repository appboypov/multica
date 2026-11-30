#!/usr/bin/env bash
# The full check: it runs on the Mac from this checkout on the head of main.
# No review or release runs it or waits for it.
#
# It runs scripts/full-check-stages.sh straight in this checkout. Full checks
# on this Mac queue behind each other and share one Turborepo cache server,
# the multica-turbo-cache container on 127.0.0.1:41230. Unit tests run only
# for the files this checkout changes against origin/main, so on main every
# unit test runs.
set -euo pipefail

STATE="$HOME/.local/state/multica-full-check"
CACHE_CONTAINER=multica-turbo-cache
CACHE_PORT=41230

ROOT=$(git rev-parse --show-toplevel)
cd "$ROOT"
mkdir -p "$STATE"
chmod 700 "$STATE"
if [ -z "${MULTICA_FULL_CHECK_QUEUED:-}" ]; then
  status=0
  MULTICA_FULL_CHECK_QUEUED=1 lockf -ks -t 0 "$STATE/queue.lock" "$0" "$@" || status=$?
  # lockf exits 75 when another full check holds the queue.
  if [ "$status" -eq 75 ]; then
    echo "full-check: waiting for the full-check queue"
    exec env MULTICA_FULL_CHECK_QUEUED=1 lockf -k "$STATE/queue.lock" "$0" "$@"
  fi
  exit "$status"
fi

git fetch -q origin
# The check runs on the working tree with its untracked files, so their changes count too.
CHANGED=()
while IFS= read -r f; do CHANGED+=("$f"); done < <(
  git diff --name-only "$(git merge-base origin/main HEAD)"
  git ls-files --others --exclude-standard
)

[ -s "$STATE/turbo-token" ] || (umask 077 && openssl rand -hex 32 >"$STATE/turbo-token")
TOKEN=$(cat "$STATE/turbo-token")
if ! docker container inspect "$CACHE_CONTAINER" >/dev/null 2>&1; then
  docker run -d --name "$CACHE_CONTAINER" --restart unless-stopped -p "127.0.0.1:$CACHE_PORT:3000" \
    -e TURBO_TOKEN="$TOKEN" -e STORAGE_PROVIDER=local -e STORAGE_PATH=turborepocache \
    -v "$STATE/turbo-cache:/tmp/turborepocache" ducktors/turborepo-remote-cache:2.14.3 >/dev/null
fi
docker start "$CACHE_CONTAINER" >/dev/null

echo "full-check: $(git rev-parse --short HEAD), ${#CHANGED[@]} changed files against origin/main"
exec env TURBO_API="http://127.0.0.1:$CACHE_PORT" TURBO_TEAM=multica TURBO_TOKEN="$TOKEN" \
  bash scripts/full-check-stages.sh ${CHANGED[@]+"${CHANGED[@]}"}
