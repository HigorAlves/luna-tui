# RFC 0017 — Atlas: documentation and a migration plan across repositories

- **Author:** Higor Alves
- **Status:** Proposed
- **Created:** 2026-12-07
- **Related:** [RFC 0008](./0008-manager-and-compliance-agents.md) (documents a person approves before they are published), [RFC 0015](./0015-headless-backend-for-luna-notch.md) (the API is the client surface), [RFC 0016](./0016-layer-packages-and-feature-folders.md) (where the code goes)

## Summary

Atlas reads a set of repositories and writes two things: documentation of what is there, and a plan to move it to the company's architecture standard.

1. **Three agents read each repository**, several repositories at once: one maps it, one lists what it exposes and calls, one audits it against the standard.
2. **Code links the repositories.** It matches callers to targets, finds cycles, shared tables and calls nobody answers, and sorts the migration into waves.
3. **Three agents work across repositories** on those results: one explains the system, one proposes shared packages, one writes the roadmap and a plan per repository.
4. **A person approves twice**: before the documents open as pull requests, and before the roadmap becomes Jira tickets.

Agents hand each other JSON, never prose. The same repositories give the same graph and the same wave order.

## Why

Luna knows one repository at a time. A card has one `repoPath`; the review, the graph and the budgets all assume it. Questions that span repositories have no home: which service calls which, which two write the same table, what must move first.

The parts exist. `runPackOnce` runs a pack with no card. `ensureCleanCheckout` gives the default branch of a repository. The Graphify graph is built for every known repository. The retro already opens a documentation pull request from Markdown that the host wrote. What is missing is a group of repositories, a way to give an agent the company's standard, and a pack whose product is a document.

## Decisions (the owner's)

- A **workspace** names the repositories, the standard and the documentation repository. It is a setting the machine stores, like a project's settings, and a client sets it through the API. One run covers one workspace.
- Outputs are **pull requests**: each repository gets its own documents, and one documentation repository gets the system documents and every JSON file. Nothing is pushed before a person says yes.
- Luna ships a **default standard** (the appendix): the folder structure, layers and names of the owner's reference monorepo. A workspace uses it until the owner saves a standard of their own on that workspace.
- After the roadmap, a second approval **files Jira tickets**: one epic, one story per item.
- A run is started and followed **through the machine API only**. Nothing goes into the board.
- A second run **rescans only the repositories that changed**.
- **Code computes** the links and the order. The agents explain them.
- Every text an agent reads (roles, prompts) follows **ASD-STE100 Simplified Technical English**.
- Nothing here names a language, a framework, a build tool or a repository.

## Design

### The run

```
workspace → run
  each repository, N at once:   profile → contracts → audit (against the standard)
  code:                         link the contracts → topology
  across repositories:          topology notes, shared packages
  code:                         wave order
  across repositories:          migration plan
  approval 1:                   open the pull requests
  approval 2:                   file the Jira epic and stories
```

Atlas is its own feature (`atlas`), built like the Slack triage and the compliance status report: a runner over `runPackOnce`, its own tables, its own routes. It is not a card and it does not use the generic jobs queue (see Alternatives).

### The workspace

A workspace is a row the machine stores (`atlas_workspaces`), handled like a project's settings: it carries a `rev`, a client reads and changes it through the API, and a change with a stale `rev` is refused. No file on the host holds it, so the notch can create and edit one.

```jsonc
{
  "id": "payments",                  // a slug, set at creation
  "name": "Payments",
  "rev": 4,
  "repos": [
    { "repo": "github.com/acme/billing-api" },
    { "repo": "github.com/acme/ledger" },
    // a large repository, read as several units
    { "repo": "github.com/acme/platform", "paths": ["services/invoices", "services/payouts"] }
  ],
  "docsRepo": "github.com/acme/engineering-docs",
  "docsDir": "docs/atlas",           // where documents go inside each repository
  "jira": { "site": "acme", "project": "PAY" },
  "atOnce": 3,                       // repositories read at the same time
  "budgetUsd": 40,                   // one run stops asking for more work past this
  "standard": { "source": "default", "name": "default-standard.md", "sha256": "…", "chars": 6200 }
}
```

A repository is named by its address (`host/owner/name`), the key project settings already use, and resolved through the machine's repository map, so the API never carries a host path. Saving a workspace with a repository the machine does not know is refused, with its name.

A workspace always has a standard. It starts on the default one, which ships with the machine as a file (`apps/factory/standards/default.md`) and is the appendix of this RFC. To replace it, the client sends a document and the machine stores it beside the workspace (`PUT /atlas/workspaces/{id}/standard`, Markdown, at most 200,000 characters; a longer one is refused, not cut). The standard is text, never a path. The workspace shows its source (`default` or `custom`), name, hash and size; the text is read back from its own route. `DELETE` goes back to the default. A new standard, or a new default in a later version of Luna, changes the hash, which makes every audit run again.

The default is a document, not code. The harness knows nothing of what it says: the auditor reads it as it reads a custom one, and cites its rules by their headings. A rule that does not apply to a repository (a rule about a web application in a repository with none) is reported as not applicable, never as a gap.

`docsRepo` and `jira` are each optional. Without `docsRepo` the system documents can be read from the API but not published. Without `jira` the second approval does not exist.

### The six packs

All are agent packs that run in no card state, read-only, on the engines below until an eval measures better ones.

| Pack | Role | Reads | Answer | Engine, effort |
|---|---|---|---|---|
| `atlas_profile` | `repo-cartographer` | one repository | `RepoProfile` | `claude:sonnet`, medium |
| `atlas_contracts` | `contract-scout` | one repository | `RepoContracts` | `claude:sonnet`, medium |
| `atlas_audit` | `architecture-auditor` | one repository, the standard | `ComplianceAudit` | `claude:sonnet`, high |
| `atlas_topology` | `topology-mapper` | every profile and contract list, the topology | `TopologyNotes` | `claude:opus`, high |
| `atlas_shared` | `shared-kernel-extractor` | every profile, the candidate groups, the standard | `SharedPackages` | `claude:opus`, high |
| `atlas_strategy` | `migration-strategist` | topology, audits, shared packages, wave order, the standard | `MigrationPlan` | `claude:opus`, high |

**What a per-repository pack is given.** `/work` is a clean checkout of the default branch. The repository's graph is mounted at `/graph`, a path the factory's guards already allow. The input carries a file inventory the machine made from `git ls-files`: the folder tree with counts, and the paths of files that look like manifests, interface descriptions, schema files, container files and example environment files, found by generic name patterns. The agent has Read, Glob, Grep and the `graphify` commands. The inventory is where the "deterministic tools" of the original brief go: the machine lists, the agent reads. No parser for one ecosystem is added to the harness or the runner image.

**What a cross-repository pack is given.** `/work` is a folder the machine assembles: one JSON file per repository and pack, plus `topology.json`, `candidates.json` and `waves.json`. No repository's code is mounted, and no agent's Markdown is in the folder. This needs no new mount point and no change to the guards.

**The standard** reaches `atlas_audit`, `atlas_shared` and `atlas_strategy` as quoted data in the input (`context.atlas.standard`), the way the compliance pages reach the compliance reviewer. The auditor's role tells it to judge against that file only, and to cite the rule it applies by its heading.

**Limits.** 80 turns and 30 minutes for a per-repository pack; 40 turns and 20 minutes for a cross-repository pack.

### The answers

The answer is the artifact: the factory checks it against the pack's schema before the run counts as done, so a handoff is JSON by construction. Lists have caps, and an answer that reached one says so (`truncated: true`), which the documents then show.

```ts
/** Where something was seen. Every claim about code carries at least one. */
Evidence = { path: string, line: number }

RepoProfile = {
  purpose: string,                      // what the code does, from the code
  stack: Array<{ name, version?: string, evidence: Evidence }>,
  entryPoints: Array<{ kind: "http" | "worker" | "cli" | "job" | "library" | "other", name, evidence: Evidence }>,
  modules: Array<{ path, responsibility: string, dependsOn: string[] }>,
  patterns: Array<{ name, where: Evidence[] }>,
  shareable: Array<{                    // code another repository may also have
    kind: "dto" | "middleware" | "error" | "primitive" | "client" | "config" | "other",
    name, shape: string,                // its fields or signature, one line
    crossCutting: boolean,              // infrastructure, not the domain's own model
    evidence: Evidence,
  }>,
  unknowns: string[],                   // what the code did not show
  prose: { overview: string, layout: string },
  truncated: boolean,
}

RepoContracts = {
  provides: Contract[],                 // what others can call or read
  consumes: Contract[],                 // what this repository calls or reads
  prose: { summary: string },
  truncated: boolean,
}
Contract = {
  kind: "http" | "graphql" | "grpc" | "message" | "webhook" | "table" | "other",
  // http: method + path; grpc: service + method; message: topic or queue; table: store + name
  key: { method?: string, path?: string, service?: string, name?: string, store?: string },
  access?: "read" | "write",            // tables and messages
  target?: string,                      // consumes: the host, variable or client it names
  confidence: "verified" | "inferred",  // inferred: from a URL, a variable or a config value
  evidence: Evidence,
}

ComplianceAudit = {
  score: number,                        // 0 to 100, from the findings, computed by the machine
  findings: Array<{
    rule: string,                       // the heading in the standard
    severity: "blocker" | "major" | "minor",
    title: string, detail: string,
    evidence: Evidence[],
    effort: "small" | "medium" | "large",
  }>,
  compliant: string[],                  // rules the repository already follows
  notApplicable: string[],              // rules with nothing in this repository to judge
  prose: { summary: string },
  truncated: boolean,
}

TopologyNotes = {
  couplings: Array<{ kind: "cycle" | "shared_table" | "chatty" | "other", repos: string[], risk: string }>,
  orphans: Array<{ ref: string, reading: string }>,     // what an unmatched call probably is
  prose: { overview: string, risks: string },
}

SharedPackages = {
  packages: Array<{
    name: string, purpose: string,
    members: Array<{ repo: string, name: string }>,     // from the candidate groups
    crossCutting: true,
    usedBy: string[],
  }>,
  keepSeparate: Array<{ group: string, reason: string }>, // looks alike, belongs to one context
  prose: { summary: string },
}

MigrationPlan = {
  waves: Array<{ wave: number, why: string, risks: string[] }>,   // text for the order code gave
  repos: Array<{
    repo: string,
    steps: Array<{ title: string, detail: string, findings: string[], effort: "small" | "medium" | "large" }>,
  }>,
  prose: { summary: string },
}
```

`TopologyNotes` and `MigrationPlan` hold no graph and no order: those come from code, and the agents may only refer to them. A wave number or a repository name the code did not produce is dropped from the answer with a note.

**Only observed code.** After each per-repository run the machine checks every `Evidence.path` against `git ls-files` and every line against the file's length. An item with no valid evidence is removed and counted in the run's notes. The roles say the same in words: report what the code shows, and put what it does not show in `unknowns`.

### What code computes

Pure functions in `packages/domain/src/atlas/`, written test-first.

- **Links.** Each `consumes` is matched to a `provides` of another repository. HTTP matches on method and a path normalised so that `/users/{id}`, `/users/:id` and `/users/42` are the same. gRPC matches on service and method. Messages match on topic or queue name. Tables match on store and name. The result, `topology.json`, holds the edges with the lower of the two confidences, the cycles, every table that two or more repositories write, and the orphans: a call with no target and a route with no caller, each listed, never hidden.
- **Candidate groups.** The `shareable` entries of all profiles are grouped by normalised name and shape. A group needs two repositories. The extractor judges groups; it does not search code.
- **Waves.** A topological sort: shared packages first, then repositories nothing depends on, then inward, the ones most depended on last. A cycle becomes one wave with a note. The function refuses an order in which a repository moves before a shared package or a contract change it needs.
- **Scores.** The audit's `score` is computed from its findings by a fixed weight, so two audits compare.
- **Diagrams and documents.** Mermaid diagrams come from `topology.json`. The Markdown files are assembled by code: headings, tables and diagrams from the JSON, and the agents' `prose` fields in the sections that need sentences.

| Document | Where | From |
|---|---|---|
| `ARCHITECTURE.md` | each repository | `RepoProfile` |
| `INTEGRATIONS.md` | each repository | `RepoContracts`, its edges |
| `GAP_ANALYSIS.md` | each repository | `ComplianceAudit` |
| `REFACTOR_PLAN.md` | each repository | `MigrationPlan.repos`, its wave |
| `SYSTEM_MAP.md` | documentation repository | `topology.json`, `TopologyNotes` |
| `SHARED_LIBS_PLAN.md` | documentation repository | `SharedPackages` |
| `MIGRATION_ROADMAP.md` | documentation repository | `waves.json`, `MigrationPlan` |
| every JSON file | documentation repository | as stored |

### Keeping results, and running again

Besides the workspaces, two tables: `atlas_runs` (a run, its state, notes, cost, the pull requests and ticket keys it made) and `atlas_results` (one answer). A result's key is the workspace, the repository unit, the pack, the repository's head commit, and for the audit the hash of the standard. A run reuses any result whose key matches, so an unchanged repository costs nothing; the cross-repository steps always run again, because any change can move them. The key should also hold the version of the pack's own text, so that a changed role or prompt reads again (see Open points).

A repository that fails (its checkout, its agent, its answer) becomes a note on the run and a marked gap in the documents. The run goes on. A machine restart resumes a run from its stored results.

Money: the cost of each pack run is added to the run and to the machine's daily total. Before each pack starts, the run checks the workspace's `budgetUsd` and the daily ceiling; past either it stops asking for work, keeps what it has, and says which steps did not run.

### The API

| Route | Does |
|---|---|
| `GET /atlas/workspaces`, `POST /atlas/workspaces` | Lists the workspaces, each with what it can do (audit, publish, tickets); creates one. |
| `GET`, `PATCH`, `DELETE /atlas/workspaces/{id}` | Reads, changes (with `rev`) or removes one. Removing a workspace removes its stored results, not its pull requests or tickets. |
| `GET`, `PUT`, `DELETE /atlas/workspaces/{id}/standard` | The standard's text: the default until one is put; `DELETE` returns to the default. |
| `POST /atlas/runs` | Starts a run for a workspace. Answers 202 with the run. One run per workspace at a time. |
| `GET /atlas/runs`, `GET /atlas/runs/{id}` | State, per-repository progress, notes, cost. |
| `GET /atlas/runs/{id}/files` | The documents and JSON as they would be published, to read before saying yes. |
| `POST /atlas/runs/{id}/publish` | Approval 1: opens or updates the pull requests. |
| `POST /atlas/runs/{id}/tickets` | Approval 2: files the epic and the stories. |
| `POST /atlas/runs/{id}/stop` | Stops a run; stored results stay. |

Workspace and run changes go on the event stream like other state.

### Publishing

The host does it, as the retro's documentation pull request does: it writes the files into a clean checkout (refusing a path that is or passes through a symlink), commits with the pinned git call, pushes `luna/atlas-<workspace>` and opens a draft pull request. A later run pushes to the same branch and updates the same pull request, so a repository never has two. A document whose text holds a token-shaped string is refused. A repository whose documents did not change gets no commit.

### Tickets

One epic for the roadmap; one story per step of `MigrationPlan.repos`, with its repository, wave, effort and the findings it closes, in wave order. `createIssue` on the Jira port gains an optional parent. The keys are stored on the run with the step they came from, so a second call files only what is new.

## Alternatives

- **A workspace file on the host** (`~/.config/hardness/atlas.yaml`). Simple to write by hand, but a client cannot set it, and its path to the standard would put a host path in the design. Project settings already live in the database behind the API; a workspace follows them.
- **A card route.** A card has one repository, a state machine, columns and gates the board draws. Stretching it to many repositories touches all of those, and the board takes no new feature.
- **The jobs queue.** It gives `POST /jobs` and progress for free, but it does not keep its input, a restart fails a running job, and Atlas needs results that last between runs.
- **`PackRuns`.** Two runs at a time, no extra mounts, and the run folder is deleted when the call ends.
- **Agents that compute the graph.** Less code, but two runs over the same repositories could give different links, and a wrong order could not be caught by a test.
- **Agents that write the Markdown files.** The answer caps and the checks apply to JSON; a free document can say anything. Code assembles the documents and the agent writes only bounded sections.
- **A new mount for scan results.** The guards allow a fixed set of paths; using `/work` for the assembled folder needs no change to them.

## Order of work

Stacked pull requests on top of #276, each left open for review.

1. This RFC.
2. Contracts and the code that computes: schemas, the workspace and its routes, links, candidate groups, waves, scores, diagrams, documents. No model call.
3. The three per-repository packs: roles, prompts, runner, tables, the start and read routes, reuse of results.
4. The three cross-repository packs and the full run.
5. Publishing and tickets.
6. Evals: four cases per pack over small generic repositories. One clean; three with a planted fact, such as an outbound call that only a config file shows, a framework import in the domain layer, and a table two services write.

## Open points

- **Codex.** The Codex login runs one stage at a time on the whole machine, so a workspace on a `codex:*` engine reads repositories one by one whatever `atOnce` says.
- **Units of a large repository.** `paths` is set by hand. Splitting by the graph's communities could come later.
- **Tickets after a second run.** New steps are filed; a step that went away leaves its ticket. Closing or commenting on such tickets is not designed.
- **Links the code cannot see.** A call built from a string at run time, or a service reached through a gateway that renames paths, stays an orphan. The topology mapper may say what an orphan probably is; it may not add an edge.
- **The version of a pack's text.** The factory hashes the text a model gets, but only once a run has started. The machine needs that version before a run, to decide whether a stored result still counts. Until that is settled, a run may be started with `fresh: true` to read everything again.
- **A default for other shapes.** The default standard describes one monorepo with layer packages. A workspace of many single-service repositories needs its own standard, or a second default; none is written yet.
- **Turning the audit off.** A workspace cannot ask for documentation only. A flag could be added if that is wanted.
- **Turning a wave into cards.** Not in this RFC.
- **A schedule.** Runs start by hand.

## Appendix: the default standard

This is the text of `apps/factory/standards/default.md`. Agents read it, so it follows Simplified Technical English. Each heading is a rule that the auditor cites. `<context>` is the name of a bounded context.

```markdown
# Default standard: layers, contexts and folders

## S1. Top-level folders

- Put each deployable in `apps/`.
- Put each library in `packages/`.
- Put only infrastructure as code in `infra/`.
- Put shared build and test configuration in `tooling/`.
- Put documents in `docs/`, scripts in `scripts/` and evals in `evals/`.
- Do not put a library in `infra/` or in `tooling/`.

## S2. Layer packages

- `packages/kernel/*` holds cross-cutting code: errors, logs, authorization, encryption.
- `packages/domain` holds the business rules.
- `packages/application` holds the use cases.
- `packages/database` holds persistence.
- `packages/integration` holds the adapters for external services.
- Each deployable in `apps/` is an adapter for a transport or a user interface.

## S3. Dependency direction

- A kernel package imports only other kernel packages.
- The domain package imports only the kernel error package.
- The application package imports the domain and the kernel. It does not import persistence, an integration or a deployable.
- Only the application package imports the domain package. A deployable gets domain types through the application package.
- A deployable does not import another deployable.
- Packages do not import each other in a circle.
- The domain package does not import a framework, a database client or an HTTP client.

## S4. One name for each bounded context

- Give each bounded context one name. The name is singular and in kebab-case.
- Use the same name in each layer:
  - `packages/domain/src/<context>/`
  - `packages/application/src/<context>/`
  - `packages/database/src/<context>/`
  - `apps/<api>/<context>/`
  - `apps/<web>/src/features/<context>/`
- A context in the application package must have a folder with the same name in the domain package.
- Write each folder name under `src/` in kebab-case.
- URL paths can be plural.

## S5. Inside a domain context

- Make one folder for each aggregate.
- A context with one aggregate can keep the aggregate in the context folder.
- Put value objects in `value-objects/`.
- Put the errors, the events and the repository interface of the context in the context folder.
- A repository interface is a port. Its implementation is in the persistence package.
- Change an aggregate only through its aggregate root.
- Create an aggregate only through a factory method.
- An aggregate holds its rules. Do not put the rules of an aggregate in a use case.

## S6. Inside an application context

- Use only these folders: `commands/`, `queries/`, `dto/input/`, `dto/output/`, `mappers/`, `events/`, `services/`.
- A command changes state. A query only reads.
- Give each command and each query a name that is unique in the repository.
- A use case gets its dependencies as ports. It does not create an adapter.

## S7. Inside a persistence context

- Put the ORM entity, the repository and the persistence mapper of a context in `packages/database/src/<context>/`.
- Keep migrations in one central folder.
- A repository returns domain objects. It does not return ORM entities.

## S8. Inside an API deployable

- Use these folders for each context: `di/`, `handlers/`, `routes/`.
- A handler calls a command or a query. It holds no business rule.
- An adapter does not call another adapter directly.

## S9. Inside a web application

- `src/app/` holds routes only. A page reads its parameters and shows one screen.
- `src/features/<context>/` holds the code of one context.
- `index.ts` is the only entry of a feature. It has named exports only.
- Code outside a feature imports only the `index.ts` of that feature.
- Use only these folders in a feature: `components/`, `hooks/`, `services/`, `lib/`, `types/`, `server/`.
- `src/shared/` holds code for the full application that is not part of the design system.
- Do not make a general `components/` folder. Put UI that can be used again in the UI package.

## S10. Where tests are

- Put each test in a `__tests__/<kind>/` folder.
- Put the `__tests__/` folder in the same folder as the source file that it tests.
- Do not put a test file in the same folder as its source file.
- Do not make one `__tests__/` tree at the root of a package that copies the `src/` tree.
- `<kind>` is one of these four names:
  - `unit/`: the test is fast and does no input or output.
  - `integration/`: the test uses a real dependency, for example a database.
  - `e2e/`: the test runs one deployable from its entry to its database.
  - `live/`: the test calls a live external service.
- Make a `<kind>` folder only when it has a test.

## S11. Test file names

- Give a test file the full name of its source file, then `.test`, then the extension.
  - `Invoice.entity.ts` has the test `__tests__/unit/Invoice.entity.test.ts`.
  - `PayInvoice.command.ts` has the test `commands/__tests__/unit/PayInvoice.command.test.ts`.
  - `invoice-panel.tsx` has the test `components/__tests__/unit/invoice-panel.test.tsx`.
- You can add one word before `.test` when a source file has more than one test file. Example: `Invoice.repository.race.test.ts`.
- Use `.test.` only. Do not use `.spec.`.
- A test of the same source file in a different kind has the same file name in a different `<kind>` folder.

## S12. How tests run

- The test runner selects tests by folder, not by file name.
- Each kind has one include pattern: `**/__tests__/<kind>/**/*.test.{ts,tsx}`.
- Keep the include patterns in one shared configuration package in `tooling/`.
- Each workspace has one configuration file for each kind that it runs.
- A test that is not in `__tests__/<kind>/` does not run. Thus the check of S15 is mandatory.

## S13. Test helpers and stories

- Put setup files, mocks and fixtures in `src/testing/`.
- `src/testing/` holds no test file.
- Put stories in a `__stories__/` folder in the same folder as the component.
- A `__stories__/` folder holds `*.stories.tsx` files and `*.mdx` files only.

## S14. File names

- Each folder that other code imports has an `index.ts` file.
- Domain package:
  - `<Aggregate>.entity.ts` for an entity or an aggregate root.
  - `<Aggregate>.repository.ts` for the repository interface.
  - `value-objects/<Name>.vo.ts` for a value object.
  - `<context>.error.ts`, `<context>.event.ts` and `<context>.enum.ts` in the context folder.
- Application package:
  - `commands/<Action>.command.ts`
  - `queries/<Action>.query.ts`
  - `dto/input/<Action>.input.ts`
  - `dto/output/<Aggregate>.output.ts`
  - `mappers/<Aggregate>.mapper.ts`
  - `services/<name>.ts` in camelCase.
- Persistence package:
  - `<aggregate>.orm-entity.ts`
  - `<aggregate>.repository.ts`
  - `<aggregate>.persistence-mapper.ts`
  - These names are in kebab-case.
- API deployable:
  - `src/app.ts` is the entry.
  - `src/di/` holds `container.ts`, `tokens.ts`, `config.ts` and `types.ts`.
  - `src/handlers/<action>.handler.ts` in camelCase.
- Web application:
  - A component file and a library file are in kebab-case.
  - A hook file starts with `use-`.

## Example: one context in each layer

    packages/domain/src/invoice/
      invoice/
        Invoice.entity.ts
        Invoice.repository.ts
        value-objects/InvoiceId.vo.ts
        __tests__/unit/Invoice.entity.test.ts
      invoice.error.ts
      invoice.event.ts
      index.ts
    packages/application/src/invoice/
      commands/
        PayInvoice.command.ts
        __tests__/unit/PayInvoice.command.test.ts
        index.ts
      queries/GetInvoiceById.query.ts
      dto/input/PayInvoice.input.ts
      dto/output/Invoice.output.ts
      mappers/Invoice.mapper.ts
      index.ts
    packages/database/src/invoice/
      invoice.orm-entity.ts
      invoice.repository.ts
      invoice.persistence-mapper.ts
      __tests__/unit/invoice.repository.test.ts
      __tests__/integration/invoice.repository.test.ts
      index.ts
    apps/<api>/invoice/src/
      app.ts
      di/container.ts
      handlers/
        payInvoice.handler.ts
        __tests__/unit/payInvoice.handler.test.ts
        __tests__/e2e/payInvoice.handler.test.ts
      routes/
      testing/setup.ts
    apps/<web>/src/features/invoice/
      components/
        invoice-panel.tsx
        __tests__/unit/invoice-panel.test.tsx
      hooks/use-invoices.ts
      index.ts

## S15. Checks

- A tool in CI must check the dependency rules of S3.
- A check in CI and before each commit must fail on each of these conditions:
  - a `*.test.*` file or a `*.spec.*` file that is not in `__tests__/<kind>/`;
  - a `*.stories.*` file that is not in `__stories__/`;
  - a folder under `src/` that is not in kebab-case;
  - a context in the application package with no folder of the same name in the domain package.
- Code generators must make the layout of this standard, with the `__tests__/unit/` folder.
```

