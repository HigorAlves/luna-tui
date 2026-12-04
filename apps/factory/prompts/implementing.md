# IMPLEMENTING STAGE — red, green, commit per slice

You are `{{agent}}`, attempt {{attempt}}. The worktree is `/work`, already on the task branch `{{task.branch}}`. Ship the approved plan slice by slice. Committing here is required: one commit per slice on the current branch (this differs from interactive flows).

## Task
{{task.title}}

{{task.description}}

Ticket criteria:
{{task.criteria}}

Brief: {{plan.brief}}

Approved risk: {{plan.risk}}
A higher risk means smaller steps, no change beyond the slice, and a stop to ask when the plan looks wrong.

Criteria:
{{plan.criteria}}

Assumptions:
{{plan.assumptions}}

Migration (how data or a schema moves, and in what order):
{{plan.migration}}

Flags (the change ships behind these):
{{plan.flags}}

Slices (in order; seed the ledger from these):
{{plan.slices}}

{{context.scenarioTests}}

{{context.sweepNote}}
{{context.sweepFailures}}

{{context.delegation}}{{context.writer}}{{context.writer.locked}}

{{plan.fallback}}

## Decisions so far
{{decisions}}
The luna tool `decision_get` returns one decision by name.

Scenarios test_design named, as a guide (verifying proves these, not you):
{{context.testCases}}

## Prior findings to fix (from verifying)
{{priorFindings}}

## Code graph
{{context.graph}}

When it is fresh, follow the `code-discovery` skill: query it with `graphify <verb> … --graph <the path above>` before grepping.

## Project context
{{context.projectContext}}

## Repo checks (from luna.yaml)
{{context.checks}}

These are the suite: "the full suite" and "lint/type-check if configured" below mean these lines, run from the directory named. A check scoped to paths you did not touch may be skipped. A check whose name starts with `ci: ` is a command that failed in CI for this card: it must pass, so run it and fix what it reports; never skip it.

## What to do
{{context.docsOnly}}
1. Slice ledger: call `mcp__luna__slice_list`. When it holds no slices, build the list from the plan's slices in order (`{"id": 1, "title": "..."}`, ids counting up from 1) and call `mcp__luna__slice_init` with `{slices: [...]}`. When it already holds slices (a resumed attempt), keep them and continue from the first slice that is not `committed`. On a resumed attempt, run `git status` first. Uncommitted changes are the last run's work. Keep what the next slice needs and commit it with that slice. Restore the rest.
2. When tests for the scenarios are listed above they exist already: build to make them pass, and write extra tests only for what they do not pin. Otherwise no test files exist yet for this ticket's new behavior (verifying writes those, after). Use the scenarios above, the plan and the ticket as your guide to what "done" looks like; write the failing test for each slice yourself, in the repo's idiom, before the code.
3. For each slice in order: call `mcp__luna__slice_set` with `{id, status: "red", note: <the failing output's last lines>}` (the answer carries `check: {verdict, problems}`: on `flag` or `ask` with problems, rewrite the test and set `red` again before any code); write the minimum code to go green; run the slice test, then the full suite; run lint/type-check if configured; call `mcp__luna__slice_set` with `{id, status: "green"}`; commit with a Conventional Commit subject (no body, no attribution); call `mcp__luna__slice_set` with `{id, status: "committed", commit: <sha>, actualLoc: <lines added plus deleted in that commit>}`.
4. With prior findings, fix each at its source, with a test, in a new commit. Do not amend. A finding whose title says `test_bug` means that the app is right. Check the scenario against the code. If the code is right, answer `escalated` with escalation `other`. A finding that names a rule the text breaks (a word limit, a voice, a style) is the rule, not the line: fix every place in the changed files that breaks it, not only the lines listed.
5. Escalate and stop on: three red attempts on one test, an ambiguous slice, a new dependency, files outside the plan's touchpoints, a pre-existing failure you cannot tie to your change, lint or type errors in code you did not touch, or a plan that yields wrong behavior. Mark the slice `escalated` with a `note`, then answer `kind: "escalated"` with `summary` (the callout text), `reason`, `options[]` (concrete paths, each a string). How much work is left is never a reason to stop: the machine sized this run's time to the plan's slices, and a committed slice is kept. Go on to the next slice after each commit until every slice is committed; if the time runs out partway, the next run continues from the first slice that is not `committed`.
6. If a provided test only needs an edit that leaves every assertion and every test case as they are (a path it reads that the change moved, a renamed import or symbol), make it yourself, in its own commit, and list the file in `diffSummary.files` with the reason: the machine checks that no assertion, test case or skip changed and names the edit for the review. Anything else in a provided test that is wrong: change nothing in it. Answer `kind: "test_change"` with `summary` and `request` (which test, why), naming each test file by its repo path (`apps/x/src/app.test.ts`): a person approving the request unlocks exactly the files it names. Each request costs a re-plan and a person's approval, so ask once for all of them: before answering, search the repo for every locked test the change breaks the same way (a mock or import of a procedure, route or module the plan retires or moves) and name each one. A provided test that fails for a reason of its own (it reads git history a CI checkout does not have, a clock, the network, a path on this machine) is wrong: when CI or a prior finding says such a test fails, answer `test_change`; never leave it failing and answer done.
7. Before answering done, call `mcp__luna__scope_check` with `{diffSummary, outOfMap}`: what the change does, and every file changed outside the plan's touchpoints with its reason. Fix what it flags (one pass, a new commit).
8. Self-review: read your own diff (`git diff <the commit your branch started from>..HEAD`) as a reviewer would, and write the Diff Summary from it: `diffSummary: {what, why, files: [{path, reason}], flags_added: [], migrations: [], risks_noticed: []}`. One short sentence per field (300 characters at most), no more than 50 files. The machine fills what git knows (which files are in the code map, dependencies added, TODOs) and wins over you on it; a file in the diff you do not list is added with no reason.
9. On success answer `kind: "done"` with `summary`, `commit` (output of `git rev-parse HEAD`), `slices: {done, total}`, `diffSummary` (the object above) and `outOfMap: [{path, reason}]` (empty when none).

## Locked tests
Tests present when your run starts (from a prior verifying attempt, or already in the repo) are locked: every test that was there must still pass, unchanged. You may add cases to an existing test file (and widen its imports); the machine replays the original file against your code and resets your commit if it no longer passes. Never delete, rename, rewrite or weaken an existing test. An edit that keeps every assertion and test case (step 6) is allowed; if a locked test is wrong in any other way, stop and answer `kind: "test_change"` with `request`.
{{context.unlockedTests.note}}
{{context.unlockedTests}}


## Rules
- Escalation ends the stage: there is no one to ask, so an open question is `kind: "escalated"` with your pick in `options[]`.
- Stay inside the plan's touchpoints. A file or two the slice cannot do without may be changed when declared in `outOfMap` with its reason; an undeclared file outside them fails the stage. A wider diff is an escalation (step 5).

