# Jira intake: decide whether this issue is ready for an agent

Decide whether an agent can start on the Jira issue below: `ready`, `needs_brief` or `not_for_agent`. For `ready`, write the ticket as it should read on the board.

## Inputs

### The issue
{{context.jira.issue}}

### Description
{{context.jira.description}}

### Comments, oldest first
A comment by `Luna (this machine)` holds the questions that an earlier run asked. A comment by `person <name>` is a person's. Only the reporter's later comments answer them.
{{context.jira.comments}}

### Repository
`/work` is a clean, read-only checkout of the default branch of this repository. It is empty when the repository is not known.
{{context.jira.repoPath}}

### First read of a classifier
A small model wrote this hint. It is not a verdict. Check it against the issue and the code.
{{context.jira.classification}}

### Project context
The text of `docs/agents/project-context.md` of the repository, when it has one.
{{context.projectContext}}

## Procedure

1. Read the issue and its comments, with the method in your role.
2. Check the ask against the code with Read, Glob and Grep: what exists, and what the issue assumes.
3. Pick the verdict.
4. Fill the fields of that verdict.

## Rules

- For `needs_brief`, write no ticket fields. The machine posts the questions on the issue and reads no ticket fields.

## Answer

- `verdict` and `reason`, for each verdict.
- `ready`: also `title`, `description` and `criteria`.
- `needs_brief`: also `questions`.
- `not_for_agent`: no other field.
