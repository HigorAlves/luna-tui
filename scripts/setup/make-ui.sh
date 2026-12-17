#!/usr/bin/env bash
# make-ui.sh - the Makefile's UI as a command, so every recipe looks the same.
#
#   make-ui.sh help MAKEFILE...   the banner, each group and its targets, a hint; Q=<word> filters the rows
#   make-ui.sh banner SUBTITLE    Luna's banner
#   make-ui.sh header TITLE [SUB] a title between two rules
#   make-ui.sh section TITLE      a group's title
#   make-ui.sh step LABEL CMD...  run quietly: one row and its time, the output only when it fails (DEBUG=1 streams it)
#   make-ui.sh ok|info|warn|error MESSAGE   (error exits 1)
set -uo pipefail
SETUP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SETUP_DIR/helpers/banner.sh"
source "$SETUP_DIR/helpers/steps.sh"

cmd="${1:-}"; shift || true
case "$cmd" in
  help)
    files=("$@"); [ ${#files[@]} -gt 0 ] || files=(Makefile)
    table=$(make_help "${files[@]}") || exit 1
    banner_show "make <target>${Q:+  ·  $Q}"
    printf '%s\n' "$table"
    make_help_footer ;;
  banner)  banner_show "${1:-}" ;;
  header)  step_header "$@" ;;
  section) step_group "$@" ;;
  step)    run_step "$@" ;;
  ok)      step_ok "$@" ;;
  info)    step_info "$@" ;;
  warn)    step_warn "$@" ;;
  error)   step_error "$@"; exit 1 ;;
  *) echo "usage: make-ui.sh help|banner|header|section|step|ok|info|warn|error ..." >&2; exit 2 ;;
esac
