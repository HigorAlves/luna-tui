# Code map: place the goal in the code

Map where the goal of this ticket lives in the code, so that the planner and the plan check work inside that part. The plan stage starts after you. The worktree is `/work`.

## Inputs

### Ticket
{{task.title}}
Branch: {{task.branch}}

{{task.description}}

Ticket criteria:
{{task.criteria}}

### Record
{{task.record}}

### The machine's shortlist
{{context.plan.shortlist}}

The machine matched the words of the goal against the labels and paths of the graph. Confirm the shortlist, drop what does not belong and add what it missed. If the shortlist is `(none)`, search the graph yourself.

### Code graph
{{context.graph}}

{{> code-graph}}

### Project context
{{context.projectContext}}

{{> project-context}}

## Procedure
Use the graph path from the "Code graph" line in each command. Send the calls that do not depend on each other in one message.
1. Run `graphify god-nodes --graph <path>` one time, for the hubs of the graph.
2. Run `graphify query "<the goal, in the words of the repository>" --graph <path> --budget 1500` one time.
3. Run `graphify affected "<symbol>" --depth 2 --graph <path>` for at most two symbols that the query names. Its results are leads, not verdicts.
4. Read at most two cited locations, to be sure of a file.
5. Answer.

When the graph is stale, use it for leads and search with Grep in the areas that the change touches before you name a file. With no graph, answer from what Glob and Grep find, with a low confidence.

## Rules
- {{> read-only-stage}}
- Read only what the graph cites.

## Answer
- `components`: the parts of the system that the goal touches: graph communities, by the name that you would give them, or top-level folders.
- `files`: at most 40 entries `{path, role}`, with paths from the repository root, each path once. List the `change` files first.
  - `role` is `change` for a file that the change edits, and `read` for a file that it only needs to understand. `test` is a test file of either.
- `entry_points`: where the flow that the goal changes starts (a handler, a command, a job), as symbols or paths. Write `[]` when the goal has no single entry.
- `owners`: the machine sets `owners` from CODEOWNERS when `/work/.github/CODEOWNERS` or `/work/CODEOWNERS` exists, so write `[]`. When neither file exists, write the top three names from `git shortlog -sn --since=6.months HEAD -- <files>`. Name `HEAD`: without a revision, git shortlog reads stdin and prints nothing.
- `confidence`: from 0 to 1. A value of 0.5 means you cannot tell. Give a low value when the graph is stale, the query was noisy or the goal names nothing that the graph knows.
- `note`: what you could not place, in one sentence. Leave it out when nothing is missing.
