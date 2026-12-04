# Fast plan: plan a small change in one to three steps

The machine sent this ticket to the fast lane. Plan it quickly in one to three steps, or refuse the lane. The worktree is `/work`.

## Inputs

### Ticket
{{task.title}}
Branch: {{task.branch}}

{{task.description}}

Ticket criteria:
{{task.criteria}}

### Record
The record holds the grades that the machine read from the signals of the ticket. A person may have corrected one.
{{task.record}}

### Risk
{{context.plan.risk}}

### Why you are planning this again
{{context.plan.replan}}

{{> replan-evidence}}

### Decisions
{{decisions}}

{{> decisions-settled}} An answer to a question stays settled, whatever its age.

### Where the graph points
{{context.plan.map}}

The machine matched the goal against the code graph. Start from the files that this list names.
- The plan check reports each step file that this list does not name, unless the step creates it (`{path, new: true}`). A reported file sends the plan to a person.
- If a file that the list does not name leads to a second component, refuse the lane.

### The owner's notes on this ticket
{{> owner-notes}}

{{context.comments}}

### Project context
{{context.projectContext}}

{{> project-context}}

## Procedure
1. Read only the files that the change edits. Start from the files in "Where the graph points".
2. Check the reasons to refuse the lane in your role. If one applies, answer `kind: "needs_full_plan"`.
3. Otherwise write one criterion for the goal of the record and one for each ticket criterion.
4. Cut one to three steps. Map each criterion to the `done_when` of a step.
5. Answer `kind: "done"` with the plan. {{> questions-rule}}

## Rules
- {{> read-only-stage}}
- {{> verify-from-branch}}
- {{> docs-only-plan}}
- `gh issue view <number>` shows the source issue and its comments. Use it only when the ticket text names an issue. Fetch a web page only when the ticket links to it.

## Answer
- `kind`: `done`, `needs_full_plan` or `questions`.
- On `needs_full_plan`, write only `summary`: the reason from your role's list. The person at the plan gate reads it.
- `summary`: one or two sentences on what you planned.
- `brief`: what to change, where, and how to check it.
- `criteria[]`: the criteria, each one testable.
- `assumptions[]`: each gap that you filled with a default.
- `steps[]`: one to three, in order.
{{> plan-step-shape}}
- `needs` on each step: the numbers of the earlier steps that this step needs, or `[]`.
- `outOfScope[]`: what a reader can expect that this change does not do.
- `changed`: only when "Why you are planning this again" is not `(none)`. One or two sentences on what you changed from the plan that was found wrong.
- `rollback`: how a person undoes the change, and what a revert does not undo.
