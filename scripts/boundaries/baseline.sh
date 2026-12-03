#!/usr/bin/env bash
# Rewrites the known-violations baseline from the current tree. It may only shrink: review the diff.
set -euo pipefail
cd "$(dirname "$0")/../.."
npx depcruise packages apps/machine apps/factory evals --config .dependency-cruiser.cjs \
  --output-type baseline > .dependency-cruiser-known-violations.json
echo "wrote .dependency-cruiser-known-violations.json ($(grep -c '"rule"' .dependency-cruiser-known-violations.json) violations)"
