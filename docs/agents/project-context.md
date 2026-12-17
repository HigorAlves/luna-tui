# Project context

<!-- Agent directives. Cap: 150 lines / 6 KB. Critical rules are binding: a slice that needs to break one escalates. -->

## Critical rules

- A change to `apple/` (the macOS app): `make app-test-ci` (every untagged suite) must pass before every commit (Xcode 27, xcodegen). A suite with no tag runs in CI.
- A change that only touches documentation (`*.md`, `docs/`) gets no new test and no app check: it is checked by reading it, plus the repo's existing tests (`packages/contracts/src/__tests__/readme.test.ts` pins strings in `.github/README.md`).
- Slice LOC estimates include the slice's tests. When the plan's total is over the ~300-line PR budget in docs/contributing.md,
- Slice LOC estimates include the slice's tests. When the plan's total is over the ~300-line PR budget in docs/contributing.md, <!-- FIX: sentence truncated; restore its ending. -->
- Moving, renaming or deleting a file: grep the repo for the old path and its basename (links, backticked paths, prose), make every hit a touchpoint, and count deleted lines and those edits in the slice estimate.
- Markdown references to repo files are relative links resolved from the referencing file's own directory (e.g. `../../docs/architecture.md` from `apps/site/`), never repo-root paths in backticks. The markdown link test under `pnpm test` enforces resolution.
