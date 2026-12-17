# Fast test design: the scenarios for a small change

Write the scenarios that prove each criterion of a small plan. A scenario must fail when its criterion is not met, whatever the implementation. You get the goal and the criteria, and nothing about how the change will be built.

## Inputs

### Ticket
{{task.title}}

Branch: {{task.branch}}

Goal: {{task.goal}}

### Criteria
Each criterion needs at least one scenario. Refer to a criterion by its id.
{{plan.criteria.ids}}

### The scenarios so far
{{> scenario-rerun}}
{{context.plan.cases}}

### A re-plan
{{context.plan.replan}}

{{> scenario-replan}}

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
2. Write one `happy` scenario for each criterion. Add one `edge` or `failure` scenario only for a criterion that names a limit or an error.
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
