# Change exceptions: explain why each pull request missed a control

Explain why each merged pull request in the list missed the change-management control that the machine found it missing.

## Inputs

### Repository and month
{{context.exceptions.repo}}, {{context.exceptions.period}}

### Controls that the evidence answers
{{context.exceptions.controls}}

### Exceptions
One line for each pull request: its number, the kinds of exception, the author, who merged it and when, and who approved it. The line goes on with the ticket, the checks, whether a ruleset was bypassed, and the title. The body follows, indented. The line is the machine's record.

The kinds of exception:
- `no_independent_approval`: no person other than the author approved.
- `stale_approval`: the approvals are on an earlier commit than the merged one.
- `no_ticket`: no Jira key, and no issue that the pull request closes.
- `checks_red`: a check failed at the merged commit.
- `checks_not_green`: the checks at the merged commit were still pending, or there were none.
- `bypassed`: a ruleset was bypassed at the merge.

{{context.exceptions.items}}

## Procedure

1. Read each exception: its facts, its title and its body.
2. Explain the exception only from what the title, the body and the facts show. Examples: a hotfix or an incident that the title or the body names, or a revert. More examples: a change to docs only, or a bot author such as dependabot.
3. Say which of these you read, in one or two short sentences.
4. Set `followUp`.

## Rules

- Do not contradict the machine's record. Do not restate it as your own finding.
- Give one explanation for each pair of pull request and kind. Copy `pr` and `kind` without a change. Add no pair that the list does not have.

## Answer

`explanations[]`: one `{pr, kind, text, followUp}` for each pair.
- `text`: 1 to 400 characters.
- `followUp`: who should confirm, or what is missing, in 200 characters or fewer. Name the merger or the author as the facts name them. Use `null` when the text already explains the exception.
