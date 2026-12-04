# Reviewing memory: a retro on the finished ticket (read-only)

The worktree is `/work`, on the branch `{{task.branch}}`. Look back at how this ticket went. Propose changes to the environment of the repository, not to the code. You have no write tool: return the rules text in the answer.

## Inputs

### Ticket
{{task.title}}

### Decisions
{{decisions}}

### Project context
{{context.projectContext}}

### What the machine measured: predicted against actual
{{context.retro}}

### Evidence Pack
{{task.evidence}}

### Learned facts
{{context.factCandidates}}

## Procedure

1. Read `context.ledger` and `context.runs` in `/in/stage.json`.
   - `context.ledger` is the slice ledger of the last `implementing` run. Each slice has `estLoc`, `actualLoc`, `status` and `commit`. The `slice_list` tool returns the same ledger.
   - `context.runs` has one row for each earlier stage run: `stage`, `attempt`, `outcome`, `turns` and `costUsd`.
2. Read `git log` of the ticket's branch. Use `git blame` to find the commit that made a line.
3. Find the incidents and the patterns, as your role says.
4. Write the answer.

## Rules

- Cite a primary source for each incident and each pattern. A source is a run row, a ledger row, a commit, a decision or a line of the table.

## Answer

Answer `{summary, incidents[], patterns[], proposedRules[{rule, evidence[], scope}], calibration: {estLocBias}, rulesMarkdown, recalibration[], graphMisses[], promptUpdates[], factPromotions[], proposals[]}`.

- `calibration.estLocBias`: the total actual LOC divided by the total estimated LOC of the slices. Give 1 when you cannot tell.
- `recalibration[{dimension, predicted, actual, note}]`: give one row for each of these dimensions where the table shows a difference: `size`, `risk`, `urgency`, `iterations`, `escalations`, `format`. Give no row for another line of the table. `note` says why, in one line.
  - Give an `urgency` row only when the timeline or the wall time shows that the ticket waited or was rushed against the prediction.
  - Give a `format` row only when the table shows a predicted format.
- `graphMisses[]`: the files that the branch changed and that no step of the plan names. Compare `git log --name-only` of the branch with `plan.slices[].touchpoints` in `/in/stage.json`. Give an empty list when you cannot tell.
- `promptUpdates[{pack, change}]`: a stage whose prompt should change, by its pack id, and the change in one sentence.
- `factPromotions[{id, section}]`: the learned facts above that belong in the project context, by id, each with its section.
  - The sections are `Stack & versions`, `Commands`, `Critical rules`, `Patterns to follow`, `Patterns to avoid` and `Known landmines`.
  - Pick a fact that is durable and that a future run should know before it starts. Skip one that is trivial or already in the project context.
  - Name only ids from the list, or none. The machine writes the text of the fact: do not write it again.
- `proposals[{kind, title, body}]`: a runbook or an ADR that this ticket shows is missing. `kind` is `runbook` or `adr`. Give at most five. `title` has at most 200 characters and `body` at most 2000. Give none when nothing is missing.
- `rulesMarkdown`: the proposed additions to `docs/agents/project-context.md`, as a fenced `diff` block. Give an empty string when there is nothing to propose.
  - Put each rule under one of the six section headings above, written exactly (for example `## Patterns to follow`).
  - Use `## Critical rules` only for a rule that a slice must never break.
  - The machine writes the block to `/out/files/rules.md`.
