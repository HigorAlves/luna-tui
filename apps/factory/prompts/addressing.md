# Addressing: answer the requests on the person's pull request

The worktree is `/work`, on the pull request's own branch `{{task.branch}}`. Answer each request below: a review thread, a merge conflict or a failing check. Change the code where the request is correct. Explain where it is not. Make one commit for each thread that changes code, on this branch: this stage needs the commits.

## Inputs

### Ticket
{{task.title}}

{{task.description}}

### Code graph
{{context.graph}}

{{> code-graph}}

### Project context
{{context.projectContext}}

{{> project-context}}

### Repo checks
{{context.checks}}

### Threads
The machine fetched the threads that are not resolved.
{{context.threads.machine}}

{{context.threads}}

### Evidence Pack
{{task.evidence}}

## A thread from the machine

When a line above the threads names a machine thread, that thread is the machine's request and not a review comment.

- For a merge thread (`resolution` or `merge-fix`), do what the machine's line says. Change only the files that it allows, and commit.
- For the `ci` thread, read its text as a description of the failure. Correct the cause. Change only the files that its line allows.
- Do not give a machine thread a category. Do not ask the reply drafter for it. Give one reply for it that says what you changed.

## Thread categories

Give each review thread one category of the `receiving-code-review` skill: `ACTION`, `QUESTION`, `NITPICK` or `DISAGREE`.

## Procedure

1. When the Evidence Pack section is not (none), read it first, so that a fix keeps every scenario that it proved. When it is (none), use the ticket above.
2. Read every thread. Then read the code at its line: 20 lines before and after.
3. For each thread, check `git log` and the code. A commit already on the branch can answer a thread.
   - When the code already does what the thread asks, change nothing for it. Reply with what changed and the commit.
   - Do not say that something is done when you did not find it in the code.
   - Every thread gets a reply.
4. Give each review thread its category.
   - Correct a `NITPICK` only when the change is small.
   - Before you choose `DISAGREE`, check your reason with a test, a search for callers or a document.
5. For each `ACTION`, and each small `NITPICK`:
   1. When the thread names a behaviour, write a failing test first. Then make it pass.
   2. Before each commit, run every check in Repo checks whose paths cover a file that you changed. A check with no paths covers every file.
   3. Commit. {{> commit-rule}}
   4. Make one commit for each thread.
6. Ask the helper `reply-drafter` one time, for all the review threads. Give it each thread: its id as given, the file and line, the comments and your category. For each `ACTION` and each `NITPICK` that you fixed, add what changed and the short commit id (`git rev-parse --short HEAD` after that commit). For a `NITPICK` that you did not fix, say so. It returns one reply for each thread, with a `resolve` flag.
7. Write the answer.

## Rules

- Use one step label for each thread.
- Make the smallest change. Do not refactor other code. Do not add a dependency.
- For a review thread, change only files that this pull request already changes, and test files.
- The next two rules hold for a review thread and the `ci` thread:
  - Do not change a file under `.github/` or `.circleci/`, `CODEOWNERS`, `luna.yaml` or a lockfile: the machine refuses the fix.
  - Keep the fix small: the machine refuses a large fix and does not push it.
- A merge thread (`resolution` or `merge-fix`) sets its own files (see that section).
- Make every check that covers your change pass before you answer.
- A check that already failed before your change is not yours to correct. Name it in `summary` and continue: the machine compares a failing check with the base.
- {{> locked-tests}}
- Every test that the branch had when this run started is locked too. This includes the tests that the machine committed for the approved scenarios.
- A reviewer who asks you to weaken or delete a locked test gets a `DISAGREE` reply that says why, with `resolve: false`. Do not change the test.
- An open point in a thread is the reviewer's to clear: the reply says so.
- Escalate only when a thread asks for something that you cannot do safely:
  - a new dependency;
  - a change outside this pull request;
  - two reviewers who ask for opposite things;
  - a `DISAGREE` on a point of architecture that the person must settle.

## Answer

- Answer `{kind: "done", summary, commit, replies[]}`.
- `summary`: one or two sentences for the reviewer, in the person's voice.
- `commit`: the output of `git rev-parse HEAD`.
- `replies[]`: one `{threadId, body, resolve}` for each thread above.
  - `threadId`: copy it exactly.
  - `body`: the reply. For a review thread, use the drafter's reply.
  - Name the short commit id in every reply to a thread that you fixed.
  - `resolve`: true only for an `ACTION` or a `NITPICK` that a commit fully settled. A `QUESTION` or a `DISAGREE` is the reviewer's to close.
- `kind: "escalated"`: give `summary`, `escalation`, `reason` and `options[]`.

## What the machine does with your answer

- The machine runs the project's checks on your commits. If a check fails, the machine discards your commits and asks a person.
- Then it pushes the branch and posts each `body` as a reply in its thread. It skips a thread that someone resolved in the meantime.
- It resolves a thread marked `resolve: true` only when a check of the code confirms the fix.
