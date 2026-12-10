#!/usr/bin/env bash
# Builds the stage image from this checkout: the factory runner (apps/factory/) bundled by tsdown with the contracts
# package, plus the npm dependencies it leaves external, installed with the workspace lockfile. Tags the image hardness-runner:dev and
# hardness-runner:<key>. With --qa it then builds hardness-runner-qa:dev on top (Playwright,
# chromium, ffmpeg, agent-browser). With --video it builds hardness-runner-video:dev on top of that
# (kokoro-js, whisper and the video tools; builds the QA image first when it is not current).
# With --guard it builds hardness-runner-guard:dev (the stage guard, SafeAgents: apps/machine/runner/guard). It stands alone and is not built on the runner.
set -euo pipefail

qa=0
video=0
guard=0
for arg in "$@"; do
  case "$arg" in
    --qa) qa=1 ;;
    --video) qa=1; video=1 ;;
    --guard) guard=1 ;;
    *) echo "unknown option: $arg (use --qa, --video and/or --guard)" >&2; exit 2 ;;
  esac
done

# RUNNER_REPO renames the images (default hardness-runner), so a test or a parallel checkout never touches the
# shared hardness-runner:dev: RUNNER_REPO=hardness-runner-test-x gives hardness-runner-test-x:dev and -qa, -video.
runner="${RUNNER_REPO:-hardness-runner}"

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../../.." && pwd)"

# Each image carries a key over everything that goes into it. An image that already has the
# current key is left alone, so `pnpm dev` and `pnpm start` cost ~nothing when nothing
# changed. REBUILD=1 builds anyway (Docker's layer cache still applies).
key_of() { { printf '%s\n' "$@"; cat "$@"; } | shasum | cut -c1-16; }
current_key() { docker image inspect -f '{{index .Config.Labels "dev.hardness.build"}}' "$1" 2>/dev/null || true; }
tree_files() { (cd "$root" && find "$@" -type f -not -path '*/node_modules/*' -not -path '*/.eve-agents*' -not -path '*/dist/*' | LC_ALL=C sort | sed "s#^#$root/#"); }

ref="$(git -C "$root" rev-parse --short=12 HEAD 2>/dev/null || echo unknown)"
inputs=()
while IFS= read -r f; do inputs+=("$f"); done < <(tree_files apps/factory packages/contracts config apps/machine/runner/graph apps/machine/runner/egress; echo "$root/package.json"; echo "$root/pnpm-lock.yaml"; echo "$root/pnpm-workspace.yaml"; echo "$root/.pnpmfile.cjs"; echo "$here/Dockerfile"; echo "$here/luna-stage"; echo "$here/luna-env"; echo "$here/layer-wrapper")
# The host's ids name the stage user inside the image (the Dockerfile's HOST_UID/HOST_GID): another user's build is another image.
host_ids="$(id -u):$(id -g)"
key="$(key_of "${inputs[@]}" <(echo "$host_ids"))"
if [ "${REBUILD:-}" != 1 ] && [ "$(current_key "$runner:dev")" = "$key" ]; then
  echo "$runner:dev is up to date (factory $key)"
else
  docker build --build-arg "FACTORY_REF=$ref" --build-arg "LAYER_REV=$key" --build-arg "HOST_UID=$(id -u)" --build-arg "HOST_GID=$(id -g)" --label "dev.hardness.build=$key" \
    -t "$runner:dev" -t "$runner:$key" -f "$here/Dockerfile" "$root"
  echo "built $runner:dev and $runner:$key (factory $key, commit $ref)"
fi

if [ "$qa" = 1 ]; then
  qa_key="$(key_of <(echo "$key") "$here/../runner-qa/Dockerfile")"
  if [ "${REBUILD:-}" != 1 ] && [ "$(current_key "$runner-qa:dev")" = "$qa_key" ]; then
    echo "$runner-qa:dev is up to date (factory $key)"
  else
    docker build --build-arg "BASE=$runner:$key" --label "dev.hardness.build=$qa_key" \
      -t "$runner-qa:dev" -t "$runner-qa:$key" "$here/../runner-qa"
    echo "built $runner-qa:dev and $runner-qa:$key"
  fi
fi

if [ "$video" = 1 ]; then
  video_inputs=()
  while IFS= read -r f; do video_inputs+=("$f"); done < <(tree_files apps/machine/runner-video)
  video_key="$(key_of <(echo "$qa_key") "${video_inputs[@]}")"
  if [ "${REBUILD:-}" != 1 ] && [ "$(current_key "$runner-video:dev")" = "$video_key" ]; then
    echo "$runner-video:dev is up to date (factory $key)"
  else
    docker build --build-arg "BASE=$runner-qa:$key" --label "dev.hardness.build=$video_key" \
      -t "$runner-video:dev" -t "$runner-video:$key" -f "$here/../runner-video/Dockerfile" "$root"
    echo "built $runner-video:dev and $runner-video:$key"
  fi
fi

if [ "$guard" = 1 ]; then
  guard_inputs=()
  while IFS= read -r f; do guard_inputs+=("$f"); done < <(tree_files apps/machine/runner/guard; echo "$here/luna-env")
  guard_key="$(key_of "${guard_inputs[@]}")"
  if [ "${REBUILD:-}" != 1 ] && [ "$(current_key "$runner-guard:dev")" = "$guard_key" ]; then
    echo "$runner-guard:dev is up to date ($guard_key)"
  else
    docker build --label "dev.hardness.build=$guard_key" \
      -t "$runner-guard:dev" -t "$runner-guard:$guard_key" -f "$here/guard/Dockerfile" "$here"
    echo "built $runner-guard:dev and $runner-guard:$guard_key"
  fi
fi
