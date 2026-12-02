#!/usr/bin/env bash
# start.sh - `pnpm start` (and `make up`): the stage images, the API token, Laminar, then the machine.
#
# Laminar (the local trace UI, docs/configuration.md "Observability") starts first, so the machine finds
# it when it boots, and is never a reason for the machine not to start: when it cannot come up this prints
# one line and goes on. LUNA_OBSERVE=off leaves it out. The machine step is what `pnpm start` always was:
# the token and the git identity are passed in, and compose builds and waits.
set -uo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1

# --laminar-only: just Laminar (`pnpm observe`, and `pnpm dev`, which runs the machine on the host).
laminar_only=no
[ "${1:-}" = "--laminar-only" ] && laminar_only=yes
if [ "$laminar_only" = no ]; then
  pnpm images || exit $?
  pnpm api-token || exit $?
fi

# Whether something accepts connections on 127.0.0.1:PORT.
answers() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }

start_laminar() {
  if [ "${LUNA_OBSERVE:-on}" = off ]; then
    echo "Laminar: not started (LUNA_OBSERVE=off); no traces."
    return 0
  fi
  if ! docker compose --profile observe up -d --wait --wait-timeout 300 lmnr-app lmnr-frontend; then
    echo "Laminar did not start (see the output above); the machine starts without traces, and picks Laminar up by itself once 'docker compose --profile observe up -d' works. LUNA_OBSERVE=off stops trying."
    return 0
  fi
  # The app takes a few seconds after its container runs: give the machine a collector that answers.
  local waited=0 limit="${LUNA_OBSERVE_WAIT:-60}" http="${LMNR_HTTP_PORT:-8000}" grpc="${LMNR_GRPC_PORT:-8001}"
  until answers "$http" && answers "$grpc"; do
    if [ "$waited" -ge "$limit" ]; then
      echo "Laminar is starting but does not answer yet; the machine picks it up by itself once it does."
      return 0
    fi
    sleep 1
    waited=$((waited + 1))
  done
}
start_laminar
[ "$laminar_only" = yes ] && exit 0

GH_TOKEN="${GH_TOKEN:-$(gh auth token 2>/dev/null)}" \
  LUNA_GIT_NAME="${LUNA_GIT_NAME:-$(git config user.name)}" \
  LUNA_GIT_EMAIL="${LUNA_GIT_EMAIL:-$(git config user.email)}" \
  LUNA_VERSION="${LUNA_VERSION:-$(git describe --tags --always --dirty 2>/dev/null)}" \
  MACHINE_STAGE_USER="${MACHINE_STAGE_USER:-$(id -u):$(id -g)}" \
  exec docker compose up -d --build --wait
