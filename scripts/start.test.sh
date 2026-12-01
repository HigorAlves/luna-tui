#!/usr/bin/env bash
# start.test.sh - what `pnpm start` runs and in which order, with `pnpm`, `docker`, `gh` and `git` replaced
# by stubs that write down their calls. Run: bash scripts/start.test.sh
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"

FAILED=0
check() { # check "name" expected actual
  if [ "$2" = "$3" ]; then echo "  ok   $1"; else echo "  FAIL $1"; echo "       expected: $(printf '%q' "$2")"; echo "       actual:   $(printf '%q' "$3")"; FAILED=$((FAILED + 1)); fi
}

# Each stub appends its arguments (and, for the machine's compose call, the environment it was given) to $CALLS.
cat >"$TMP/bin/pnpm" <<'STUB'
#!/usr/bin/env bash
echo "pnpm $*" >>"$CALLS"
STUB
cat >"$TMP/bin/docker" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *" --profile observe "*) echo "docker $*" >>"$CALLS"; [ -z "${FAKE_OBSERVE_FAILS:-}" ] || { echo "pull access denied" >&2; exit 1; } ;;
  *) echo "docker $* [GH_TOKEN=${GH_TOKEN:-} NAME=${LUNA_GIT_NAME:-} EMAIL=${LUNA_GIT_EMAIL:-} STAGE_USER=${MACHINE_STAGE_USER:-}]" >>"$CALLS"; exit "${FAKE_MACHINE_EXIT:-0}" ;;
esac
STUB
cat >"$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "gh-token"
STUB
cat >"$TMP/bin/git" <<'STUB'
#!/usr/bin/env bash
case "$*" in "config user.name") echo "Ada" ;; "config user.email") echo "ada@example.com" ;; esac
STUB
chmod +x "$TMP/bin/"*

# run_start [VAR=value ...]: runs the script; sets OUT (what it printed), CODE and $CALLS (what it ran).
run_start() {
  CALLS="$TMP/calls"; : >"$CALLS"
  OUT=$(env -u GH_TOKEN -u LUNA_GIT_NAME -u LUNA_GIT_EMAIL -u MACHINE_STAGE_USER -u LUNA_OBSERVE PATH="$TMP/bin:$PATH" CALLS="$CALLS" HOME="$TMP/home" LUNA_OBSERVE_WAIT=0 "$@" bash -c 'bash "$0" $LUNA_ARGS' "$HERE/start.sh" 2>&1)
  CODE=$?
}
MACHINE="docker compose up -d --build --wait [GH_TOKEN=gh-token NAME=Ada EMAIL=ada@example.com STAGE_USER=$(id -u):$(id -g)]"
OBSERVE="docker compose --profile observe up -d --wait --wait-timeout 300 lmnr-app lmnr-frontend"

echo "by default"
run_start
check "builds the images, makes the token, starts Laminar, then the machine, in that order" "pnpm images
pnpm api-token
$OBSERVE
$MACHINE" "$(cat "$CALLS")"
check "exits 0" 0 "$CODE"

echo "LUNA_OBSERVE=off"
run_start LUNA_OBSERVE=off
check "leaves Laminar out" "pnpm images
pnpm api-token
$MACHINE" "$(cat "$CALLS")"
case "$OUT" in *"LUNA_OBSERVE=off"*) r=said ;; *) r=silent ;; esac
check "says why Laminar is not started" said "$r"

echo "a Laminar that cannot start"
run_start FAKE_OBSERVE_FAILS=1
check "still starts the machine" "$MACHINE" "$(tail -n 1 "$CALLS")"
check "exits 0" 0 "$CODE"
check "prints one line naming Laminar and what to do" 1 "$(grep -c '^Laminar did not start' <<<"$OUT")"

echo "the machine failing to start"
run_start FAKE_MACHINE_EXIT=3
check "is the script's failure" 3 "$CODE"

echo "--laminar-only (pnpm dev, pnpm observe)"
run_start LUNA_ARGS=--laminar-only
check "starts Laminar and nothing else" "$OBSERVE" "$(cat "$CALLS")"
run_start LUNA_ARGS=--laminar-only FAKE_OBSERVE_FAILS=1
check "and still exits 0 when it cannot" 0 "$CODE"

echo "the values the user sets"
run_start GH_TOKEN=mine LUNA_GIT_NAME=Bob MACHINE_STAGE_USER=1:2
check "are kept over the defaults" "docker compose up -d --build --wait [GH_TOKEN=mine NAME=Bob EMAIL=ada@example.com STAGE_USER=1:2]" "$(tail -n 1 "$CALLS")"

echo
if [ "$FAILED" -eq 0 ]; then echo "all passed"; else echo "$FAILED failed"; exit 1; fi
