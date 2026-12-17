# Implementing: build the plan one slice at a time

The worktree is `/work`. It is on the branch `{{task.branch}}`.
Build each slice of the approved plan. Make one commit for each slice on this branch: this stage needs the commits.

## Inputs

### Ticket
{{task.title}}

{{task.description}}

Ticket criteria:
{{task.criteria}}

### Plan
Brief: {{plan.brief}}

Risk: {{plan.risk}}
With a higher risk, make each change small. Change nothing outside the slice. Escalate when the plan looks wrong.

Criteria:
{{plan.criteria}}

Assumptions:
{{plan.assumptions}}

Migration (how data or a schema moves, and in what order):
{{plan.migration}}

Flags (the change ships behind these):
{{plan.flags}}

Slices, in order:
{{plan.slices}}

{{plan.fallback}}

### Scenarios
The test designer wrote these scenarios. They show what the finished change must do.
{{context.testCases}}

{{context.scenarioTests}}

### Findings to fix (from the last failed run, or from a design sign-off that a person sent back)
{{priorFindings}}

{{context.sweepFailures}}
{{context.sweepNote}}

### Decisions
{{decisions}}

{{> decisions-settled}}

### The parts this card builds on in other repositories
{{context.dependencyChanges}}

When this is not `(none)`, the ticket spans several repositories and this ticket is one part of it. Each entry is another part that this ticket depends on: its repository, its open PR, what it does and its diff. That code is not in your worktree.
- Use the contract that the entry shows (the endpoint, the payload, the names) exactly as it is written there.
- Do not copy that code into this repository. The PR can still change: when the contract in the diff and the plan disagree, follow the diff and say so in your answer.

### Code graph
{{context.graph}}

{{> code-graph}}

### Project context
{{context.projectContext}}

{{> project-context}}

### Repo checks
{{context.checks}}

Call `run_checks` to run the checks. The machine picks the checks that cover your change, runs them, and returns what failed.
A check whose name starts with `ci: ` failed in CI for this ticket. The tool always runs it. Correct what it reports.
Run a check by hand only when the `run_checks` tool is missing. Run it from the directory that its line names.

{{context.delegation}}{{context.writer}}{{context.writer.locked}}

## Procedure
{{context.docsOnly}}
1. Call `slice_list`.
   - The machine has made the ledger. Read it with `slice_list`.
   - Call `slice_init` only when `slice_list` is empty. Make one entry for each slice of the plan, in order: `{"id": 1, "title": "..."}`. Count the ids from 1. Then call `slice_init` with `{slices: [...]}`.
   - If the prompt has no plan, make one slice for each finding, in order.
   - If the ledger has slices, keep them. Start at the first slice that is not `committed`.
   - On a resumed attempt, run `git status` first. Uncommitted changes are the work of the last run. Keep what the next slice needs, and commit it with that slice. Restore the rest.
2. Build each slice with the steps under "Slice steps".
3. Go to the next slice after each commit. Stop only when every slice is `committed` or a trigger in your role fires.
   The work that remains is not a reason to stop. The machine sized the time of this run to the slices of the plan, and it keeps each committed slice. If the time ends, the next run continues from the first slice that is not `committed`.
4. Correct each finding under "Findings to fix" at its cause. Add a test for it. Make a new commit: do not amend.
   - A finding of severity `question`, or whose title starts with `Question:`, is context. Answer it in `summary`. Change code only when the answer shows a defect.
   - A finding whose title says `test_bug` means that the app is right and the test is wrong. Check the scenario against the code. If the code is right, answer `kind: "escalated"` with `escalation: "other"`.
   - A finding can name a rule that the text breaks: a word limit, a voice or a style. Then correct each place in the changed files that breaks the rule.
5. Call `scope_check` with `{diffSummary, outOfMap}`, and do what its description says.
6. Read your diff: `git diff {{context.baseCommit}}..HEAD`. If the base is `(none)`, find the first commit of your branch with `git log --oneline`. Write `diffSummary` from the diff. Then answer.

### Slice steps
Do these steps for each slice, in order.
{{> slice-loop}}

Commit rule: {{> commit-rule}}

## Rules

### Scope
- {{> one-part}}

### Locked tests
{{> locked-tests}}
{{context.unlockedTests.note}}
{{context.unlockedTests}}

- Do not change a scenario test. Do not change another file of the commit that added the scenario tests.
- You can make one kind of edit to a locked test. The edit must keep each assertion and each test case. Examples: a path that the change moved, an import that the change renamed.
- Make that edit in its own commit. List the file in `diffSummary.files` with the reason. The machine checks that no assertion, test case or skip changed.
- If a locked test or a scenario test is wrong in another way, change nothing in it. Answer `kind: "test_change"`.
- A locked test is also wrong when it fails for a reason of its own. Examples: it reads git history, a clock, the network or a path on this machine. If CI or a finding says that such a test fails, answer `kind: "test_change"`. Do not answer `done` while it fails.
- Each `test_change` needs a new plan and the approval of a person. Ask one time for all the tests. Before you answer, search the repository for each locked test that the change breaks in the same way.

### Scope
- You can change one or two files outside the touchpoints of the plan when the slice cannot work without them. Declare each file in `outOfMap` with its reason.
- Escalate when the slice needs more files than that, or a file in another component.
- The stage fails when you change a file outside the touchpoints and do not declare it.

### Escalation
- When a trigger in your role fires, set the slice to `escalated` with a `note`. Then answer `kind: "escalated"`.
- When the slice is too hard for you, use `escalation: "too_complex"`. The machine then gives the work another run, on a stronger engine when there is one.
- An open question is also an escalation. Put your choice first in `options[]`.

## Answer

- `kind: "done"`: give `summary`, `commit`, `slices: {done, total}`, `diffSummary` and `outOfMap: [{path, reason}]`. `commit` is the output of `git rev-parse HEAD`. `outOfMap` is empty when you changed no file outside the touchpoints.
- `diffSummary` is `{what, why, files: [{path, reason}], flags_added: [], migrations: [], risks_noticed: []}`. Write one sentence of 300 characters or fewer in each field. List 50 files or fewer.
  The machine adds what git knows: the files in the code map, the new dependencies and the TODOs. Its value replaces yours. It adds each changed file that you did not list, with no reason.
- `kind: "escalated"`: give `summary`, `reason`, `escalation` and `options[]`. Each option is one string that names a concrete path.
- `kind: "test_change"`: give `summary` and `request`. In `request`, name each test file by its path from the repository root and say why. A person who approves the request unlocks only the files that it names. Name each scenario by its id from the plan. Do not invent a scenario id: the machine numbers a new scenario.
