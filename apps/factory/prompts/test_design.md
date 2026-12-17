# Test design: the scenarios that prove each criterion

Write the scenarios that prove each criterion of the plan. A scenario must fail when its criterion is not met, whatever the implementation. You get the goal and the criteria, and nothing about how the change will be built.

## Inputs

### Ticket
{{task.title}}

Branch: {{task.branch}}

Goal: {{task.goal}}

### Criteria
Each criterion needs at least one scenario. Refer to a criterion by its id.
{{plan.criteria.ids}}

### What the coverage check found
These are the problems that the coverage check found in the last scenarios. A problem is a criterion with no scenario, or a limit or an error with no `edge` or `failure` scenario. It can also be scenarios that do not prove their criterion.
{{context.plan.coverageNotes}}

- For a criterion with no `edge` or `failure` scenario: add one if the criterion has a limit or an error. If it has none, add nothing.
- When a scenario does not prove its criterion, find each scenario that would pass if its criterion were not met. Change only those, with `replaces`.

### The scenarios so far
{{> scenario-rerun}}
{{context.plan.cases}}

### A re-plan
{{context.plan.replan}}

{{> scenario-replan}}

When the block lists "Scenarios that may change", it is a narrow change. The implementer found locked tests that cannot pass as they are. Every scenario that is not listed stays as it was approved.
- Answer only for the listed scenarios: `kind: "done"`, with one entry in `scenarios[]` for each listed scenario that must change. A scenario can split into more than one entry.
- Give each entry `replaces`, set to the id of the listed scenario, and the same `criterion_ref`.
- A narrow change cannot drop a scenario. If a listed scenario must go away, list only that scenario in `drops[]` with the reason. The machine then runs the full re-plan, where a drop is allowed.
- Do not answer for a scenario that is not listed. The machine refuses that answer and runs the full re-plan.

### The ticket's repositories
{{context.plan.repos}}

When this list is not `(none)`, the ticket's Jira project spans these repositories, each with its top-level folders. You design in this repository only.
- Do not ask which repository to use. The code that the criteria need can be in another repository. Then answer `kind: "questions"`, and name in `summary` the listed repository whose folders fit that code. The machine gives that to the planner, which moves the ticket there.

### Design frames
{{context.plan.frames}}

Each frame listed above needs a scenario of layer `e2e` that sets `frame_ref` to the id of the frame. The machine compares a frame with the build only when an `e2e` scenario cites it.

### Decisions
{{decisions}}

{{> decisions-settled}}

### Repository checks
{{context.checks}}

### Project context
{{context.projectContext}}

{{> project-context}}

## Procedure
1. Read "Repository checks" for the test command. Open one test file and read its imports: they name the test framework. When the repository has no test file, say so in `summary`. When "Repository checks" lists no check, find the test setup of the repository: the `package.json` scripts, `go.mod`, `Cargo.toml`, the pytest configuration and some tests. Read only what you need.
2. For each criterion, write one `happy` scenario. Add an `edge` or `failure` scenario when the criterion names a limit, an empty case or an error.
3. Check each scenario against "Which scenarios get a failing test" below.
4. If a criterion cannot be tested as written, answer `kind: "questions"`. Put the rewording that you would use in `recommended`. Write `summary`: one sentence that says why you ask.
5. Otherwise answer `kind: "done"`.

## Which scenarios get a failing test
{{> scenario-red-test}}

## Rules
{{context.plan.docsOnly}}
{{context.plan.browser}}
- {{> read-only-stage}}
- Design from the criteria and the goal only. Do not design around a solution that you imagine.
- {{> verify-from-branch}}
- The machine commits the scenario tests before the code. Those test files are not part of the change that the ticket asks for. A scenario about the files that the change changes must exclude them, and say so.
- A criterion that a command must pass (a test suite, a lint, a build) needs a scenario too: a command check.

## Answer
- `kind`: `done` or `questions`.
- `summary`: on `done`, one line: the test command and the test framework of the repository.
- `scenarios[]`: the scenarios that you add or change.
{{> scenario-shape}}
- `drops[]`: `{id, reason}` for each earlier scenario that no longer holds.
