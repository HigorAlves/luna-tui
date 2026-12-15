---
name: luna-setup
description: Set Luna up on the current repository, or fix the setup it has. Drafts the repo's luna.yaml (checks split by area, services, toolchains, prepare steps, how the browser check starts the app, the sandbox's egress hosts) and, when the machine's image cannot run the repo, a .devcontainer that can; checks the file against the machine, imports it into the project's settings, proves every check and an agent's own test run in the machine's sandbox, and opens it as a PR. Use when the person asks to set up, onboard, configure or connect Luna (or "the machine", "hardness") on a repo, to write or fix a luna.yaml or a devcontainer for Luna, or when Luna's runs on a repo fail for setup reasons (a check that cannot run, a missing tool or env in the sandbox, a host the sandbox refused, an e2e app that never starts, Verify rerunning the whole suite after every fix).
---

# Set Luna up on this repository

Luna runs a repository from one file at its root, `luna.yaml`: how to check it, what runs beside it, how to start its app for the
browser check, which hosts its sandbox may reach, and how the pipeline should behave. When the machine's runner image cannot run the
repo, a `.devcontainer/` gives the sandbox its own image. You write both with the person, the machine checks, imports and proves them,
and they land as a PR.

Read these before you draft, next to this file:
- `references/luna-yaml.md`: the keys.
- `references/check-splitting.md`: how to split the checks by area, and why.
- `references/devcontainer.md`: when and how to write the sandbox image.

Work in this order and keep the person posted in one line per step. Never put a secret value in a file: it is committed. A credential
is a reference (`env:NAME`); a service's env and a Dockerfile's `ENV` hold throwaway values only, the ones CI itself commits.

## 1. Find the machine and the project

The machine's API is `${LUNA_MACHINE_URL:-http://127.0.0.1:4318}`, its token in `~/.config/hardness/machine-api-token`:

```bash
LUNA="${LUNA_MACHINE_URL:-http://127.0.0.1:4318}"
AUTH="Authorization: Bearer $(tr -d '[:space:]' < ~/.config/hardness/machine-api-token)"
case "$(curl -s -o /dev/null -w '%{http_code}' -H "$AUTH" "$LUNA/health")" in 200|503) echo up ;; *) echo down ;; esac   # 503 is up with problems: /health lists them
SLUG=$(gh repo view --json nameWithOwner -q .nameWithOwner | tr '[:upper:]' '[:lower:]')
curl -sf -H "$AUTH" "$LUNA/projects" | jq --arg s "$SLUG" '.projects[] | select((.slug|ascii_downcase) == $s) | {id, slug, checkout, settings}'
PROJECT=<the id above>
```

- Down or no token: say so, and offer to go on without it (see the last section).
- The machine sees only repositories under `LUNA_REPOS_DIR` (`~/Developer` by default). If this repo is elsewhere, say so before step 7.
- No project for the repo: link it with `POST /projects` (`{ "repo": "owner/name" }` and an `Idempotency-Key` header), after the person agrees.
- Keep the project's `id`. `settings.source` says where its settings come from: `person` means someone edited them in Luna Notch.

## 2. Read the repository

If a `luna.yaml` exists, check it first (step 6) and treat this run as fixing it: keep what works, ask before removing anything.

Read, do not build or install:
- Manifests and lockfiles, **at the root and in subfolders** (`find . -name package.json -o -name Cargo.lock -o -name go.mod -o -name pyproject.toml -o -name Gemfile.lock | grep -v node_modules`), and the workspace files.
- **The workspace graph**: each package, its scripts, and the workspace packages it depends on (`references/check-splitting.md`).
- CI workflows (`.github/workflows/*`): the commands CI runs are the best list of checks, and its `services:` blocks the best list of
  services. Note too **the env CI sets for the test job**, **the toolchain versions** it installs, **the system tools** it installs
  (`apt-get install postgresql-client`, `jq`), and **the files it writes before the tests** (`cp config/example.cfg config/local.cfg`).
- `compose.yaml`/`docker-compose.yml`, `.env.example`, test setup files: databases, caches, brokers, and the env the code reads.
  **A test setup that starts Testcontainers** (`@testcontainers/*`, `testcontainers` in Python) cannot run in the sandbox: there is no
  Docker inside. Note it for step 4.
- **Test-order quirks**: a test file that must run first (`tests/test_1_setup_db.py`), a fixture that creates the schema, a seed script.
- The README's development section, `docs/`, and any `AGENTS.md` or `CLAUDE.md`.
- Script bodies, not only names: `"test": "vitest"` is a watcher; the check is `vitest run`.

## 3. Ask the person what only they can decide

Use the AskUserQuestion tool, at most two rounds of up to four questions, each option with what it does; put your suggestion first.
Ask only what the tree cannot answer:
- **Spend and pace**: `policy.monthly_budget_usd`, `policy.max_concurrent`.
- **How much the machine does alone**: `policy.auto_approve_plan_minutes` (default 10; `off`, or minutes), `ship.auto_merge` (`off`, `low`,
  `medium_when_review_required`, `medium`), `plan.approvers`.
- **The browser check**: confirm the start command and port you found, or `policy.qa: none`; a deployed target (`qa_targets`) only if
  the person names one.
- **Anything you could not settle** from the tree (a check you are unsure runs, a service whose image you guessed, the areas to split by).

Leave every other section at its default unless the person asks for it.

## 4. Draft the files

**`luna.yaml`** at the repository root, the sections in the reference's order, a comment on every entry that is not obvious (why a host is
allowed, why a check is scoped, why the checks are split):
- **checks**: one per area and kind, along the workspace graph, each with narrow `paths` and realistic `minutes`
  (`references/check-splitting.md`). Quote every turbo filter that has a glob or a `!`, and dry-run each one to count the tasks it selects.
- **services**: each one the tests need, with `ready` and the `exports` the code reads. A Testcontainers setup reads the service's URL
  from an env var the service `exports` (for example `INTEGRATION_POSTGRES_URL`); when the test setup has no such switch, the switch is a
  change to the repo's test code, in its own PR (step 11).
- **prepare**: what CI does inline before the tests and a clone needs too: a gitignored config file (`cp config/example.cfg config/local.cfg`),
  a code generator. At most 10 lines; they run after the install in every clone, with no secret.
- **toolchains**: from `engines`, `.nvmrc`, `rust-toolchain`, `go.mod`, `.python-version`, CI matrices.
- **verify.e2e.start**, for a repo that renders pages: the serving package's `dev` or `start` script, bound to `0.0.0.0` with the framework's
  flag (`--hostname`, `--host`, `-H`), its port and a ready path. The browser runs in another container, so `localhost` binding never works.
  No pages (a library, a CLI, an API with no UI): leave it out and set `policy.qa: none`.
- **sandbox.egress.allow**: every check and the app run behind a proxy that lets out only GitHub and the package registries of the
  repo's lockfiles (a tracked lockfile in a subfolder counts too, for its ecosystem's public registry). Add what else the tree shows a
  need for, with a comment saying why: a custom registry a subfolder's lockfile names, a tool a script downloads (corepack fetches pnpm
  from `registry.npmjs.org`), fonts or assets fetched at build time (`fonts.googleapis.com`, `fonts.gstatic.com`), an API the tests call.
- **sandbox.cpu / memory_gb**: raise them only for a suite that CI runs on a bigger runner, or that the proof shows killed (exit 137).

**`.devcontainer/`** when the machine's runner image cannot run the checks: a toolchain version, a system tool, CI's test env
(`references/devcontainer.md`). Put CI's test env in the Dockerfile as `ENV`, not in `containerEnv`: `containerEnv` reaches the checks
but not the agents, and an agent that runs one test file must see the same env.

**`AGENTS.md`** (or the repo's agent file, when it has one): a short section with what an agent running a single test must know and
cannot guess: a test file to run first, a config file to create, the env a test reads. Keep it to the quirks; Luna's agents read it.

## 5. Ask before you write outside `luna.yaml`

Show the person the `.devcontainer/` and `AGENTS.md` drafts in one message, and write them after they agree. Write `luna.yaml` at once.

## 6. Check the file

```bash
jq -Rs '{text: .}' luna.yaml | curl -sf -X POST -H "$AUTH" -H 'content-type: application/json' --data @- "$LUNA/repos/config/check"
```

The answer is `{ok, problems[], warnings[], unknownKeys[]}`. Fix every problem. An unknown key is ignored by the machine, so it is almost
always a typo: fix it or remove it. Read the warnings to the person. Check again until `ok` is true and `unknownKeys` is empty.

## 7. Import it into the project's settings

The machine runs a project from its settings, not from the file: the proof reads the settings too. Import the file from this checkout:

```bash
curl -sf -X POST -H "$AUTH" "$LUNA/projects/$PROJECT/settings/import" | jq '{rev, source}'
```

- It replaces the settings whatever they were. When step 1 showed `source: person`, read `GET /projects/$PROJECT/settings` first,
  show the person what the import would drop, and ask.
- A 422 `invalid` lists every issue: fix the file and check again. A 404 `no_file` means the machine's checkout is not this folder.
- From now on, the machine's cards use these settings. The PR (step 11) keeps the repo's file the same as the settings.

## 8. The sandbox image

Only with a `.devcontainer/`. The skill never approves an image: the approval trusts the image with the stage's credential.

```bash
curl -sf -H "$AUTH" "$LUNA/repos" | jq --arg p "$(pwd -P)" '.[] | select(.repo == $p) | {image, notes}'   # .repo is the checkout's path
```

- `image.pendingDockerfile` is `{ path, key, changed }`. Tell the person to approve it in Luna Notch (Harness → Repos), or to run
  `POST /repos/base/approve` with `{ repo, base: "<key>" }` themselves.
- Poll in the background until `image.inUse` is the repo's own image (`hardness-runner-<slug>:<hash>`), or `image.lastFailure` says why the
  build failed. Fix the Dockerfile and ask again: an edit changes the key.

## 9. Prove it in the sandbox, with an agent's test run

The proof runs in a throwaway clone of the repository, made as a card's workspace is (never in this checkout): every check of the
project's settings once in the machine's sandbox, with the services beside it and the egress list, exactly as a card's checks run; then,
when the settings have `verify.e2e.start`, the app is started the way the browser check starts it and must answer its ready path.

**Add one agent test to the proof.** An agent that runs a single test does not get a check's `cd`, inline env or wrapper script. Before
proving, add a check named `agent smoke` with the command an agent would type for one fast test file, from the repo root, with no env in
front (`pytest tests/test_health.py -x`, `npx vitest run apps/client/src/app.test.ts`), through a settings patch:

```bash
REV=$(curl -sf -H "$AUTH" "$LUNA/projects/$PROJECT/settings" | jq -r .rev)
curl -sf -H "$AUTH" "$LUNA/projects/$PROJECT/settings" | jq --arg cmd "<the command>" '{checks: (.values.checks + [{name: "agent smoke", run: $cmd, minutes: 2}])}' \
  | curl -sf -X PATCH -H "$AUTH" -H "If-Match: $REV" -H 'content-type: application/json' --data @- "$LUNA/projects/$PROJECT/settings" | jq '{rev}'
```

A merge patch replaces a list whole, so the patch carries every check. Then prove:

```bash
JOB=$(curl -sf -X POST -H "$AUTH" -H 'content-type: application/json' -d "{\"repoPath\":\"$(pwd -P)\"}" "$LUNA/repos/config/prove" | jq -r .id)
until [ "$(curl -sf -H "$AUTH" "$LUNA/repos/config/prove/$JOB" | jq -r .state)" != running ]; do sleep 15; done
curl -sf -H "$AUTH" "$LUNA/repos/config/prove/$JOB" | jq '{state, error, check, proof: (.proof | {proof: [.proof[] | {name, ok, tail}], app, refused}), suggestedAllow}'
```

A proof installs the dependencies in the clone and runs every check, so it can take a while (up to the checks' minutes, plus the app's
`ready_timeout_s`); poll in the background and tell the person it is running. Jobs live in memory: after a machine restart, start again.
Then, for each result:
- **A check failed**: read its `tail`. A wrong command or folder is yours to fix. A missing service or env is yours to add. A host in
  `refused` explains most "fetch failed" and "could not resolve" errors. A missing tool or toolchain version goes in the `.devcontainer/`.
- **`agent smoke` failed and the checks passed**: the checks get something an agent does not. Move that env into the Dockerfile's `ENV`,
  that setup into `prepare`, or that quirk into `AGENTS.md`.
- **`suggestedAllow`** names the hosts a check was refused, as entries for `sandbox.egress.allow`. Do not add them silently: show each with
  the check that wanted it, and add the ones the person agrees a check needs. A host nobody expected is worth a question, not an entry.
- A check that cannot pass in a sandbox (it needs a real cloud account, a GPU, Docker inside) comes out of `checks`, with a comment.
- **`app`** is the app start: `ok` with the `seconds` it took to answer, or the `reason` it did not and its `logTail`. Not answering is
  usually a `localhost` binding (bind `0.0.0.0`), the wrong port or ready path, a `ready_timeout_s` too short for a first build, an env
  var the app reads (a service's `exports`, or a secret in `verify.e2e.start.secrets`), or a host in `refused` (fonts, an API).

After a change to the file: check it (step 6), import it (step 7), add `agent smoke` again and prove again, until every check and
`agent smoke` pass and the app answers, or the person accepts what still fails. The last import drops `agent smoke`, because the
committed file does not have it.

## 10. Leave the machine as the file says

Import the final file once more (step 7) so the settings hold no `agent smoke` and match what the PR commits.

## 11. Open the PRs

Ask before pushing. **One PR** holds `luna.yaml`, `.devcontainer/` and the `AGENTS.md` section:

```bash
git switch -c luna/setup
git add luna.yaml .devcontainer AGENTS.md   # only the ones you wrote
git commit -m "chore: set Luna up on this repository"
git push -u origin luna/setup
gh pr create --fill
```

A change to the repo's test code (a Testcontainers switch to the service URL) goes in **a separate PR**, so the team reviews code apart
from configuration.

Follow the repository's own PR template when it has one (`.github/pull_request_template.md` and the other places GitHub reads). Otherwise
keep the body short: what the files set up, how the checks are split, which checks and the agent test passed in the sandbox, which hosts
it allows and why, and anything still open. Credit no AI in the commit or the PR.

End with one line for the person: the PR links, how many checks passed, whether the image waits for their approval, and what to do next
(merge it, then create the first card).

## Without the machine

Steps 1 to 5 and 11 still work. Write the files, tell the person the check, the import, the image approval and the proof are still owed,
and give them the calls to run once the machine is up.
