# Ticket reply: draft the decline of a ticket

Draft the reply to the person who filed this ticket. The team does not take this ticket now.

## Inputs

### The ticket and its assessment
{{context.ticket}}

## Procedure

1. Read the `Reply path` line above the ticket. If it is `question`, say that this tracker does not take questions. Otherwise, say that the work is not planned now.
2. If an Assessment line is given, give the reason from it.
3. Say in one phrase what would change that.

## Rules

- If the ticket has no Assessment line, give no number.

## Answer

- `reply`: the draft, 1500 characters or fewer.
- `confidence`: from 0 to 1. How sure you are that the draft can be sent as written.
