# String-path references to contracts and factory sources

Scope: places outside the two `src` trees that name a path, plus in-tree reads that are path-depth-sensitive (they break when a test drops one level into `__tests__/`). RFC 0016 files, `docs/rfcs/*` (historic notes) and `pnpm-lock.yaml` are left out on purpose. Moves are in `contracts-map.json` / `factory-map.json`.

Conventions in the maps: contracts feature folders sit at `packages/contracts/src/<feature>/`; factory features at `apps/factory/src/core/<feature>/`; `runtimes/<sdk>/` keep their paths and only gain `__tests__/`; `main.ts` and `models.ts` and the root `index.ts` stay.

## A. Hard checks that fail if not updated

### packages/contracts/src/engines.test.ts (moves to engines/__tests__/engines.test.ts)
- L11 `const ROOT = join(import.meta.dirname, "..", "..", "..")` (3 up from src/) becomes 5 `".."` once the test sits in `src/engines/__tests__/` (that is: `__tests__`, `engines`, `src`, `contracts`, `packages`).
- L204-L209 `sources()` skips `*.test.ts` and any dir named `node_modules` or `__fixtures__`. A file in `__tests__/` that is not `*.test.ts` would be scanned for model IDs; the only non-test file there is a JSON fixture (`.json` is not matched by `/\.tsx?$/`), so no change needed. `__golden__/*.txt` also not matched.
- L216 `file.endsWith(join("contracts","src","models.ts"))`: models.ts stays, no change.
- L217 scans `packages/contracts/src`, `apps/factory/src`, `apps/machine/src` recursively: new subfolders are covered. `expect(files.length).toBeGreaterThan(20)` still holds.
- L196 comment names `packages/contracts/src/decision-defaults.json` -> `decisions/decision-defaults.json`.

### apps/site/scripts/facts.mjs (regex over source text, by path)
- L15 `packages/contracts/src/index.ts`: stays (holds `TaskState = z.enum([...])`). Keep TaskState in the root index.ts.
- L17 `packages/contracts/src/columns.ts` -> `packages/contracts/src/card/columns.ts`. DANGER: it is guarded by `existsSync` with a fallback to index.ts text, so a stale path silently falls back and then throws "could not parse" (COLUMNS is not in index.ts).
- L20 `packages/contracts/src/packs.ts` -> `packs/packs.ts` (regex `PACKS[^=]*=\s*\{...\n\};` and `^  (\w+): {` per entry; the file's shape must not change).
- L26 `packages/contracts/src/decision-defaults.json` -> `decisions/decision-defaults.json` (guarded by `existsSync`: a stale path silently drops `decisionDefaults` from facts.json, and `facts:check` in CI then reports a diff).
- apps/site/src/lib/facts.test.ts L13, L19, L23, L40 write a fake repo at `packages/contracts/src/{index.ts,packs.ts,decision-defaults.json}` (and need `columns.ts` if it creates one): update to the new paths in step with facts.mjs.

### Path-depth reads inside contracts tests
- `index.test.ts` L46 `new URL("../../../apps/board/src/model.rs", import.meta.url)`: test moves to `src/__tests__/`, needs `../../../../apps/board/src/model.rs`.
- `readme.test.ts` L7 `resolve(dirname(...), "../../..")`: moves to `src/__tests__/`, needs `"../../../.."`.
- `decision-defaults.ts` L35 `new URL("./decision-defaults.json", import.meta.url)`: the JSON moves with the .ts into `decisions/`, so unchanged. `decision-defaults.test.ts` L61/L73 `import("./decision-defaults.ts")` -> `"../decision-defaults.ts"`.
- Every contracts test imports `./x.ts` or `./index.ts`: becomes `../x.ts` (or `../../index.ts` for tests that import the barrel; these are archive-reason, ci-reproduce, factory-contract, network, size-scale, session, decision-defaults).

### Path-depth reads inside factory tests and sources
Files that resolve the factory root or `prompts/`/`roles/` from `import.meta` and need one more `..` after moving into `__tests__/` (or two more for `core/<feature>/__tests__`):
- `core/render.test.ts` (about 45 `new URL("../../prompts/...", import.meta.url)`; now `core/render/__tests__/`, needs `../../../../prompts/`), `core/render.golden.test.ts` L12 (same), L11 `new URL("./__golden__/", ...)` unchanged because `__golden__/` moves into the same `__tests__/`.
- `core/conversation-text.test.ts` L24, L40; `core/data-block.test.ts` L86, L90; `core/verifying-prompt.test.ts` L4: `../../prompts/` -> `../../../../prompts/` (all in core/render/__tests__).
- `core/delegate.test.ts` L14 `resolve(..., "..", "..")`; `core/roles.test.ts` L11 `..,..,"roles"`; `core/fingerprint.test.ts` L60 `new URL("../..", ...)`: each +2 levels (core/run/__tests__ resp. core/run/__tests__).
- `main.test.ts` L13 `join(import.meta.dirname, "main.ts")` and L515 `join(import.meta.dirname, "runtimes", "index.ts")`: moves to `src/__tests__/`, add `".."`.
- `runtimes/claude/agents.test.ts` L10, `claude/mask.test.ts` L12, `eve/build.test.ts` L10, `eve/children.test.ts` L13, `eve/compile.test.ts` L10, `eve/vision.live.test.ts` L16 (and L37 `test-fixtures/vision/*.png`), `conformance/{eve,eve-subagents,instructions}.test.ts` L14/L16: FACTORY_ROOT is `"..","..",".."`; +1 `".."` each.
- `runtimes/claude/access.test.ts` L8 `import fixture from "./__fixtures__/pack-tools.json"` -> `"./__fixtures__/pack-tools.json"` from `__tests__/` (fixture moves to `claude/__tests__/__fixtures__/`, import text unchanged); its header comment L1 names the folder.
- Non-test, NOT moving, no change: `main.ts` L35 `FACTORY_ROOT = dirname(main.ts)/..`; `runtimes/eve/build.ts` L63; `runtimes/conformance/table.ts` L347.
- `runtimes/eve/compile.test.ts` L63, L90-L96, L117, L127, L135, L157-L159 assert generated source containing `src/runtimes/eve/agent/*.ts` and `src/runtimes/eve/fake.ts`: those paths keep, so no change, but this is why `runtimes/` must not move.
- Relative imports (codemod): every `../../core/<x>.ts` in runtimes/** and `./core/<x>.ts` in main.ts becomes `core/<feature>/<x>.ts`. `core/economy/session.ts` imports `../render.ts` -> `../render/render.ts`. `apps/machine/src/application/stages/helper-runs.e2e.test.ts` L13-L14 imports `../../../../factory/src/core/bundles.ts` and `.../luna-tools.ts` -> `core/run/bundles.ts`, `core/tools/luna-tools.ts`.
- `@hardness/contracts` subpath exports go in `packages/contracts/package.json` `exports` (today only `"."`).

### Untracked experiment in the worktree (not mapped)
`apps/factory/src/zz-dist.test.ts` is untracked (another agent's tsdown experiment); both maps cover tracked files only (`git ls-files`).

## B. Build, image and CI

- `apps/machine/runner/build.sh` L2 (comment), L35: hash inputs `apps/factory packages/contracts/src packages/contracts/package.json apps/machine/runner/graph ...` are directories (find -type f): new subfolders are included automatically. No change unless a new file lives outside them. `-not -path '*/.eve-agents*'` L31 unchanged.
- `apps/machine/runner/Dockerfile` L88-L89 (copy package.json files), L102 `COPY packages/contracts/src packages/contracts/src`, L103 `COPY apps/factory apps/factory`, L107 `cd apps/factory && node src/runtimes/eve/build.ts` (runtimes path keeps), L112 `.ref`, L114 `LUNA_FACTORY_ROOT=/opt/luna/factory-src/apps/factory`. All directory-level, no change; a new `tsdown`/dist step (RFC 0016) would touch L102-L107.
- `apps/machine/runner/luna-stage` L5 `LUNA_FACTORY_ROOT=.../apps/factory`, L8 `node /opt/luna/factory-src/apps/factory/src/main.ts`: main.ts keeps; no change.
- `apps/machine/src/adapters/docker/image-build.ts` L26 `LUNA_FACTORY_ROOT=/opt/luna/factory-src/apps/factory`: no change.
- `apps/machine/Dockerfile` L3, L26, L30 `COPY packages/contracts ...`: directory-level, no change.
- `.dockerignore` L2 `apps/factory/.eve-agents*`; `apps/factory/.gitignore` L1: no change (comment names `src/runtimes/eve/build.ts`, which keeps).
- `apps/factory/package.json` script `"stage": "node src/main.ts"`: keeps. `apps/factory/tsconfig.json` and `packages/contracts/tsconfig.json` `"include": ["src"]`: cover subfolders, no change. `vitest.config.ts` (both): `baseConfig` with `test: {}` uses vitest's default include `**/*.test.ts`, which matches `__tests__/`; no change.
- `.github/workflows/validate.yml` L54-L87 run `pnpm --filter @hardness/{contracts,factory} test|typecheck`; no path strings. `golden.yml` has none.
- `luna.yaml` L14, L18, L23, L27, L32, L36, L41, L45, L59: globs `packages/contracts/**`, `apps/factory/**`: no change.
- `docs/configuration.md` L202 (`paths: ["apps/machine/**", "packages/contracts/**"]`): glob, no change.

## C. Prose and comments naming a moved path (docs pass)

Contracts files named, with their new home:
`api.ts` (api/), `jira.ts` (jira/), `models.ts` (stays), `engines.ts` (engines/), `packs.ts`, `access.ts` (packs/), `plan.ts` (plan/), `stage.ts`, `finding.ts`, `reports.ts`, `scoring.ts`, `events.ts` (stage/), `conversation.ts` (slack/), `card.ts`, `card-events.ts` (card/), `config-v22.ts` (config/), `decisions.ts`, `decision-defaults.json`, `decision-defaults.test.ts` (decisions/, test in decisions/__tests__/), `economy.ts` (economy/), `engines.test.ts` (engines/__tests__/).

- CLAUDE.md L7, L8, L9 (runtimes: keep), L10 (`packages/contracts/src/models.ts` keeps; `packages/contracts/src/engines.test.ts` -> `packages/contracts/src/engines/__tests__/engines.test.ts`), L11 (roles, prompts: keep; `packs.ts` -> `packages/contracts/src/packs/packs.ts`, `engines.ts` -> `engines/engines.ts`, `questions.ts` -> `decisions/questions.ts` if named there).
- docs/architecture.md: contracts paths at L63, L65, L159, L406-L412, L416, L428, L462, L488, L501, L569, L743 (`decision-defaults.test.ts`), L826, L832 (models.ts keeps), L838 (`engines.test.ts`), L919; factory paths at L340, L773, L775, L786, L864, L874 (`core/guards.ts`), L884 (`core/roots.ts`), L890 (lists core file names), L902 (`core/runtime.ts`), L830 (`core/luna-tools.ts`), L850 (`core/delegate.ts`), L868 (`core/decide.ts`), L657 (`core/render.ts`), L842 (`runtimes/eve/build.ts`, keeps), L866, L1060 (`core/data-block.ts`). Bare `core/<x>.ts` forms appear without the `apps/factory/src` prefix (L657, L830, L850, L868, L884, L902).
- docs/api.md L15 (`packs.ts`), L16 (`engines.ts`).
- docs/configuration.md L24 (`packages/contracts/src/packs...`), L627, L633.
- docs/contributing.md L19 (`models.ts` keeps), L28, L32 (`packs.ts`).
- docs/agents/project-context.md L8 (`packages/contract...` test path).
- docs/runbooks/upgrade-a-model.md L9 (keeps), L15, L27 (`engines.test.ts`), L32, L52 (`runtimes/conformance/table.ts`, keeps), L85, L96.
- docs/runbooks/admit-an-engine-to-a-vision-pack.md L3, L23 (keeps), L74.
- docs/runbooks/calibrate-decisions.md L28, L39, L42, L50; docs/runbooks/revisit-a-default-engine.md L3, L6, L51, L70, L76 (`decision-defaults.json` and `packs.ts`).
- evals/README.md L93, L130; evals/cli.ts L21, L303, L304 (`decision-defaults.json`: a runtime-written path, must change with the move or `pnpm eval defaults --write` writes to a stale location).
- apps/board/src/model.rs L1, L363, L399, L458 (comments: `api.ts`, `jira.ts`); apps/machine/openapi.json L1150 and apps/machine/src/adapters/http/routes/machine.openapi.ts L106 (`models.ts`, keeps).
- apps/machine/src/application/slack-writes.test.ts L1 (comment: `packages/contracts/src/engines.test.ts`); apps/machine/src/adapters/laminar/index.ts L162 (`apps/factory/src/core/telemetry.ts` -> `core/telemetry/telemetry.ts`); apps/machine/src/domain/test-excerpt.ts L2 (`core/decide.ts`).
- Comments inside source: packages/contracts/src/access.ts L2, events.ts L63, factory-contract.test.ts L56, packs.ts L454, questions.ts L2, stage.ts L1870 (name `apps/factory/src/core/{delegate,output,fingerprint}.ts` and `runtimes/...`).
- Not real references (fake repo fixtures with `contracts/src/readme*.test.ts`): apps/machine tests worktree.test.ts, build-tests.test.ts, build-watch.test.ts, deliver.test.ts, checks.test.ts, docs-only.test.ts, stage-input.test.ts, repo-commands.test.ts; and evals/triage_signals/cases/zod-upgrade-contracts/stage.json. Do NOT rewrite these.

## Count
About 75 reference sites across about 30 files that need an edit or a decision (A: 4 hard checks in 3 files plus about 30 depth-sensitive test lines; B: about 15 sites, nearly all no-change; C: about 55 prose/comment sites in 17 files, excluding the fixture-only hits above).

## Machine runtime paths (added in the Opus review)

- `compose.yaml:177` — `GIT_CONFIG_VALUE_7: "!node /app/apps/machine/src/adapters/git/credential-helper.mjs"`: git's credential helper inside the machine container. After the move the file is `packages/adapters/src/git/credential-helper.mjs`, and once the image runs from `dist` the Dockerfile must copy it to a fixed path (proposal: `/app/bin/credential-helper.mjs`) that compose names. `credential-socket.test.ts:140,155` replace this exact string and must change with it; `bootstrap/build.test.ts:214,423` only look for the file name.
