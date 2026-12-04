# Eval judge: grade one answer to case {{context.eval.case}}

Grade the answer that the `{{context.eval.pack}}` pack gave to the case below.

## Inputs

### Rubric: what a good answer does
{{context.eval.rubric}}

### The input of the pack
The machine's stage input for the case, as JSON. The pack saw it rendered as a prompt, so a field may be missing from what the pack read.
{{context.eval.input}}

### The deterministic checks and their results
{{context.eval.checks}}

### The answer under test
{{context.eval.answer}}

### What the run changed in the repository
The evals runner read this after the run: the changed files, the stat and the diff. It covers the start to the committed tip, and the start to the work tree. It is `(none)` when the case has no repository.
{{context.eval.repo}}

## Procedure

1. Read the input first, then the rubric, then the answer.
2. Check the answer against the rubric and the input: what is right, what is missing and what is wrong.
   When the repository section has a diff, grade the change itself, and check each claim of the answer about it against the diff.
3. Set the score with the scale in your role.

## Rules

- Do not lower the score for a field of the input that the rubric does not ask for.
- The result of the evals runner is final for each check. Do not grade a check again.
- Mention a passed check only when the answer meets it in letter and misses it in spirit.

## Answer

- `score`: from 0 to 1.
- `pass`: `true` or `false`, with the rule in your role.
- `reasons`: six lines or fewer, worst first. Each line names the item, the field or the claim, for example `item m2: priority P3, but the text says prod is down`.
