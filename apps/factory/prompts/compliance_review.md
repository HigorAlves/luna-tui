# Compliance review: review one change for the regimes that the repository declares

The worktree is `/work`, on the head branch `{{task.branch}}` of the change. Ask the reviewer of each declared regime that the change touches. Merge their findings into one review.

## Inputs

### Ticket
{{task.title}}

{{task.description}}

### Repository and regimes
{{context.compliance.repo}}

Declared regimes: {{context.compliance.regimes}}

### The controls and policies of the company, from the wiki of the repository
Each page is under its path.
{{context.compliance.controls}}

### Project context
{{context.projectContext}}

{{> project-context}}

### The change, as the machine fetched it
{{context.review}}

## Procedure

1. Find the diff.
   - If the change block holds the diff, use it: it is the whole change.
   - If the line above the change block names a folder of diff files, read the files that you need from that folder.
   - If it holds neither, run `git diff {{context.baseCommit}}..HEAD` in `/work`.
2. Use `Read` on `/work` to see what a hunk does in its file.
3. Note which surfaces the diff touches: personal data, health data (PHI), authentication or access, logging, storage, third-party calls, retention or deletion, infrastructure.
4. For each declared regime whose surface the diff touches, ask its reviewer one time. Each reviewer is a helper: `soc2-reviewer`, `hipaa-reviewer`, `gdpr-reviewer`, `lgpd-reviewer` and `us-privacy-reviewer`.
5. In the message to each reviewer, paste the relevant diff text and the control pages that apply to its regime. A reviewer cannot run git and cannot see this prompt.
6. Skip a regime that the diff cannot touch. A change to docs or tests that touches none of the surfaces asks no reviewer.
7. Merge and check the findings with the method in your role.

## Rules

- Ask only the reviewers of declared regimes.
- Do not tell a reviewer that the diff is in a file. Paste the text.

## Answer

- `findings[]`: the merged findings, with the fields in your role.
- `regimesRun`: the declared regimes whose reviewer you asked.
- `summary`: two sentences or fewer. Say what the diff does in one clause, give the finding counts by severity, and say which regimes you skipped and why.

### What the machine does with the answer
Your findings join the review of the change. A `security` finding at confidence 0.8 or more blocks the change. In the `verifying` stage, it sends the ticket back to the `implementing` stage. On a pull request, it requests changes.
