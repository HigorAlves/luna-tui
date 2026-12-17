#!/usr/bin/env bash
# update.test.sh - `make update` (update.sh) against a temp origin and clone, with `pnpm` replaced by a stub that writes down its calls.
# Run: bash scripts/setup/update.test.sh
set -uo pipefail
SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

FAILED=0
check() { # check "name" expected actual
  if [ "$2" = "$3" ]; then echo "  ok   $1"; else echo "  FAIL $1"; echo "       expected: $(printf '%q' "$2")"; echo "       actual:   $(printf '%q' "$3")"; FAILED=$((FAILED + 1)); fi
}
git_in() { # git_in dir args...
  local dir=$1
  shift
  git -C "$dir" -c user.name=t -c user.email=t@t -c init.defaultBranch=main "$@"
}

# checkout: sets DIR, ORIGIN and CLONE (a clone of ORIGIN, which holds a copy of scripts/) and a `pnpm` that only says what it was asked.
n=0
checkout() {
  n=$((n + 1))
  DIR="$TMP/case$n"
  ORIGIN="$DIR/origin"
  CLONE="$DIR/clone"
  mkdir -p "$ORIGIN" "$DIR/bin"
  cp -R "$SCRIPTS" "$ORIGIN/scripts"
  git_in "$ORIGIN" init -q
  git_in "$ORIGIN" add -A
  git_in "$ORIGIN" commit -qm one
  git_in "$DIR" clone -q "$ORIGIN" "$CLONE"
  printf '#!/bin/sh\necho "pnpm $*" >> "%s/ran"\n' "$DIR" >"$DIR/bin/pnpm"
  chmod +x "$DIR/bin/pnpm"
}

# run_update: runs the clone's update.sh with no input; sets STATUS and RAN (what the stub was asked, empty when nothing ran).
run_update() {
  rm -f "$DIR/ran"
  PATH="$DIR/bin:$PATH" HOME="$DIR" GIT_CONFIG_NOSYSTEM=1 LUNA_BANNER_SHOWN=1 bash "$CLONE/scripts/setup/update.sh" </dev/null >/dev/null 2>&1
  STATUS=$?
  RAN=""
  if [ -f "$DIR/ran" ]; then RAN=$(cat "$DIR/ran"; printf x); RAN=${RAN%x}; fi
}

echo "make update"
checkout
git_in "$ORIGIN" commit -q --allow-empty -m two
run_update
check "fast-forwards, installs and starts, asking nothing" $'0\npnpm install --frozen-lockfile\npnpm start\n' "$STATUS"$'\n'"$RAN"
check "the clone holds the new commit" two "$(git_in "$CLONE" log -1 --format=%s)"

checkout
printf 'mine' >"$CLONE/scripts/start.sh"
run_update
check "leaves a checkout alone that has changes" $'1\n' "$STATUS"$'\n'"$RAN"

checkout
git_in "$ORIGIN" commit -q --allow-empty -m theirs
git_in "$CLONE" commit -q --allow-empty -m mine
run_update
check "leaves a checkout alone that went another way" $'1\n' "$STATUS"$'\n'"$RAN"
check "the clone keeps its own commit" mine "$(git_in "$CLONE" log -1 --format=%s)"

checkout
git_in "$CLONE" checkout -q --detach
run_update
check "leaves a checkout alone that is on no branch" $'1\n' "$STATUS"$'\n'"$RAN"

echo
if [ "$FAILED" -eq 0 ]; then echo "all passed"; else echo "$FAILED failed"; exit 1; fi
