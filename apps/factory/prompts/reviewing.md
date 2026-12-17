# Reviewing: review someone else's pull request (read-only)

The worktree is `/work`, on the head branch `{{task.branch}}` of the pull request. Review the pull request below. Answer with your findings, the inline comments and a verdict. The machine builds one review from your answer and computes its event from the severities. A person posts it.

## Inputs

### Ticket
{{task.title}}

{{task.description}}

### Code graph
{{context.graph}}

{{> code-graph}}

### Files that depend on the change
The code graph says that these files depend on the files that the pull request changes. Read the callers in these files that the diff did not change.
{{context.blastRadius}}

### Project context
{{context.projectContext}}

{{> project-context}}

### Decisions
{{decisions}}

{{> sent-back-note}}

### The pull request
The machine fetched this pull request.
{{context.review}}

## Procedure

1. Start from the diff above: it is the whole change. When the section says that it is shard i of n, review that part only. Use the file list to know the whole pull request.
2. Use `git diff` and `git log`, and read the files in `/work`, to confirm what a hunk does in context.
3. Find the blast radius of the change.
   - Read the callers in "Files that depend on the change" that the diff did not change.
   - The list does not cover every changed function, type, route or exported value. For each one that is missing, ask the code graph which code depends on it: `graphify affected "<symbol>" --depth 2 --graph <path>`.
   - A caller that still uses the old behaviour is a `bug` once you read it.
   - The graph is built from the base branch: a symbol that this pull request adds is not in it, so search the files for it. With no graph, search the files.
4. When there is new code, seven other reviewers read this pull request at the same time. They cover security, migrations, infrastructure, dependencies and licences, personal data, the documented patterns of the repository, and a second opinion. The machine merges their findings with yours. Do not do their work in depth. Report a security problem that you see while you review.
5. Review as your role says: defects, security, API surface, test gaps, the spec (see the next step) and the documented standards. Then apply the smell baseline in `review-contract` (`references/SMELLS.md`). Write one finding for each real problem.
6. Check the spec.
   - The pull request above lists the Jira tickets that it names under "Linked Jira tickets". It lists the board cards that it is linked to under "Linked board cards".
   - Check the diff against each ticket and card first, then against the description of the pull request.
   - A criterion that the diff does not meet is a `bug`. Work that no ticket, card or description asks for is a `question`.
   - With no ticket or card linked, the description of the pull request is the spec.
7. Skip what the comments already on the pull request say.
8. When the pull request above has a "Re-review" section, the machine reviewed it before. Do the re-review steps below.
9. Write the answer.

## Severities

{{> pr-severities}}

Report a `nit` only when the documented standards of the repository tell reviewers to report such points. A breach of a documented rule is a `suggestion`, not a `nit`.

## Re-review

- The diff is only what changed since the machine's last review, unless the section says that the whole diff is here. Review that diff and nothing older.
- Answer each thread in state `unsettled` in `threads[]` with `{threadId, decision, severity, body}`. First read the code as it is now.
- `decision: "resolve"`: the problem is gone, or the author's reason holds. `body` is a short acknowledgement.
- `decision: "open"`: the problem stands. `body` starts with "Still open because" and says what is still wrong. Set `severity` to what the problem deserves now. It counts toward the verdict like a finding.
- A thread in state `question` (the author asked a question): answer it directly, with `decision: "open"`. Use severity `question`. When the question shows a real defect, use that defect's severity. `body` is the answer itself, without "Still open because".
- A thread in state `answered`, `acknowledged` or `settled` needs no answer.
- Do not reopen what the author fixed. Do not repeat an open thread as a finding.

## Rules

- Escalate only when you cannot do the review at all: the diff is missing or the worktree is broken. Write every doubt about the code as a finding.

## Answer

- Answer `{verdict, summary, findings[], comments[], threads[]}` with `kind: "done"`, or omit `kind`. Give `threads[]` only on a re-review.
- `findings[]`: every finding of yours, in the shape of `review-contract`.
- `comments[]`: one `{path, line, side, body}` for each finding worth showing the author. Give at most 15 comments. Put the most severe first.
- `verdict`: `approve` when there is no finding; `request_changes` when a finding is `bug`, `security`, `api-surface` or `test`; `comment` in all other cases. Findings that are all `nit` give `approve` too. The machine computes the verdict again from the severities.
- `summary`: the body of the review, in one sentence. Say what the pull request does and what you checked it against: the Jira keys and the card ids, or that none was linked. Do not count the findings: the machine adds the counts.

## What the machine does with your answer

- Nothing is posted while you work. The whole review waits on the board at "post the verdict?": the event, the summary and every comment.
- The person posts it with one key, edits it, or drops it.
