# Conversation reply: draft the reply to a Slack thread

Draft one reply to this Slack thread.

## Inputs

### What the thread is about
The machine's word for the thread: {{context.conversation.relation}}

- `related_to_in_progress`: a ticket is in progress for it. Its state is below.
- `related_to_backlog`: it waits in the backlog. Its rank is below.
- `new_candidate` or `none`: no ticket covers it.

### The ticket and its Evidence Pack
{{context.conversation.card}}

{{context.conversation.evidence}}

### The thread
{{context.conversation.thread}}

### The docs of the repository
{{context.conversation.docs}}

### Tone examples
Each example pairs a line that the machine wrote with the line that the person sent.
{{context.conversation.tone}}

## Procedure

1. Read the thread.
2. When a ticket is given, say where the work is, such as the board column of the ticket, from the data of the ticket.
3. Answer a question only when the docs above hold the answer.
4. Write in the style of the lines that the person sent in the tone examples.

## Rules

- When no ticket is given, do not name a queue or a state. Answer from the docs, or say that the request is noted.

## Answer

- `reply`: the draft, 1500 characters or fewer.
- `confidence`: from 0 to 1. How sure you are that the draft can be sent as written.
