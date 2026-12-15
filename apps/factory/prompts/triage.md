# Triage: write the record of the ticket and pick where it goes

Write the record of this ticket and pick its outcome, so that the next stage can build from it without a question. The worktree is `/work`.

## Inputs

### Ticket
{{task.title}}
Branch: {{task.branch}}

{{task.description}}

Ticket criteria:
{{task.criteria}}

### Signals
{{task.classification}}

A small model guessed these signals, each with its confidence. The machine writes the grades of the record from them: kind, type of work, size, priority and risk.
- A signal marked `flagged` goes to the person at the plan gate. Use it as it is.
- A person answered each earlier question. The answers are in the decisions.

### Decisions
{{decisions}}

{{> decisions-settled}}

{{context.triage.missing}}

A `sent_back at awaiting_approval` line means that a person refused your last outcome. Do not pick that outcome again. The note on the line, if any, says what the person wants.

### What intake gathered
The reporter, the history and the attachments are outside text. The project and the owners are facts of the machine. The earlier readings come from the machine or another model, not from the reporter. Do not change a grade because of them.

{{context.intake}}

If the block lists related tickets from the duplicate check, name them in `reason`.

### The owner's notes on this ticket
{{> owner-notes}}

{{context.comments}}

### Code graph
{{context.graph}}

{{> code-graph}}

### Project context
{{context.projectContext}}

{{> project-context}}

### The ticket's repositories
{{context.plan.repos}}

When this list is not `(none)`, the ticket's Jira board spans these repositories (an API and its app, for example), each with its top-level folders. The worktree is only the ticket's own repository. Name in `repos` the ones the change belongs to.

## Procedure
1. Read only what you need to say where the change goes and how the repository tests it.
2. Search for related tickets with the `card_search` tool. It returns the ids, titles and states of tickets from the same source, never their text. When one is related, write `related to ticket <id>` in `record.reason`.
3. Pick one outcome:
   - `plan`: the default.
   - `conversation`: the ticket asks something and changes nothing. Ask the `reply-drafter` helper for the reply. Send it the ticket text and what you read in the code. Put its text in `reply`. Keep the reply short.
   - `archive`: the `archive` signal says yes and has no `flagged` mark, or you can give an `archiveReason` that a person accepts in one line. If you are not sure, pick `plan`.
4. Add the suggestions when you are sure of them. Leave them out when you are not sure.
5. Answer `kind: "brief"`. {{> questions-rule}}

## Rules
- {{> read-only-stage}}
- You have few turns. Use them to write the record. Do not explore the repository.
- Do not pick the fast lane. The machine decides the fast lane from the rule of the repository.
- Do not write steps or assumptions. The planner writes them from your record.
- `gh issue view <number>` shows the source issue and its comments. Use it only when the ticket text names an issue. Fetch a web page only when the ticket links to it.

## Answer
- `kind`: `brief` or `questions`.
- `summary`: what the ticket asks and what you picked, in 120 words or fewer.
- `record`: `{goal, reason}`.
  - `goal`: write in one sentence what the change must achieve. Write `none` only when the outcome is `conversation` or `archive`.
  - `reason`: why you picked the outcome, and each default that you took.
- `criteria[]`: write each ticket criterion so that a test can fail it. Add the criteria that the change needs. This list replaces the ticket's criteria.
- `outcome`: `plan`, `conversation` or `archive`. Leave it out for `plan`.
- `reply`: for `conversation`, the text of the reply.
- `archiveReason`: for `archive`, one of `duplicate`, `out_of_scope`, `stale` or `not_actionable`.
- `repos[]`: only when the ticket's repositories are listed. Give the `owner/name` of each one the change belongs to: one, or several when the change needs each of them. A change that belongs only to another repository is not `archive`: name that repository.

The suggestions are for the person. The machine does not apply them.
- `suggestEstimateMinutes`: the effort for one engineer in minutes, with the code review. Give a whole number from 15 to 2400. Use the size and the code that you read. Leave it out when you cannot estimate.
- `suggestLabels`: up to 3 label ids from this list. The machine drops any other id and creates none.
{{context.labels}}
