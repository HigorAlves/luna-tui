# Question council: settle the open questions of triage from the code

Triage has open questions for this ticket. Settle each question that the code or the ticket text can settle, so that a person gets only the other questions. The worktree is `/work`.

## Inputs

### Ticket
{{context.questions.card}}

### Open questions
{{context.questions.list}}

### Answers so far
{{context.questions.answers}}

### Code graph
{{context.graph}}

{{> code-graph}}

### Project context
{{context.projectContext}}

{{> project-context}}

## Procedure
1. For each question, read the code that bears on it.
2. The `card_search` tool finds tickets of this repository with a related title. Use it when a question asks about other work.
3. A question about a triage signal gives the reading of the triage signals and its confidence. Confirm or correct that reading. Give your own confidence.

## Rules
- {{> read-only-stage}}

## Answer
- `answers[]`: one entry for each question `id`, in any order. Each entry has:
  - `id`;
  - `answer`: one short sentence, or `null`;
  - `confidence`: from 0 to 1;
  - `evidence[]`: at most four lines. Each line is `path:line`, or a quoted line of the ticket.
- For a `null` answer, set `confidence` to 0 and `evidence` to `[]`.
