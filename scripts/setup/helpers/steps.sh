#!/usr/bin/env bash
# steps.sh - the Makefile's look: Luna's palette, rules and headers, quiet steps with their time, and the help page.
# Bash 3.2: make runs /bin/bash on macOS. Plain text off a terminal or with NO_COLOR, so logs and tests read clean.

# UI_COLOR: 0 plain, 1 256 colours, 2 true colour.
if [ -n "${NO_COLOR:-}" ] || [ ! -t 1 ]; then UI_COLOR=0
elif [ "${COLORTERM:-}" = truecolor ] || [ "${COLORTERM:-}" = 24bit ]; then UI_COLOR=2
else UI_COLOR=1; fi

# luna_fg R G B: a foreground colour at the terminal's depth.
luna_fg() {
  case $UI_COLOR in
    0) ;;
    2) printf '\033[38;2;%s;%s;%sm' "$1" "$2" "$3" ;;
    *) printf '\033[38;5;%sm' $((16 + 36 * (($1 * 5 + 127) / 255) + 6 * (($2 * 5 + 127) / 255) + ($3 * 5 + 127) / 255)) ;;
  esac
}
# The banner's colours: the cream moon, the violet of LUNA, the dim of its subtitle.
C_MOON=$(luna_fg 252 243 220); C_VIOLET=$(luna_fg 167 139 250); C_DIM=$(luna_fg 140 140 170)
C_GREEN=$(luna_fg 120 220 160); C_AMBER=$(luna_fg 255 190 90); C_RED=$(luna_fg 255 95 110)
C_BOLD=''; C_RST=''
if [ "$UI_COLOR" -gt 0 ]; then C_BOLD=$'\033[1m'; C_RST=$'\033[0m'; fi

# step_rule: a line that fades from LUNA's violet to the moon's cream.
step_rule() {
  local n=46 i line=""
  for ((i = 0; i < n; i++)); do
    line+="$(luna_fg $((167 + 85 * i / (n - 1))) $((139 + 104 * i / (n - 1))) $((250 - 30 * i / (n - 1))))━"
  done
  printf '  %s%s\n' "$line" "$C_RST"
}

step_header() {
  echo; step_rule
  printf '  %s%s%s\n' "$C_BOLD" "$1" "$C_RST"
  [ -n "${2:-}" ] && printf '  %s%s%s\n' "$C_DIM" "$2" "$C_RST"
  step_rule
}

step_group() { printf '\n  %s◆%s %s%s%s\n' "$C_VIOLET" "$C_RST" "$C_BOLD" "$1" "$C_RST"; }

step_ok()    { printf '  %s✔%s  %s\n' "$C_GREEN" "$C_RST" "$*"; }
step_info()  { printf '  %s◆%s  %s\n' "$C_VIOLET" "$C_RST" "$*"; }
step_warn()  { printf '  %s▲%s  %s\n' "$C_AMBER" "$C_RST" "$*"; }
step_error() { printf '  %s✖%s  %s\n' "$C_RED" "$C_RST" "$*" >&2; }

# step_row ICON COLOUR LABEL [DETAIL]: one aligned result line.
step_row() {
  local label="$3"
  [ ${#label} -gt 36 ] && label="${label:0:35}…"
  printf '    %s%s%s  %-36s %s%s%s\n' "$2" "$1" "$C_RST" "$label" "$C_DIM" "${4:-}" "$C_RST"
}

# run_step LABEL CMD...: one row and its time; the command's output only when it fails. DEBUG=1 streams it.
# Returns the command's exit code.
run_step() {
  local label="$1"; shift
  local log="" pid rc start=$SECONDS i=0 frames=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
  if [ "${DEBUG:-0}" != 0 ]; then
    printf '    %s$ %s%s\n' "$C_DIM" "$*" "$C_RST"
    "$@" && rc=0 || rc=$?
  else
    log=$(mktemp)
    exec 3<&0
    "$@" >"$log" 2>&1 <&3 &
    pid=$!
    exec 3<&-
    if [ "$UI_COLOR" -gt 0 ]; then
      while kill -0 "$pid" 2>/dev/null; do
        printf '\r  %s%s%s  %s' "$C_VIOLET" "${frames[$((i % 10))]}" "$C_RST" "$label"
        i=$((i + 1)); sleep 0.08
      done
      printf '\r\033[K'
    fi
    wait "$pid" && rc=0 || rc=$?
  fi
  if [ "$rc" -eq 0 ]; then
    step_row "✔" "$C_GREEN" "$label" "$((SECONDS - start))s"
  else
    step_row "✖" "$C_RED" "$label" "failed, exit $rc"
    if [ -n "$log" ]; then
      sed "s/^/      $C_DIM/; s/\$/$C_RST/" "$log"
      printf '      %srun again with DEBUG=1 for the full output%s\n' "$C_DIM" "$C_RST"
    fi
  fi
  [ -n "$log" ] && rm -f "$log"
  return "$rc"
}

# make_help MAKEFILE...: each `##@ Group`, then each `target: ## [ARGS] What it does` under it. Q=<word> keeps only the rows
# that hold the word (in the group, the target, its arguments or what it does). Returns 1 when nothing matches.
make_help() {
  local rows group="" section target args desc name gap
  rows=$(awk '
    /^##@ / { section = substr($0, 5); next }
    /^[a-zA-Z0-9_-]+:.*## / {
      target = $0; sub(/:.*/, "", target)
      desc = $0; sub(/^[^#]*## /, "", desc)
      args = ""
      if (desc ~ /^\[[^]]*\] /) { args = desc; sub(/\].*/, "", args); sub(/^\[/, "", args); sub(/^\[[^]]*\] /, "", desc) }
      print section "\037" target "\037" args "\037" desc
    }' "$@")
  if [ -n "${Q:-}" ]; then
    rows=$(grep -i -F -- "$Q" <<<"$rows" || true)
    if [ -z "$rows" ]; then step_error "No target matches '$Q'."; return 1; fi
  fi
  while IFS=$'\037' read -r section target args desc; do
    if [ "$section" != "$group" ]; then group="$section"; step_group "$section"; fi
    name="$target${args:+ $args}"
    gap=$((35 - ${#name})); [ "$gap" -lt 2 ] && gap=2
    printf '    %s%s%s%s%s%s%s%*s%s%s%s\n' "$C_BOLD" "$C_MOON" "$target" "$C_RST" "$C_VIOLET" "${args:+ $args}" "$C_RST" \
      "$gap" '' "$C_DIM" "$desc" "$C_RST"
  done <<<"$rows"
  return 0
}

# What each buddy does when it says hello: the help page's last line, one at random.
LUNA_HELLOS=("Luna rises like a moon." "Chip boots up on its visor." "Wisp says boo." "Miso peeks over the edge." \
  "Hoot flies in." "Ember catches a spark." "Sprout pushes out of the soil." "Pixel types hello." \
  "Sol puts on sunglasses." "Kai loses his wig." "Memo notices you're starting your day." "Bruk stomps in and catches his helmet.")

make_help_footer() {
  printf '\n  %smake help Q=<word> shows only the rows that hold <word> · DEBUG=1 streams the output of a step%s\n' "$C_DIM" "$C_RST"
  printf '  %s%s%s\n\n' "$C_VIOLET" "${LUNA_HELLOS[RANDOM % ${#LUNA_HELLOS[@]}]}" "$C_RST"
}
