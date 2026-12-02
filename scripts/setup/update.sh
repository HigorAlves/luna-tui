#!/usr/bin/env bash
# update.sh - `make update`: the newest commit of this checkout's branch, its packages, then `pnpm start`.
# It asks nothing, so a client may run it from a click. It only fast-forwards: a checkout with changes of
# your own, or a branch that went another way, is left as it is and the reason is said.
set -uo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
cd "$ROOT" || exit 1

branch=$(git symbolic-ref --quiet --short HEAD) || { error "This checkout is on no branch, so there is nothing to update to."; exit 1; }
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  error "This checkout has changes of your own: commit or stash them, then make update."
  exit 1
fi
git rev-parse --quiet --verify '@{upstream}' >/dev/null || { error "The branch $branch follows no remote branch."; exit 1; }

before=$(git rev-parse HEAD)
git pull --ff-only --quiet || { error "The branch $branch cannot be fast-forwarded; nothing was changed."; exit 1; }
if [ "$(git rev-parse HEAD)" = "$before" ]; then
  info "Already on the newest version of $branch."
else
  info "Updated $branch: $(git rev-parse --short "$before") to $(git rev-parse --short HEAD)."
fi
pnpm install --frozen-lockfile || exit $?
exec pnpm start
