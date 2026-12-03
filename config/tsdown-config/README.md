# @hardness/tsdown-config

Two tsdown presets. Both write ESM for node 24, source maps and `dts: false` (declarations wait for `isolatedDeclarations`, one package per PR).

- `library(overrides)`: a workspace package. Entries are `src/*/index.ts` (one per feature barrel) plus `src/index.ts` when present. `exports.devExports: "development"` writes an exports map whose `development` condition points at `src` and whose `default` points at `dist`, so vitest, tsc (`customConditions`) and dev read source with no build.
- `app({ entry })`: an app bundle (default entry `src/main.ts`). `@hardness/*` is bundled in; npm dependencies stay external, so an image keeps a production `node_modules`.

Typecheck stays per package through turbo. There is no root `tsc -b`: project references need `composite`, which needs declaration emit, which conflicts with `dts: false` and `noEmit`.

Until phase 3 of RFC 0016 removes the application and adapters cycle, turbo refuses the workspace graph (a package cycle), so `turbo run` fails on the post-move tree; run the per-package scripts directly until then.
