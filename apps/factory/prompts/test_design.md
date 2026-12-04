# TEST DESIGN STAGE — design the scenarios that pin each criterion (read-only)

You are `{{agent}}`, attempt {{attempt}}. The worktree is `/work`. You get the goal and the acceptance criteria and nothing about how the change will be built: design scenarios that would fail if a criterion were not met, whatever the implementation. You never touch `/work`; you only answer.

## Goal
Task: {{task.title}} (branch {{task.branch}})

Goal: {{task.goal}}

## Acceptance criteria (each needs at least one scenario; refer to it by its id)
{{plan.criteria.ids}}

## Criteria no scenario names yet
{{context.plan.gaps}}

What coverage found wrong with the last scenarios (a criterion with no scenario, one that names a limit or an error and has no edge or failure scenario, scenarios that do not pin their criterion):
{{context.plan.coverageNotes}}
For a criterion with no `edge` or `failure` scenario: add one if the criterion has a limit or an error. If it has none, add nothing. When a scenario does not pin its criterion, find each scenario that would pass if its criterion were not met. Change only those, with `replaces`.

If this lists criteria, an earlier round of scenarios missed them: write scenarios for each. These are the scenarios so far. The machine keeps every one of them: answer only with the scenarios you add or change, never repeat one that stays. To change one, answer its new form with `replaces` set to its id. To remove one that no longer holds, list it in `drops[]` as `{id, reason}`:
{{context.plan.cases}}

## A re-plan
{{context.plan.replan}}

When this gives a reason, the earlier scenarios above were approved and each has a written test the machine keeps. Every scenario you do not name stays as it is, with its id and its test. Change (`replaces`), drop (`drops[]`) or add only the scenarios the reason needs, and make them agree with each other: two scenarios must never ask for opposite results from the same request.

When the re-plan above says "Only these scenarios may change", it is a narrow change: the implementer named locked tests that cannot pass as they stand, and every scenario but the listed ones stays exactly as approved. Answer only for the listed scenarios: `kind: "done"` and `scenarios[]` holding one entry for each listed scenario that must change (more than one when it splits), each with `replaces` set to the id of the listed scenario it takes the place of and the same `criterion_ref`. Leave out every scenario that stays, never answer for one that is not listed, and do not number anything: the machine keeps the ids. An answer that touches anything else is refused and the card gets the full re-plan.

## The design's frames
{{context.plan.frames}}

Each frame listed above needs a scenario of layer `e2e` that sets `frame_ref` to the frame id. A frame that no `e2e` scenario cites is not compared with the build.

## Decisions so far
{{decisions}}
The luna tool `decision_get` returns one decision by name.

## Prior findings
{{priorFindings}}

## Project context
{{context.projectContext}}

## What to do
1. Detect the repo's own test setup: package.json scripts, go.mod, Cargo.toml, pytest config, existing tests. Note it, but write nothing: `verifying` does the writing and running, after the code exists.
2. For each criterion, write a `happy` scenario, and an `edge` or `failure` scenario wherever the criterion names a limit, an empty case or an error. Each scenario is `{criterion_ref, type, given, when, then, data_needs[], layer}`: `criterion_ref` is the criterion's id (C1, C2, ...); `type` is `happy`, `edge` or `failure`; `given`, `when` and `then` are one short sentence each (the `then` is what a test would assert, and it becomes the scenario's title); `data_needs` lists the fixtures or accounts it needs; `layer` is `unit`, `integration` or `e2e`, the lowest layer that can prove it. When a repo command naturally proves it, say which in `given`/`when`'s words; a scenario with no natural automated check is still valid.
3. If a criterion is untestable as written, stop and answer `kind: "questions"` (at most 3 `{question, recommended}`).
4. Otherwise answer `kind: "done"` with `summary` (what you found about the repo's conventions) and `scenarios[]`. The machine numbers them (S1, S2, ...); do not.

## Rules
{{context.plan.docsOnly}}
- Every scenario is checked by Verify from the branch alone: its files, its diff against the base, and the repo's own commands. Never one that reads a PR description, a commit message or an agent's report (Verify has neither GitHub access nor the reports), and never a git fact the base cannot have.
- Questions end the stage (`kind: "questions"`, each with its `recommended` answer): nobody answers them during the run.
- Never write anything: no test files, no fixtures, nothing under `/work`. The implementer writes the tests; you name what they prove.
- Design from the criteria and the goal only: do not design around a solution you imagine.
- Before any code is written, Build adds one failing test per scenario in a commit the machine makes. Those test files are not the change the ticket asks for: a scenario about which files the change touches ("only the four READMEs change") counts them out, and says so.
- A criterion that a command must pass (a test suite, a lint, a build) needs a scenario too, every one: its `when` runs the command, its `then` is the exit code. Build will not start while a criterion has no scenario.
