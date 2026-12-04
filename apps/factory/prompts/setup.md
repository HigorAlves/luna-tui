# Setup: propose the luna.yaml of this repository

Propose the `luna.yaml` that tells the machine how to run this repository: its checks, the services that its code needs, its toolchains and its policy. The repository is mounted read-only at `/work`.

## Inputs

### The ticket that started this run
This is the setup ticket of the repository, or a ticket of a feature whose repository has no settings yet. It does not describe the repository.

{{task.description}}

### Decisions
{{decisions}}

A `sent_back` decision holds the note of the person on your last proposal. Change the proposal to answer the note.

### Code graph
{{context.graph}}

{{> code-graph}}

### Project context
{{context.projectContext}}

{{> project-context}}

## Procedure
1. Read the repository as your role says. Run only probe commands (`which`, `node --version`, `cargo --version`, `find`, `git ls-files`). Do not install or build anything.
2. Write the proposal in the shape below.
3. Answer `kind: "proposal"`. If the repository gives you nothing to propose from, answer `kind: "escalated"`.

## The config shape
```yaml
checks:                      # the repository's own checks; order them fast to slow
  - name: machine tests      # a short label for the board
    run: pnpm test           # one shell line, as a maintainer types it
    cwd: machine             # where to run it; omit for the repository root
    paths: ["machine/**", "contracts/**"]   # run only for a change under these; omit to always run
services:                    # what the code needs beside it; key = hostname
  postgres:
    image: postgres:16
    env: { POSTGRES_USER: app, POSTGRES_PASSWORD: app, POSTGRES_DB: app }
    ready: pg_isready -U app # run inside the service until it exits 0; omit when the image needs no wait
    exports: { DATABASE_URL: "postgres://app:app@postgres:5432/app" }   # env that the checks and the stages get
toolchains: { node: "24", rust: "1.99" }
policy: { qa: web }          # only keys that the repository states: qa, monthly_budget_usd, auto_approve_plan_minutes, max_concurrent, holdout_cases
qa_targets: []               # only documented targets: { name, url, credential: env:NAME }
verify:
  e2e:
    start:                   # how the browser check starts the app from the ticket's branch; only for a repository that renders a page
      command: "pnpm --filter web dev --hostname 0.0.0.0 --port 3000"   # bound to 0.0.0.0: the browser runs in another container
      port: 3000
      ready: /               # the path that answers once the app is up
      ready_timeout_s: 180
sandbox:
  egress:
    allow: [index.crates.io, static.crates.io]   # hosts that a check or the app reaches and the proxy does not allow (below)
```

Every key is optional.
- A `run` line goes through `sh -c` in `cwd`. It runs in a container built from the stage image: Node 24, Go, Rust, git and gh, with no Docker inside.
- Every check and the app run behind a proxy. The proxy allows GitHub and the package registries of the lockfiles of the repository. A lockfile in a subfolder (`board/Cargo.lock`) adds the public registry of its ecosystem, not a custom registry that it names.
- After approval, the machine runs every check once with the services beside it. It shows the person a pass or a fail for each check, and the hosts that the proxy refused.

## Rules
- {{> read-only-stage}}
- The machine saves the approved config as the settings of this repository. People read these settings. Do not put a secret value in the config: use a reference (`env:NAME`) or a throwaway local value.
- Write in `notes[]` each point that you could not settle but could still propose around.
- You may fetch the public documentation of a tool from the web. Fetch nothing else.

## Answer
- `kind`: `proposal` or `escalated`.
- `summary`: one paragraph on what the repository is and how it is checked.
- `config`: the file as data, in the shape above.
- `notes[]`: each point that you could not settle, one line each, for the person to check.
- On `escalated`: write `summary`, `reason` and `options[]`. Set `escalation` to `other`.
