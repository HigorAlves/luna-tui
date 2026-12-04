# UI design: build one UI slice from its design spec

This is run {{context.helper.attempt}} of this slice. The worktree `/work` is your own. It is on your own branch, at the head of the implementer `{{context.helper.base}}`.
Build the one slice below and commit it on this branch, not on the branch of the ticket.

## Inputs

### Ticket
{{task.title}}

{{task.description}}

### Your slice
{{context.helper.slice}}

### The message of the implementer
{{context.helper.message}}

### Files
{{context.helper.locks}}

The first list is yours. The second list is the implementer's.

### Files that conflicted
{{context.helper.conflict}}

When this list is not empty, your earlier commits conflicted with the implementer's. This section has files only when the machine runs you again after a conflict.

### The design spec
{{context.plan.designSpec}}

### The design reference
{{context.design.refs}}

### Scenarios
{{context.testCases}}

{{context.scenarioTests}}

### Repo checks
{{context.checks}}

Run each check from the directory that its line names. Run the checks in this list whose paths cover a file that you changed.

### Code graph
{{context.graph}}

{{> code-graph}}

### Project context
{{context.projectContext}}

{{> project-context}}

## Procedure
1. If files conflicted, read what the implementer changed in these files. Then build the slice again on this head.
2. Build the slice with the steps under "Slice steps".
   - Use the tokens and the components of the spec before a new value.
   - Build each state that the spec lists for the frames of the slice.
   - Use the accessibility notes of the spec as part of the acceptance of the slice.
3. Read a frame with `get_design_context` or `get_screenshot` only when the spec does not tell you enough. Use the `figma_*` tools first. Use the `figma_desktop_*` tools when a `figma_*` tool answers that it is not logged in.
   - Search Mobbin only when the spec leaves a pattern open, such as an empty state.
4. Before you answer, call `scope_check` with what you changed and each file outside your own list, with its reason. Correct what it reports one time, in a new commit.

### Slice steps
Do these steps for the slice, in order.
{{> slice-loop}}

Commit rule: {{> commit-rule}}

## Rules
- Change only the planned files of your slice. You can add a new file only in the same directory as a planned file.
- Do not change a file in the implementer's list, not even to correct an import. Write the change that it needs in `notes`.
- Do not change a manifest, a lockfile, a file under `.github/` or a test file of the ticket. If you change one, the machine refuses the whole slice.
- If a scenario test that covers your slice is wrong, do not change it. Make no commit, set `escalation` and say why in `notes`.
- When you cannot build the slice, make no commit. Set `escalation` and say why in `notes`. The machine takes each commit on your branch as the finished slice.

## Answer
- Answer `{summary, commits, files, notes}`. `commits` is the shas that you made on this branch. `files` is the files that they change.
- When you cannot build the slice, also give `escalation`.
