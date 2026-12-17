#!/usr/bin/env bash
# The release, on the Mac, without publishing anything: cut.mjs says which beta
# this checkout would cut (luna-next-version=…), then release.sh builds and
# packages that version with no notarizing, stapling or Sparkle signature.
#
#   pnpm release:dry-run [-- --build-only <version>] [--plan]
#
#   --build-only V   skip cut.mjs and build V (0.2.0-beta.1)
#   --plan           print release.sh's steps and build nothing; alone, it asks
#                    nothing of cut.mjs either and plans a stand-in version,
#                    0.0.0-beta.1 (with --build-only V, it plans V)
#
# cut.mjs reads the local tags and commits only (fetch first for origin's):
# it asks GitHub nothing and pushes nothing. CUT and RELEASE_SH replace the
# two commands (the tests' stand-ins).
set -euo pipefail
cd "$(dirname "$0")/../.."

usage='usage: scripts/release/dry-run.sh [--build-only <version>] [--plan]'
bad_usage() { [[ -n ${1:-} ]] && echo "dry-run: $1" >&2; echo "$usage" >&2; exit 2; }

build_only='' plan=false extra=()
while (($#)); do
  case $1 in
    --) shift ;;
    --build-only) [[ $# -ge 2 && -n $2 && $2 != -* ]] || bad_usage "--build-only needs a version"; build_only=$2; shift 2 ;;
    --plan) plan=true; extra+=(--plan); shift ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) bad_usage "unknown argument: $1" ;;
  esac
done

# shellcheck disable=SC2086 # RELEASE_SH may be a command with its arguments
build() { exec ${RELEASE_SH:-bash scripts/notch/release.sh} "$1" --dry-run ${extra[@]+"${extra[@]}"}; }

[[ -z $build_only ]] || build "$build_only"
if $plan; then
  echo "dry-run: --plan: cut.mjs not asked; release.sh's steps for the stand-in version 0.0.0-beta.1 (--build-only V plans V)" >&2
  build 0.0.0-beta.1
fi

branch=$(git rev-parse --abbrev-ref HEAD)
log=$(mktemp)
trap 'rm -f "$log"' EXIT
# shellcheck disable=SC2086 # CUT may be a command with its arguments
${CUT:-node scripts/release/cut.mjs} beta --dry-run 2>&1 | tee "$log"
next=$(sed -n 's/^luna-next-version=\([0-9A-Za-z.-]*\)$/\1/p' "$log" | tail -n 1)

if [[ -z $next ]]; then
  echo "No release due on $branch"
  exit 0
fi
echo "cut.mjs would cut $next on $branch: building it, unpublished."
build "$next"
