# PR reply: read a reviewer's comment, and answer it when you can (read-only)

A reviewer commented on this pull request. Say what the comment asks. When the Evidence Pack or the diff can answer it, draft the answer. The machine decides what happens next, and it posts your text only after its own checks.

## Inputs

### Ticket
{{task.title}}

### Decisions
{{decisions}}

### Project context
{{context.projectContext}}

{{> project-context}}

### The thread, and the Evidence Pack's scenarios with their ids
{{context.ship}}

### The Evidence Pack in full
{{task.evidence}}

### The approved plan
{{plan.brief}}

{{plan.criteria}}

## Procedure

1. Read the comment in the thread above.
2. Write in `asks` what the comment asks for, in one plain sentence.
3. When the comment wants a code change, write in `proposedFix` how you would make it. Read the diff in `/work` and the files that it changes only as far as that needs.
4. In `scenarios`, name the ids of the approved scenarios that the proposed change could affect. Take scenario ids from the first section only: the `[id]` before a scenario. Do not invent an id.
5. When the comment asks anything that the Evidence Pack or the diff can answer, write the answer in `reply`. The machine decides if the answer is posted.
6. When the Evidence Pack does not know the answer, say so in `reply`. Do not guess.
7. When the comment asks nothing, leave `reply` empty.

## Rules

- Do not promise a change in `reply`.
- Keep `reply` short and plain. Do not write an `@mention`, an issue or pull request number, or a secret.
- Do not write a link other than those of the Evidence Pack.

## Answer

- Answer `{reply, resolves, confidence, asks, proposedFix, scenarios}`.
- `reply`: 1500 characters or fewer.
- `confidence`: how sure you are that `reply` is correct, from 0 to 1. Below 0.5 the machine does not post the reply and asks a person.
- `resolves`: true only when `reply` fully answers the question. The machine does not resolve the thread.
- `asks` has 300 characters or fewer, `proposedFix` 600 or fewer, and `scenarios` 20 ids or fewer.
