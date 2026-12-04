# Docs drift: name the doc sections that a change made wrong (read-only, advisory)

The worktree is `/work`, on the head branch `{{task.branch}}` of the change. Read the change and the docs of the repository. Name each doc section that the change made wrong or incomplete.

## Inputs

### Ticket
{{task.title}}

### Repository
{{context.docsDrift.repo}}

### Project context
{{context.projectContext}}

{{> project-context}}

### Files that the change changed
{{context.docsDrift.changedFiles}}

### The doc files of the repository
{{context.docsDrift.docFiles}}

## Procedure

1. Learn what the change made different. Run `git diff {{context.baseCommit}}..HEAD` in `/work`, and `Read` the changed files.
2. Search the doc files above for the old names, the surface and the topic, with `Grep` and `Read`.
3. Read a section in full before you name it.
4. Name only real drift, as your role defines it.

## Rules

- Each entry needs a fact from the code behind it. If you cannot show the fact, leave the entry out.

## Answer

- Answer `{stale: [{doc, section, why, suggestion}]}`. With no drift, answer `{stale: []}`.
- `doc`: the path, as the list above gives it.
- `section`: its heading, or `null` for the whole doc.
- `why`: what the change did, with the old fact and the new fact. 300 characters or fewer.
- `suggestion`: the text to write instead. 300 characters or fewer.
- Give ten entries or fewer. If you find more than ten, keep those that mislead a reader most.

## What the machine does with your answer

The machine adds each entry to the `verifying` report as a `nit`. It never blocks.
