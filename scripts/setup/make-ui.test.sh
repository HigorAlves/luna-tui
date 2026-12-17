#!/usr/bin/env bash
# make-ui.test.sh - the Makefile's UI (make-ui.sh): the help page, its filter, and the steps. Plain output: not a terminal.
# Run: bash scripts/setup/make-ui.test.sh
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UI="$HERE/make-ui.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export LUNA_NO_ANIMATION=1

FAILED=0
check() { # check "name" expected actual
  if [ "$2" = "$3" ]; then echo "  ok   $1"; else echo "  FAIL $1"; echo "       expected: $(printf '%q' "$2")"; echo "       actual:   $(printf '%q' "$3")"; FAILED=$((FAILED + 1)); fi
}

cat >"$TMP/Makefile" <<'MAKE'
##@ Setup
setup: ## Everything, step by step
doctor: ## Check what is missing

##@ App
app-build: app-generate ## [SCHEME= CONFIG=] Build Luna.app
app-quit: ## Quit a running Luna
not-listed:
MAKE

# Only the table: the lines after the banner's subtitle, before the footer.
rows() { sed -n '/^  ◆ /,$p' | sed '/^$/d' | grep -v '^  make help Q=' | grep -v '^  [A-Z][a-z]* .*\.$' || true; }

echo "help"
out=$(bash "$UI" help "$TMP/Makefile")
check "each group, its targets, and the arguments in their own column" "$(printf '%s\n' \
  '  ◆ Setup' \
  '    setup                              Everything, step by step' \
  '    doctor                             Check what is missing' \
  '  ◆ App' \
  '    app-build SCHEME= CONFIG=          Build Luna.app' \
  '    app-quit                           Quit a running Luna')" "$(rows <<<"$out")"
check "a target with no ## is left out" 0 "$(grep -c 'not-listed' <<<"$out")"
check "the footer says how to filter" 1 "$(grep -c 'make help Q=<word>' <<<"$out")"
check "no colour codes off a terminal" 0 "$(printf '%s' "$out" | LC_ALL=C grep -c $'\033' || true)"

echo "help Q=<word>"
out=$(Q=quit bash "$UI" help "$TMP/Makefile")
check "only the rows that hold the word, under their group" "$(printf '%s\n' '  ◆ App' '    app-quit                           Quit a running Luna')" "$(rows <<<"$out")"
out=$(Q=SCHEME bash "$UI" help "$TMP/Makefile")
check "the word may be in the arguments" "$(printf '%s\n' '  ◆ App' '    app-build SCHEME= CONFIG=          Build Luna.app')" "$(rows <<<"$out")"
out=$(Q=nothing bash "$UI" help "$TMP/Makefile" 2>&1); code=$?
check "no match exits 1" 1 "$code"
check "and says so" 1 "$(grep -c "No target matches 'nothing'" <<<"$out")"

echo "step"
out=$(bash "$UI" step "Say hi" bash -c 'echo hidden; exit 0'); code=$?
check "a passing step exits 0" 0 "$code"
check "one row with the label and its time" 1 "$(grep -cE '^    ✔  Say hi +[0-9]+s$' <<<"$out")"
check "its output stays quiet" 0 "$(grep -c hidden <<<"$out")"
out=$(bash "$UI" step "Break" bash -c 'echo why it broke; exit 3' 2>&1); code=$?
check "a failing step exits with the command's code" 3 "$code"
check "one row that says it failed" 1 "$(grep -cE '^    ✖  Break +failed, exit 3$' <<<"$out")"
check "then the command's output" 1 "$(grep -c '^      why it broke$' <<<"$out")"
check "and how to see everything" 1 "$(grep -c 'DEBUG=1' <<<"$out")"
out=$(DEBUG=1 bash "$UI" step "Loud" bash -c 'echo streamed')
check "DEBUG=1 streams the output" 1 "$(grep -c '^streamed$' <<<"$out")"

echo "messages"
check "ok" "  ✔  all done" "$(bash "$UI" ok "all done")"
check "info" "  ◆  note" "$(bash "$UI" info note)"
check "warn" "  ▲  careful" "$(bash "$UI" warn careful)"
out=$(bash "$UI" error broken 2>&1); code=$?
check "error goes to stderr and exits 1" "1|  ✖  broken" "$code|$out"
check "a header is its title between two rules" 3 "$(bash "$UI" header "Build" "Luna, Debug" | grep -cE '^  (━+|Build|Luna, Debug)$' | tr -d ' ' | awk '{print ($1>=3)?3:$1}')"

echo
if [ "$FAILED" -eq 0 ]; then echo "all passed"; else echo "$FAILED failed"; exit 1; fi
