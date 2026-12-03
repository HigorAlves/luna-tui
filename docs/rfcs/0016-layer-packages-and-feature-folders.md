# RFC 0016 — layer packages, feature folders and a built toolchain

- **Author:** Higor Alves
- **Status:** Proposed (2026-12-03); set to Accepted when this PR is merged
- **Created:** 2026-12-03
- **Discussion:** the PR that adds this file, and the PR that carries the change
- **Related:** [RFC 0015](./0015-headless-backend-for-luna-notch.md) (the board stays frozen), [docs/architecture.md](../architecture.md) (the hexagonal layout this RFC turns into packages)

## Summary

The machine's code moves out of `apps/machine/src` into three workspace packages, one per hexagonal layer: `@hardness/domain`, `@hardness/application` and `@hardness/adapters`. Inside each layer the files are grouped into 21 feature folders plus `shared/`. Every test moves into a `__tests__/` folder beside the code it tests. Dependencies are inverted the way workbench does it: ports live in the inner layers, adapters implement them, and a typedi container in each composition root wires them with explicit tokens. tsdown builds every TypeScript package and app, turbo orders the tasks, and dependency-cruiser keeps the boundaries. `isolatedDeclarations` is deferred to later PRs.

The change ships as one pull request. `apps/board` (Rust) and `apps/site` (Next.js) keep their layout.

## Context

- **Two folders hold most of the code.** `apps/machine/src/domain` has 345 entries and `apps/machine/src/application` has 353, each a flat list of `x.ts` and `x.test.ts`. The machine has 693 source files and 620 tests.
- **The layers leak.**
  - 9 domain files import types from application ports (`GhIssue`, `JiraIssue`, Slack and Datadog DTOs). `domain/slack-runs.ts` imports an adapter. 3 domain files do I/O (`detect.ts`, `evidence-pack.ts`, `e2e-manifest.ts`).
  - 53 application files import adapter values (`exec`, `HOST_GIT`, `removeWorktree`, docker volume helpers, `readRegularFile`), and 83 adapter files import application ports. The two layers are one cycle today.
  - 4 domain and 4 application files import `apps/machine/runner-video/tools/lib/{findings,timeline}.ts`, code that lives with an image.
- **Features import each other both ways.** pipeline↔ship, pipeline↔tasks, review↔ship, build↔e2e, jira↔tickets and others (the list is in [the file maps](#appendix-the-file-maps)).
- **Little is duplicated across packages.**
  - Factory's economy and the machine's economy are two halves of one feature (RFC 0007), not copies.
  - `secretNameProblem` exists three times with different rules: `apps/machine/src/adapters/docker/docker.ts`, `packages/contracts/src/egress.ts` and `apps/machine/runner/luna-env`.
  - `sumTokens` exists in `apps/factory/src/core/usage.ts` and `packages/contracts/src/economy.ts`.
  - The economy mailbox file names are spelled in `apps/factory/src/core/economy/{judge,slot}-mailbox.ts` and parsed by regex in `apps/machine/src/application/stages/build-watch.ts`.
- **Nothing is built.** The machine runs on `tsx`. The factory runs in the stage image as `node main.ts` (type stripping). Packages export `.ts` source. `evals/` imports 13 machine subpaths at every layer.
- **There is no linter.** Turbo is already in the repo for `test` and `typecheck`.

## Goals

- A folder never again holds hundreds of files: a feature folder holds its code, and its tests sit one level down.
- The hexagonal layers are package boundaries the compiler and a lint rule hold, not a convention.
- Inner layers depend on interfaces, never on adapters; wiring lives in one place per app.
- One build tool for every TS package and app, for dev, test and images.
- Today's duplicates have one home.

## Non-goals

- No behaviour change. Routes, events, database schema, stage protocol and image contents keep their meaning.
- No change to `apps/board`; it is frozen and goes in RFC 0015's B8.
- Untangling the cross-feature cycles. They are recorded as a baseline and untangled later, one per PR.
- Biome or another formatter.
- How agent packs are written. `apps/factory/roles/`, `prompts/` and the `packs.ts` entries stay as they are. Authoring each pack as one eve-shaped folder is a follow-up ([#270](https://github.com/HigorAlves/luna-tui/issues/270), a future RFC 0017).

## Decisions

### Packages and their direction

```
contracts ← domain ← application ← adapters ← apps/machine (container wires all)
    ↑                                              ↑
    └──────────── apps/factory                     evals
testing → only from __tests__/ in any package
```

| Package | Holds | May import |
|---|---|---|
| `@hardness/contracts` | wire types, schemas, the pack registry, `models.ts`; takes in `secretNameProblem`, `sumTokens`, the mailbox names | zod |
| `@hardness/domain` | pure logic and store interfaces (`<feature>.repository.ts`), the DTOs domain borrows today | contracts |
| `@hardness/application` | use cases, ports for services and machinery, typedi tokens | domain, contracts |
| `@hardness/adapters` | HTTP, persistence, GitHub, Slack, Jira, docker, git, process, fs, credentials… implementing the ports | application, domain, contracts |
| `@hardness/testing` | the helpers in `apps/machine/src/test/` | any; imported only by tests |
| `apps/machine` | `main.ts`, `config.ts`, `container.ts`, `bootstrap/` | all of the above |
| `apps/factory` | the stage-container entry, `core/` features, `runtimes/<sdk>/` unchanged | contracts |

`apps/factory/src/runtimes/<sdk>/` and `packages/contracts/src/models.ts` keep their paths: CLAUDE.md and `packages/contracts/src/engines.test.ts` name them.

### Feature folders

Domain and application each hold the same 21 folders: `tasks`, `pipeline`, `planning`, `build`, `verify`, `review`, `ship`, `evidence`, `e2e`, `sandbox`, `agents`, `economy`, `graph`, `projects`, `github`, `jira`, `tickets`, `slack`, `inbox`, `compliance`, `ops`, plus `shared/`. A feature present in only one layer has a folder only there. `application/stages/` is split: each stage goes to `application/<feature>/stages/`.

Adapters keep one folder per service. Two are split by feature: `http/routes/<feature>/` and `persistence/<feature>/`; their shared kit (`app.ts`, `area.ts`, `openapi/`, `data-source`, `migrations`…) stays at the adapter root.

contracts and factory get feature folders too:

- **contracts** — 18 folders: `packs`, `stage`, `plan`, `card`, `design`, `decisions`, `ticket`, `compliance`, `slack`, `api`, `planner`, `economy`, `egress`, `config`, `jira`, `engines`, `github`, `settings`. `models.ts` and `index.ts` stay at the root. The root `index.ts` keeps re-exporting everything, so the ~700 files importing `@hardness/contracts` keep working; feature subpaths are added beside it. `decision-defaults.json` moves with `decision-defaults.ts`, which reads it by `new URL("./…")`.
- **factory** — `core/` splits into `run`, `guards`, `events`, `telemetry`, `tools`, `render` and `economy` (whose sources keep their paths). `main.ts` and every `runtimes/<sdk>/` source keep their paths; only tests move. `__golden__/` goes under `core/render/__tests__/`, beside the one test that reads it by `import.meta.url`. `apps/factory/test-fixtures/` stays at the app root.

Path-sensitive places the move must update are listed in `scripts/restructure/path-references.md`. The hard ones: `engines.test.ts` (its `ROOT` gains a level), `apps/site/scripts/facts.mjs` and `apps/site/src/lib/facts.test.ts` (three contracts paths, read behind `existsSync`, so a stale path fails silently), `contracts/src/index.test.ts` (reads `apps/board/src/model.rs`), `evals/cli.ts` (writes `decision-defaults.json` by path), and the machine's `helper-runs.e2e.test.ts` (imports factory source by relative path).

`domain/evidence-markdown.ts` is split: `safe`, `redact`, `SECRET_SHAPES` and `breakLinks` go to `domain/shared/sanitize/`, the renderers to `domain/evidence/markdown.ts`. Every importer outside evidence needs only the sanitizers.

The runner-video `findings` and `timeline` library stays in `apps/machine/runner-video/tools/lib/`: the video image installs runner-video with npm (it is not a workspace package) and copies only `tools/`, so the tools cannot import a workspace package. Domain reaches it through one file, `domain/shared/findings/index.ts`, which re-exports it; that file is the only one dependency-cruiser lets import outside the packages, and tsdown bundles it.

Files with no obvious feature are placed by rule: the feature that imports them most, or `shared/` when four or more features import them, they do no I/O, and everything they import is already shared. Stage files are never shared. Every such call is listed in `scripts/restructure/leftovers.md` (181 rows, 143 of them tests with no same-name source). The rule promotes these to `domain/shared/`: `card-fields`, `locked-files`, `docs-only`, `self`, `sandbox-bounds`, `trust`, `env-hash`, `jira-site`, `postable` and, because `postable` imports them, `address-rule`, `review-rule` and `codeowners`. It promotes only the GitHub port and `ports.ts` to `application/shared/`.

Non-TypeScript files move with their neighbours: `adapters/git/credential-helper.mjs` and the datadog and sentry `fixtures/*.json`. About 17 tests read files relative to their own location; the codemod gives each one more `..`.

### Tests

`x.test.ts` beside `x.ts` in folder `D` moves to `D/__tests__/x.test.ts`. Integration tests and tests that cover several files go to the `__tests__/` of the feature they exercise. `adapters/http/*.test.ts` scenario tests go to `http/routes/<feature>/__tests__/`. Vitest stays; one Postgres database is still shared, so files still run one at a time in the packages that use it.

### Dependency inversion

The shape is workbench's (`/Users/higoralves/Developer/projects/workbench`, `packages/domain/src/*/*.repository.ts`, `apps/lambdas/board/src/di/container.ts`):

- Store and repository interfaces live in `domain/<feature>/<feature>.repository.ts`.
- Ports for external services and machinery (GitHub, Slack, Jira, docker, git, process, fs, credentials, clock) live in `application/<feature>/ports.ts`, or `application/shared/ports/` when several features use them.
- Use cases take their ports through the constructor (classes) or a `deps` parameter (functions). They never import an adapter.
- Each composition root (`apps/machine/src/container.ts`, evals, factory where it needs one) registers every service with typedi: `Container.set(TOKEN, new X(Container.get(A), Container.get(B)))`. Tokens live next to the ports (`application/<feature>/tokens.ts`). No `@Service`/`@Inject`, no `emitDecoratorMetadata`: vitest, tsdown and `isolatedDeclarations` do not reliably emit decorator metadata.
- Tests construct use cases directly with fakes; they do not use the container.
- Nothing below the composition root imports it. Today three application files and `http/app.ts` and `persistence/data-source.ts` import `apps/machine/src/config.ts`, and `http/full-document.ts` and `machine.routes.ts` import `bootstrap/`. Config reaches them as a typed value through a token; the bootstrap pieces they need become ports.

What the inversion touches, from the maps: the 9 domain files that import application or adapter types (`access-review`, `change-evidence`, `conversation`, `conversation-relation`, `incident-signal`, `jira-fields`, `questionnaire`, `ticket`, `slack-runs`), the 3 domain files that do I/O, the 53 application files that import adapter values, and the config and bootstrap imports above. The 4 application files that import `runner-video/tools/lib` directly switch to `@hardness/domain/shared`.

### Imports and public API

- Inside a feature: relative (`./slack-text.ts`).
- Across features inside one package: the package's tsconfig `paths` alias (`@domain/tasks`, `@application/pipeline`, `@adapters/http`). Prefixes differ per package, so a package's aliases never collide with another's when its source is read by a consumer.
- Across packages: the published subpath (`@hardness/domain/slack`). Each feature's `index.ts` is its public API and its export; importing past it (`@hardness/domain/slack/conversation`) is refused by the exports map and by dependency-cruiser.

### Toolchain

- **tsdown** builds every TS package and app. Packages use the library preset, apps the app preset, both from `config/tsdown-config`. Each package's entries are `src/*/index.ts`; tsdown writes the exports map.
- **Dev exports.** The exports map carries a development condition that points at `src`, so vitest and `pnpm dev` read source with no build first. Images and evals use `dist`.
- **Dev.** The machine runs `tsdown --watch` with an on-success restart instead of `tsx watch`.
- **Images.** The stage image runs `apps/factory/dist/main.mjs`; workspace code is bundled, npm dependencies stay external and are installed as today. `runner/build.sh` hashes the inputs that change the bundle. The machine image runs `apps/machine/dist/main.mjs`.
- **No declarations yet.** Every consumer reads source through the `development` condition and the images run bundles, so nothing needs a `.d.ts`: packages build with `dts: false`. `isolatedDeclarations` is turned on later, one package per PR (its cost is measured under [Toolchain findings](#toolchain-findings)). `base.json` gains `customConditions: ["development"]`.
- **turbo** gains `build` and `dev` beside `test` and `typecheck`. Typecheck stays `tsc --noEmit` per package: project references (`tsc -b`) need `composite`, which needs declaration output, and packages build without `.d.ts` for now.
- **Phase 2 runs with the cycle.** Until the inversion removes the application↔adapters cycle, both packages list each other, which pnpm tolerates and turbo refuses. Phase 2 is checked with per-package commands, and turbo is the check from phase 3 on.
- **dependency-cruiser** (`.dependency-cruiser.cjs`) enforces the package direction, the layer rules, no deep imports and no new cross-feature cycle. Today's cycles are a known-violations baseline that may only shrink.

Pinned versions and the spike's findings are in [Toolchain findings](#toolchain-findings).

## Rollout

One branch, `refactor/layer-packages`, one PR with a `Size-budget-override:` trailer. Open PRs are not rebased first; the codemod is re-runnable on any branch.

1. **Maps and toolchain** — the file maps in `scripts/restructure/`, the checker, the tsdown, turbo and dependency-cruiser config, the empty packages.
2. **The move** — a committed codemod (`scripts/restructure/move.mjs`) scaffolds the packages, applies the maps with `git mv`, writes the feature barrels and rewrites every import. `scripts/restructure/post-move.mjs` then patches every path written as a string (tests reading files beside them, `facts.mjs`, compose, the machine Dockerfile). Typecheck and the tests pass with the old cycles still present. Each package that runs database tests uses its own test database.
3. **The inversion** — in parallel lanes, one per group of features: ports and tokens, adapter value imports removed from application, borrowed DTOs moved into domain, the I/O in three domain files moved behind ports, the container filled.
4. **Builds and images** — tsdown builds, Dockerfiles and `runner/build.sh` on dist, `decision-defaults.json` imported so it is bundled, `credential-helper.mjs` copied to a fixed path, evals rewired, duplicates folded into contracts.
5. **Docs and verification** — CLAUDE.md, `docs/architecture.md`, `docs/contributing.md`, `docs/configuration.md` updated; the verification below.

## Verification

- `turbo run build test typecheck` green; dependency-cruiser passes against the baseline.
- `cargo clippy --all-targets -- -D warnings -A clippy::large_enum_variant` and `cargo test` in `apps/board` still green (the board is untouched, but contracts' `index.test.ts` reads its model).
- The stage image rebuilt from factory's dist; the machine rebuilt with `pnpm start`; one real card runs to the ship gate.
- evals' grading unit tests pass.
- The site's facts check passes with no diff (it reads contracts files by path and fails silently when one moves).

## Risks

- **The diff is not reviewable line by line.** About 1,300 moves plus the inversion of ~140 files and the declarations. The maps and the codemod are what to review for the move; the inversion lanes are reviewed per feature; the live card is the proof of no behaviour change.
- **Open PRs will conflict.** Re-running the codemod on their branches is the path back.
- **Git's credential helper has a runtime path.** `compose.yaml` names `/app/apps/machine/src/adapters/git/credential-helper.mjs` inside the machine container. The machine image copies it to a fixed path and compose names that path; a wrong path fails every push, which the live card catches.
- **The stage image now depends on a bundle.** A bundling fault shows up only in a container run, which is why the live card is part of the bar.
- **Dev exports and aliases resolve in three tools** (tsdown, vitest, tsc). The spike checks each.

## Alternatives considered

- **Layer-first folders inside the machine, no packages.** Smallest change; the layers stay a convention.
- **Feature-first with layers inside each feature.** Keeps a feature together, but splits the hexagon across 21 folders and leaves no package boundary.
- **Packages by consumer** (`@hardness/runtime` for what evals reuses). Matches today's reuse, but keeps the layers inside one package.
- **A `@hardness/platform` package** under application to break the application↔adapters cycle with moves only. Cheaper than the inversion, but keeps application calling infrastructure directly.
- **package.json `imports` (`#…`) instead of tsconfig paths.** Native to Node; chosen against in favour of one tsdown-resolved mechanism.

## Toolchain findings

From the spike on this branch (2026-12-03). Its configs are `config/tsdown-config/` (presets `library` and `app`) and `apps/factory/tsdown.config.ts`.

**Versions.** Every pin is at least two weeks old:

- `tsdown` 0.23.7. 0.23.8 is a day old.
- `dependency-cruiser` 18.8.0. Take 18.9.0 after 2026-12-06. It cannot use TypeScript 7.0's API, so `@swc/core` 1.16.22 parses the sources for it. Type-only imports (`import type`, `import { type X }`) are still seen and checked.
- `typedi` 0.10.0, kept to match workbench. It has had no release since 2021; we use only `Token`, `Container.set` and `Container.get`, and replacing it would touch only the `container.ts` files. With only `Token`, `Container.set` and `Container.get` it needs no `reflect-metadata` (checked in a scratch install).

**`.ts` imports.** tsdown builds today's sources with no tsconfig change: rolldown resolves the `.ts` specifiers, and `noEmit` doesn't get in its way. The output is `.mjs` and `.d.mts`.

**Factory from dist.**

- `apps/factory/dist/main.mjs` is 668 kB and builds in about a second. `@hardness/*` code is bundled. The Agent SDK, zod, Laminar, TypeSafe, `ai` and `eve` stay external, so the image keeps a production `node_modules`.
- `FACTORY_ROOT` resolves to `apps/factory` from both `src/` and `dist/`, so `roles/` and `prompts/` are found.
- A dry run (`LUNA_STAGE_DRY_RUN=1`) from dist gives the same answer as from source.
- **One break:** contracts reads `new URL("./decision-defaults.json", import.meta.url)`, which becomes `dist/decision-defaults.json` once bundled. It fails with ENOENT and falls back to the built-in defaults with a warning. The fix is to import the JSON (`with { type: "json" }`) so it is bundled.

**Dev exports.**

- `exports: { devExports: "development" }` writes `".": { "development": "./src/index.ts", "default": "./dist/index.mjs" }`, with `publishConfig.exports` pointing at dist.
- Vitest follows `development` by default and passed with contracts' dist deleted.
- tsc follows it when `base.json` has `customConditions: ["development"]`.
- Plain `node` needs `--conditions=development` to read source.
- The images must point at dist explicitly rather than rely on `publishConfig`.

**Aliases in vitest.** Vitest 5.0.5 on Vite 8.3.5 has native `resolve.tsconfigPaths: true`, so no plugin is needed. It goes in `config/vitest-config/base.ts`.

**turbo.**

- `build` depends on `^build`, with outputs `dist/**` and `.next/**`.
- `test` and `typecheck` need no `^build`, because they read source through the dev condition.
- `dev` stays persistent and uncached.
- A test that spawns a built bundle depends on its own package's `build`.

**`isolatedDeclarations`, measured.**

| Package | Errors | Mostly |
|---|---|---|
| contracts | 3,563 | TS9013 on zod schema exports; `stage.ts` 1,338, `packs.ts` 290, `config-v22.ts` 210 |
| machine (all layers) | 2,850 | TS9013 on zod and OpenAPI schema exports; `tasks.openapi.ts` 411, `slack.openapi.ts` 295 |
| factory | 76 | `core/luna-tools.ts` 28, eve agent tools 12 |

About 6,500 errors in total. Most are `export const X = z.object(…)`, which needs an explicit `z.ZodType<…>` or a split into `export type` plus a schema. That is why `isolatedDeclarations` is deferred: in this PR it would be about 6,500 hand edits for `.d.ts` files nothing reads.

**Bundle checked against the factory's own tests.** `apps/factory/src/main.test.ts` run against `dist/main.mjs`: 75 of 76 pass. The one that fails greps `main.ts` source for "claude" and cannot apply to a bundle, so it stays pointed at source.

## Notes on what was built

The five phases ran as planned, in one branch. Where the result differs from the decisions above, or adds to them:

- **The move** (`scripts/restructure/move.mjs`, then `post-move.mjs`): 1,502 `git mv` from the three maps, 4,576 import specifiers rewritten, 82 feature barrels. Twelve barrels had a name exported by two files; the second is exported as `<name>_from_<file>` and its importers were pointed at the alias, so nothing silently binds to the other declaration. The codemod also rewrote one `from "..."` inside a test's string literal; it was restored by hand.
- **The boundaries baseline** went from 1,145 violations after the move to 16, all `no-circular-between-features`. Every layer rule, deep-import rule and composition-root rule is at zero.
- **Ports.** Eight shared ports in `application/shared/ports/` (git with 65 methods, sandbox, fs, process, credentials, evidence storage, freeze, image), each with a typedi token; `apps/machine/src/container.ts` registers the adapters' port objects and bootstrap reads them with `Container.get`. Use cases take ports as required fields of the deps objects they already had, not as optional fields with an adapter default. No store interface moved to `domain/<feature>/<feature>.repository.ts`: the existing ones (`TaskStore`, `InboxStore`, `TicketStore`, …) already lived in application beside their use cases and stay there; the file name is the convention for a new pure-domain store. Pure helpers that sat in adapters (`isBranchName`, `HOST_GIT`, `escapeMrkdwn`, …) moved to domain; types and error classes in a port's contract moved to the port file.
- **Integration tests keep real adapters.** The decision says tests build use cases with fakes. Some application tests exist to run real git, Postgres, docker or http against a use case, and rewriting them as unit tests would lose what they check. They import the real code from `@hardness/testing/adapters/<feature>` (a one-line re-export each), which the layer rules allow, and pass the real port objects.
- **Not behind a port yet.** Three small modules in application still call `node:fs`: `shared/bounded-read.ts` (the hardened no-follow, non-blocking reads of container output, moved verbatim from the fs adapter because about 70 call sites build `ProjectSettings` with defaults), `shared/detect-disk.ts` and `evidence/file-exists.ts` (the I/O halves split out of two domain files). A follow-up moves them behind `FsPort`.
- **The workspace graph.** Phase 2 ran with application and adapters declaring each other. Once the inversion was done, each package declares only what its source imports (domain → contracts, application → domain, adapters → application), and the remaining cycle, `packages/testing` importing the layers while the layers use it in tests, is broken by declaring the three layer packages in the root `package.json` instead of in testing's: Node resolves them by walking up, and turbo leaves the root out of the package graph. `turbo run typecheck`, `build` and `test` all run.
- **Builds.** The machine bundles the layer packages from source (the `development` condition), so its build does not wait for theirs; `pnpm start` runs `apps/machine/dist/main.mjs`, and `pnpm dev` still watches source with tsx. The machine image runs the bundle; the git credential helper is copied next to it and to `/opt/luna/credential-helper.mjs`, the path `compose.yaml` names. The stage image builds the factory and the eve agents in a build stage and runs `apps/factory/dist/main.mjs` with only the external npm packages installed (4.81 GB → 4.77 GB; the toolchain layers dominate).
- **`decision-defaults.json`** is imported as JSON so both bundles carry it (from dist the old `new URL` read fell back to the built-in defaults, with only a warning). A file that is not valid JSON now fails the build instead of warning at boot; `pnpm eval defaults --write` always writes valid JSON.
- **Duplicates.** `sumTokens`, the run-folder file names (`stage/stage-files.ts`), the economy observer patterns, `NETWORK_ERRORS` and `REDIRECT_MAX` live in contracts once. `secretNameProblem` stays twice on purpose: contracts validates a project's secret names, the docker adapter guards a container's environment, and their tests require different answers (`OPENAI_API_KEY` is a valid container variable and a reserved project name).
- **The host-git guard** (`packages/adapters/src/git/__tests__/host-git.test.ts`) accepts the git port's `at` only under the names it is passed as (`git`, `host`, `deps.git`, `input.git`), not any `.at(`.

## Appendix: the file maps

- `scripts/restructure/machine-map.json` — every file under `apps/machine/src` and its destination.
- `scripts/restructure/contracts-map.json`, `scripts/restructure/factory-map.json` — the same for contracts and factory.
- `scripts/restructure/leftovers.md` — every placement made by rule rather than by name.
- `scripts/restructure/path-references.md` — every string path in Dockerfiles, scripts, workflows and docs that the move must update.
- `scripts/restructure/check-map.mjs` — checks a map covers every file once and every test lands in a `__tests__/`.
