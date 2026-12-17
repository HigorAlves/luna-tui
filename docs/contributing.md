# Contributing

We welcome issues and pull requests.

Machine tests need Postgres. Run `pnpm db:up` first. `packages/testing/src/database.ts` drops and recreates schema `public` in the test database. A checkout that tests beside another one must set its own `TEST_DATABASE_URL`, or the two checkouts wipe each other's data. Each package that runs database tests also has its own database (`TEST_DB_SUFFIX` in its vitest config), so packages may test in parallel. Unit tests must never call the real docker daemon or GitHub. Give them a fake.

Put a test in `__tests__/` beside the code it tests, and its fixtures in `__tests__/fixtures/`. A test in `packages/application` that needs a real adapter imports it from `@hardness/testing/adapters/<feature>`. Do not import `@hardness/adapters` there. Never add `@hardness/adapters`, `@hardness/application` or `@hardness/domain` to `packages/testing/package.json`. That brings back a cycle in the workspace graph. See [Layout of the packages](architecture.md#layout-of-the-packages).

`make check` runs the checks a pull request runs, one row and its time each, and shows a step's output only when it fails (`DEBUG=1` streams all of it). Run these checks before you send a change:

```sh
pnpm turbo run typecheck   # tsc --noEmit in every package; `pnpm -r typecheck` does not work
pnpm turbo run test        # machine, contracts, factory, the layer packages and the evals' grading (the evals tests also check every decision case's reading against the pack's own criteria: see evals/README.md)
pnpm turbo run build       # tsdown builds every package and app
pnpm boundaries            # the layer and import rules (dependency-cruiser)
make app-test-ci      # the macOS app's untagged suites (CI runs them), for a change in apple/ (needs Xcode 27 and xcodegen); tagged suites: make app-test-ui, -process, -heavy, -serial
pnpm test:release     # the app's release tooling, for a change in scripts/release/
pnpm golden           # end-to-end, needs a running machine (see docs/install.md)
```

`pnpm boundaries` fails on a new violation of the layer rules. `.dependency-cruiser-known-violations.json` records the old ones, and it may only shrink. After you fix a recorded violation, run `pnpm boundaries:baseline` and commit the smaller file. Never add a violation to it. `pnpm boundaries:fixture` tests the rules themselves.

A change of engine or model needs an eval scorecard in its description. These changes count:

- A new catalog entry in `packages/contracts/src/models.ts`.
- An engine that points at another model.
- A new default engine for a pack.
- A runtime SDK bump.

Run `pnpm eval --pack <pack> --engine <new> --against <old>` for every pack that the change touches. See [evals/README.md](../evals/README.md). Evals need a model credential. They run on your machine, not in CI.

These are the runtime SDKs: `@anthropic-ai/claude-agent-sdk`, `eve`, `@typesafe-ai/sdk` and the Codex CLI in `apps/machine/runner/Dockerfile`. A runtime SDK bump goes alone. Pin an exact version. The bump must pass the conformance table in `apps/factory/src/runtimes/conformance/`. The table runs in `pnpm --filter @hardness/factory test`. It uses each runtime's fake and needs no credential. Find the steps in [runbooks/upgrade-a-model.md](runbooks/upgrade-a-model.md).

A change to the questions, criteria or bars of a decision pack re-runs its baselines. Run `pnpm eval --pack <pack> --engine <engine> --save-baseline` on each engine in `packages/contracts/src/decisions/decision-defaults.json`. Then run `pnpm eval scorecard`. Put the scorecard's row in the description. See [runbooks/calibrate-decisions.md](runbooks/calibrate-decisions.md).

Run anything that needs a model as a pack through the harness. A pack is a role in `apps/factory/roles/`, a prompt in `apps/factory/prompts/`, an entry in `packages/contracts/src/packs/packs.ts`, or typed questions for a decision pack. Use an engine from `packages/contracts/src/engines/engines.ts` and that engine's runtime. Never call a provider's API directly. The whole point is that everything runs locally on the user's own Claude subscription or Codex login. Metered keys are opt-in. `CLAUDE.md` at the root tells the agents the same.

Text that a model reads (prompts, roles, skills) follows the house writing rules. A passage that several prompts or roles share lives once in `apps/factory/prompts/fragments/<name>.md`, and a prompt, a role or an `eve.md` includes it with `{{> name}}`. A skill cannot include one: it is copied as it is. The rules every run needs live in `factoryRules()`, and the role, the stage, the escalation and the data note in the prompt header, both in `apps/factory/src/core/render/render.ts`. `apps/factory/src/__tests__/style.test.ts` fails on a word the glossary retired, on a sentence over 25 words, and on a prompt or a role without its standard sections. A file keeps an old use only through its entry in `style-exceptions.json` beside the test; that list only shrinks.

Keep a PR under about 300 changed lines where you can. Copied prompts and skills do not count. A bigger change says why in its description.

**Docs follow ASD-STE100.** Write all docs in Simplified Technical English (ASD-STE100). Follow these rules:

- Keep every prose sentence to 25 words or fewer.
- Keep every procedural sentence to 20 words or fewer.
- Give each step one instruction.
- Write in the active voice. Name who does the action.
- Do not change a heading, a fenced block, a link target or a table's column count in a rewrite.

This repository has no license file yet. The maintainers must choose one.
