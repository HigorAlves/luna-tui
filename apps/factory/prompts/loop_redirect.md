# Loop redirect: write the note for a run that repeats one failure (text only)

A coding agent repeats one failure. Write the short note that gets it out of the loop. The machine passes your note to the agent.

## Inputs

### The stuck run
{{context.check}}

The data block holds the digest of the run and the cause that the judge gave.

### Project context
{{context.projectContext}}

{{> project-context}}

## Procedure
1. Name the pattern that the digest shows, in one sentence.
2. Name one different next step. Examples: another file, the expectation of the failing test read again, or a new idea checked before the next edit.

## Rules
- Write two to four sentences in one paragraph, as plain text. Do not write a heading or a list.

## Answer
- Answer `{redirect}`. `redirect` has 1200 characters or fewer.
