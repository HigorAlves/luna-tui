#!/usr/bin/env bash
# banner.sh - Luna's mark in the terminal: the eclipse (a cream moon, the dark island sliding over
# it) with the prompt eyes, beside LUNA in block letters. Drawn from the same geometry as
# scripts/mark.mjs (its 1024 grid, cropped to the glyph's 232..778), two pixels per character cell
# with half blocks. Pure bash 3.2 arithmetic: it runs before Node is installed.
#
# In colour each pixel is shaded: the moon from a highlight at its upper left to a warm edge, with
# three faint craters; the mark's glow around it (its radial gradient, cream at 0.38); the island
# dark over the glow; a few stars that twinkle. The animation: the moon rises, the island slides
# over it while the glow grows, a flash when the eclipse locks in, the prompt opens its eyes, LUNA
# sweeps in with the subtitle typed under it, then a moonlight shimmer runs over the letters.
#
#   banner_show [subtitle]   animated on a terminal; one still frame otherwise
#   LUNA_NO_ANIMATION=1      always the still frame; NO_COLOR drops the colours (and the shading)
source "$(dirname "${BASH_SOURCE[0]}")/colors-style.sh"

BANNER_PX=28  # pixels a side: 28 columns by 14 rows of half blocks, the glyph cropped to 232..778
# In colour the canvas is wider, 150..852 at the same scale, so the glow fades out before its edge.
BANNER_CPX=36
BANNER_LUNA=(
  "██╗     ██╗   ██╗███╗   ██╗ █████╗ "
  "██║     ██║   ██║████╗  ██║██╔══██╗"
  "██║     ██║   ██║██╔██╗ ██║███████║"
  "██║     ██║   ██║██║╚██╗██║██╔══██║"
  "███████╗╚██████╔╝██║ ╚████║██║  ██║"
  "╚══════╝ ╚═════╝ ╚═╝  ╚═══╝╚═╝  ╚═╝"
)
# The stars: pixel column, pixel row (of the colour canvas) and a phase, where the glow leaves the sky dark.
BANNER_STARS=(1 2 0  33 1 3  35 10 6  2 30 2  31 34 5  34 26 1  17 35 4)
BANNER_TWINKLE=(25 45 75 100 75 45 25 10)
# The craters: centre and radius squared, on the lit crescent (units of the 1024 grid).
BANNER_CRATERS=(340 400 400  420 300 324  300 520 256)

# banner_init: the colour depth (BANNER_COLOR 0 plain, 1 256 colours, 2 true colour), the canvas
# (BANNER_SIDE pixels from BANNER_FROM over BANNER_SPAN units, BANNER_LINES rows) and the frame's defaults.
banner_init() {
  if [ -n "${NO_COLOR:-}" ]; then BANNER_COLOR=0
  else case "${COLORTERM:-}" in truecolor|24bit) BANNER_COLOR=2 ;; *) BANNER_COLOR=1 ;; esac; fi
  if [ "$BANNER_COLOR" -eq 0 ]; then BANNER_SIDE=$BANNER_PX; BANNER_FROM=232; BANNER_SPAN=546
  else BANNER_SIDE=$BANNER_CPX; BANNER_FROM=150; BANNER_SPAN=702; fi
  BANNER_LINES=$((BANNER_SIDE / 2))
  BANNER_RST='\033[0m'; [ "$BANNER_COLOR" -eq 0 ] && BANNER_RST=''
  F_SHIFT=0; F_EYES=1; F_REVEAL=${#BANNER_LUNA[0]}; F_TYPE=999; F_MOON=100; F_GLOW=100; F_SHIM=-100; F_TICK=0; F_CURSOR=0
  [ "$BANNER_COLOR" -eq 0 ] || banner_prepare
}

# banner_param MODE R G B: sets P, the SGR parameters of a colour (MODE 38 foreground, 48 background).
banner_param() {
  if [ "$BANNER_COLOR" -eq 2 ]; then P="$1;2;$2;$3;$4"
  else P="$1;5;$((16 + 36 * (($2 * 5 + 127) / 255) + 6 * (($3 * 5 + 127) / 255) + ($4 * 5 + 127) / 255))"; fi
}
banner_reset() { [ "${BANNER_COLOR:-0}" -eq 0 ] || printf '\033[0m'; }

# banner_eye X Y EYES: 0 when the prompt covers the point (units of the 1024 grid). EYES 1 draws the
# chevron and the cursor, 2 the chevron only.
banner_eye() {
  local x=$1 y=$2 eyes=$3
  [ "$eyes" -ge 1 ] || return 1
  # The chevron, M470 522 l54 43 -54 43, stroked 44 wide: within 22 of either segment.
  banner_near "$x" "$y" 470 522 524 565 && return 0
  banner_near "$x" "$y" 524 565 470 608 && return 0
  # The cursor, 570..646 by 582..626, when it is on.
  [ "$eyes" -eq 1 ] && [ "$x" -ge 570 ] && [ "$x" -le 646 ] && [ "$y" -ge 582 ] && [ "$y" -le 626 ]
}

# banner_lit X Y SHIFT EYES: 0 when the mark covers the point. SHIFT is how far the island still is
# from its place.
banner_lit() {
  local x=$1 y=$2 shift=$3 eyes=$4 dx dy
  banner_eye "$x" "$y" "$eyes" && return 0
  dx=$((x - 482)); dy=$((y - 482))
  [ $((dx * dx + dy * dy)) -le 62500 ] || return 1          # the moon, r 250
  dx=$((x - 550 - shift)); dy=$((y - 550 - shift))
  [ $((dx * dx + dy * dy)) -gt 51984 ]                       # not under the island, r 228
}

# banner_near X Y AX AY BX BY: the point is within 22 of the segment A-B.
banner_near() {
  local px=$(($1 - $3)) py=$(($2 - $4)) vx=$(($5 - $3)) vy=$(($6 - $4)) dot len cross
  dot=$((px * vx + py * vy)); len=$((vx * vx + vy * vy))
  if [ "$dot" -le 0 ]; then [ $((px * px + py * py)) -le 484 ]; return; fi
  if [ "$dot" -ge "$len" ]; then px=$(($1 - $5)); py=$(($2 - $6)); [ $((px * px + py * py)) -le 484 ]; return; fi
  cross=$((px * vy - py * vx))
  [ $((cross * cross)) -le $((484 * len)) ]
}

# banner_prepare: what never changes from frame to frame, once for each pixel of the colour canvas, so a
# frame only moves the island and scales the light. BX BY: the pixel against the island's place. BE: 2 the
# chevron, 1 the cursor. BM: 1 on the moon, with its shade (crater included) in BR BG BB. BA: the glow's
# strength at full (hundredths of a percent). BS: a star's phase plus one.
banner_prepare() {
  local side=$BANNER_SIDE from=$BANNER_FROM span=$BANNER_SPAN i=0 col prow x y dx dy t k
  BX=(); BY=(); BE=(); BM=(); BR=(); BG=(); BB=(); BA=(); BS=()
  for ((prow = 0; prow < side; prow++)); do
    y=$((from + (2 * prow + 1) * span / (2 * side)))
    for ((col = 0; col < side; col++)); do
      x=$((from + (2 * col + 1) * span / (2 * side)))
      BX[i]=$((x - 550)); BY[i]=$((y - 550)); BS[i]=0; BA[i]=0; BM[i]=0
      BE[i]=0
      if [ "$x" -ge 440 ] && [ "$x" -le 660 ] && [ "$y" -ge 495 ] && [ "$y" -le 635 ]; then
        if banner_eye "$x" "$y" 2; then BE[i]=2; elif banner_eye "$x" "$y" 1; then BE[i]=1; fi
      fi
      dx=$((x - 482)); dy=$((y - 482))
      if [ $((dx * dx + dy * dy)) -le 62500 ]; then
        # The crescent: lit from the upper left, warmer and dimmer toward its far edge.
        dx=$((x - 400)); dy=$((y - 380)); t=$(((dx * dx + dy * dy) / 1125)); [ "$t" -gt 100 ] && t=100
        BM[i]=1; BR[i]=$((252 - t * 40 / 100)); BG[i]=$((243 - t * 52 / 100)); BB[i]=$((220 - t * 62 / 100))
        for ((k = 0; k < ${#BANNER_CRATERS[@]}; k += 3)); do
          dx=$((x - BANNER_CRATERS[k])); dy=$((y - BANNER_CRATERS[k + 1]))
          if [ $((dx * dx + dy * dy)) -le "${BANNER_CRATERS[k + 2]}" ]; then
            BR[i]=$((BR[i] * 93 / 100)); BG[i]=$((BG[i] * 92 / 100)); BB[i]=$((BB[i] * 90 / 100))
          fi
        done
      else
        # The glow, cream at 0.38 as the mark's, fading out to r 330.
        dx=$((x - 476)); dy=$((y - 476)); t=$((dx * dx + dy * dy))
        [ "$t" -lt 108900 ] && BA[i]=$(((108900 - t) * 38 / 1089))
      fi
      i=$((i + 1))
    done
  done
  for ((k = 0; k < ${#BANNER_STARS[@]}; k += 3)); do
    i=$((BANNER_STARS[k + 1] * side + BANNER_STARS[k])); BS[i]=$((BANNER_STARS[k + 2] + 1))
  done
}

# banner_pixels: every pixel's colour in this frame, in one pass (no call a pixel: bash 3.2 is slow at
# those). Sets CV (0 empty, 1 colour) and CR CG CB for each.
banner_pixels() {
  local i n=$((BANNER_SIDE * BANNER_SIDE)) dx dy a b island
  CV=(); CR=(); CG=(); CB=(); CF=()
  for ((i = 0; i < n; i++)); do
    CV[i]=0
    while :; do  # once: a block to break out of when the pixel's colour is known
      # The eyes: the moon's cream, a touch brighter than the crescent's edge.
      if [ "$F_EYES" -ge 1 ] && { [ "${BE[i]}" -eq 2 ] || { [ "${BE[i]}" -eq 1 ] && [ "$F_EYES" -eq 1 ]; }; }; then
        CV[i]=1; CR[i]=$((252 * F_MOON / 100)); CG[i]=$((246 * F_MOON / 100)); CB[i]=$((232 * F_MOON / 100)); break
      fi
      dx=$((BX[i] - F_SHIFT)); dy=$((BY[i] - F_SHIFT)); island=$((dx * dx + dy * dy <= 51984))
      if [ "${BM[i]}" -eq 1 ]; then
        if [ "$island" -eq 0 ]; then
          CV[i]=1; CR[i]=$((BR[i] * F_MOON / 100)); CG[i]=$((BG[i] * F_MOON / 100)); CB[i]=$((BB[i] * F_MOON / 100))
        elif [ "$F_GLOW" -gt 0 ]; then CV[i]=1; CR[i]=6; CG[i]=7; CB[i]=11   # the island, dark over the moon
        fi
        break
      fi
      if [ "$F_GLOW" -gt 0 ] && [ "${BA[i]}" -gt 0 ]; then
        if [ "$island" -eq 1 ]; then CV[i]=1; CR[i]=6; CG[i]=7; CB[i]=11; break; fi
        a=$((BA[i] * F_GLOW / 10000))
        # Over a dark terminal's own background, so the faint edge never reads darker than the sky around it.
        if [ "$a" -ge 4 ]; then CV[i]=1; CR[i]=$((16 + 236 * a / 100)); CG[i]=$((17 + 226 * a / 100)); CB[i]=$((24 + 196 * a / 100)); break; fi
      fi
      if [ "${BS[i]}" -gt 0 ]; then
        b=${BANNER_TWINKLE[$(((F_TICK + BS[i] - 1) % 8))]}
        CV[i]=1; CR[i]=$((200 * b / 100)); CG[i]=$((196 * b / 100)); CB[i]=$((240 * b / 100))
      fi
      break
    done
    # Its colour as an SGR fragment, made once here so drawing a cell needs no call.
    if [ "${CV[i]}" -eq 1 ]; then
      if [ "$BANNER_COLOR" -eq 2 ]; then CF[i]="2;${CR[i]};${CG[i]};${CB[i]}"
      else CF[i]="5;$((16 + 36 * ((CR[i] * 5 + 127) / 255) + 6 * ((CG[i] * 5 + 127) / 255) + (CB[i] * 5 + 127) / 255))"; fi
    fi
  done
}

# banner_text ROW: sets TEXT, LUNA's line ROW (0..5) up to F_REVEAL columns: violet to cream across, lighter at
# the top, the shadow strokes darker, and a moonlight shimmer around column F_SHIM.
banner_text() {
  local row=$1 text=${BANNER_LUNA[$1]} width=${#BANNER_LUNA[0]} col ch r g b w dist out=""
  for ((col = 0; col < F_REVEAL && col < ${#text}; col++)); do
    ch=${text:col:1}
    if [ "$BANNER_COLOR" -eq 0 ] || [ "$ch" = " " ]; then out="$out$ch"; continue; fi
    r=$((167 + 85 * col / (width - 1))); g=$((139 + 104 * col / (width - 1))); b=$((250 - 30 * col / (width - 1)))
    w=$((20 - 5 * row)); [ "$w" -lt 0 ] && w=0
    dist=$((col - F_SHIM)); [ "$dist" -lt 0 ] && dist=$((-dist))
    [ "$dist" -lt 5 ] && w=$((w + (5 - dist) * 17))
    [ "$w" -gt 100 ] && w=100
    r=$((r + (255 - r) * w / 100)); g=$((g + (255 - g) * w / 100)); b=$((b + (255 - b) * w / 100))
    if [ "$ch" != "█" ]; then r=$((r * 55 / 100)); g=$((g * 55 / 100)); b=$((b * 60 / 100)); fi
    banner_param 38 "$r" "$g" "$b"; out="$out\033[${P}m$ch"
  done
  TEXT=$out
}

# banner_frame SUBTITLE [ERASE]: one frame, BANNER_LINES lines, from F_SHIFT (the island's way still to
# go), F_EYES, F_REVEAL (columns of LUNA shown), F_TYPE (letters of the subtitle typed), F_MOON and
# F_GLOW (percent), F_SHIM (the shimmer's column), F_TICK (the stars' clock) and F_CURSOR (a typing
# cursor after the subtitle). ERASE clears each line's tail, for an animation drawing over its last frame.
banner_frame() {
  local subtitle=$1 erase=${2:-} row col x y top bottom line cell t b typed
  local side=$BANNER_SIDE from=$BANNER_FROM span=$BANNER_SPAN first=$(((BANNER_LINES - 6) / 2))
  [ "$BANNER_COLOR" -eq 0 ] || banner_pixels
  for ((row = 0; row < BANNER_LINES; row++)); do
    line="  "
    for ((col = 0; col < side; col++)); do
      x=$((from + (2 * col + 1) * span / (2 * side)))
      if [ "$BANNER_COLOR" -eq 0 ]; then
        y=$((from + (4 * row + 1) * span / (2 * side)))
        banner_lit "$x" "$y" "$F_SHIFT" "$F_EYES" && top=1 || top=0
        y=$((from + (4 * row + 3) * span / (2 * side)))
        banner_lit "$x" "$y" "$F_SHIFT" "$F_EYES" && bottom=1 || bottom=0
        case "$top$bottom" in 11) cell="█" ;; 10) cell="▀" ;; 01) cell="▄" ;; *) cell=" " ;; esac
      else
        t=$((2 * row * side + col)); b=$((t + side))
        if [ "${CV[t]}" -eq 0 ] && [ "${CV[b]}" -eq 0 ]; then cell="\033[0m "
        elif [ "${CV[b]}" -eq 0 ]; then cell="\033[49;38;${CF[t]}m▀"
        elif [ "${CV[t]}" -eq 0 ]; then cell="\033[49;38;${CF[b]}m▄"
        else cell="\033[38;${CF[t]};48;${CF[b]}m▀"; fi
      fi
      line="$line$cell"
    done
    line="$line$BANNER_RST   "
    if [ "$row" -ge "$first" ] && [ "$row" -le $((first + 5)) ]; then
      banner_text $((row - first)); line="$line$TEXT$BANNER_RST"
    elif [ "$row" -eq $((first + 7)) ] && [ "$F_REVEAL" -gt 0 ]; then
      if [ "$BANNER_COLOR" -eq 0 ]; then line="$line${subtitle:0:$F_REVEAL}"
      else
        typed=${subtitle:0:$F_TYPE}
        banner_param 38 140 140 170; line="$line\033[${P}m$typed"
        if [ "$F_CURSOR" -eq 1 ]; then banner_param 38 167 139 250; line="$line\033[${P}m▍"; fi
        line="$line$BANNER_RST"
      fi
    fi
    if [ -n "$erase" ]; then printf '%b\033[K\n' "$line"; else printf '%b\n' "${line%"${line##*[! ]}"}"; fi
  done
}

# banner_step SHIFT EYES REVEAL TYPE MOON GLOW SHIM CURSOR SUBTITLE: draw one frame over the last one.
banner_step() {
  F_SHIFT=$1; F_EYES=$2; F_REVEAL=$3; F_TYPE=$4; F_MOON=$5; F_GLOW=$6; F_SHIM=$7; F_CURSOR=$8
  F_TICK=$((F_TICK + 1))
  banner_frame "$9" erase; printf '\033[%sA' "$BANNER_LINES"
}

# banner_show [subtitle]: the animation on a terminal, the last frame anywhere else.
banner_show() {
  local subtitle="${1:-}" width=${#BANNER_LUNA[0]} n=${#1} f shift glow type
  # Not a terminal: no colours either, so a log or a pipe gets plain text.
  [ -t 1 ] || local NO_COLOR=1
  banner_init
  if [ ! -t 1 ] || [ -n "${LUNA_NO_ANIMATION:-}${NO_COLOR:-}${CI:-}" ]; then
    echo; banner_frame "$subtitle"
    return
  fi
  # The cursor is hidden while frames are drawn: give it back on Ctrl-C too.
  trap 'printf "\033[?25h\033[0m\n"; exit 130' INT
  printf '\033[?25l'; echo
  # 1. The moon rises out of the dark; the stars are already there.
  for f in 20 50 80 100; do banner_step 360 0 0 0 "$f" 0 -100 0 "$subtitle"; done
  # 2. The island slides over it, and the eclipse's glow grows as it closes in.
  for shift in 280 200 130 75 35 10 0; do
    glow=$(((360 - shift) * 100 / 360))
    banner_step "$shift" 0 0 0 100 "$glow" -100 0 "$subtitle"
  done
  # 3. The eclipse locks in: a flash of the glow, settling.
  for glow in 190 150 115 100; do banner_step 0 0 0 0 100 "$glow" -100 0 "$subtitle"; done
  # 4. The prompt opens its eyes: the chevron, then the cursor blinks.
  for f in 2 1 2; do banner_step 0 "$f" 0 0 100 100 -100 0 "$subtitle"; done
  # 5. LUNA sweeps in; the subtitle types itself under it.
  for ((f = 5; f < width + 5; f += 5)); do
    type=$(((f - 10) * n / width)); [ "$type" -lt 0 ] && type=0
    banner_step 0 1 "$f" "$type" 100 100 -100 1 "$subtitle"
  done
  for ((type = n * (width - 5) / width; type <= n; type += 3)); do banner_step 0 1 "$width" "$type" 100 100 -100 1 "$subtitle"; done
  # 6. Moonlight runs over the letters, while the cursor blinks once more.
  for ((f = -5; f < width + 8; f += 5)); do
    banner_step 0 $(((f / 15) % 2 + 1)) "$width" "$n" 100 100 "$f" 0 "$subtitle"
  done
  banner_step 0 1 "$width" "$n" 100 100 -100 0 "$subtitle"
  printf '\033[%sB\033[?25h' "$BANNER_LINES"
  trap - INT
}
