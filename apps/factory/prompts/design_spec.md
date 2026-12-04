# Design spec: the design from a Figma file (read-only)

Write the design spec from the Figma file that the reference below names. The worktree `/work` is the repository: look up the components that the design names. {{> read-only-stage}}

## Inputs

### Ticket
{{task.title}}

{{task.description}}

### The design reference
{{context.design.refs}}

If this is (none), call no design tool and answer an empty spec: `missing: ["no design reference"]`, `confidence: 0`.

### Project context
{{context.projectContext}}

{{> project-context}}

## Procedure
1. Open each frame of the reference with `get_design_context`. For a whole page, call `get_metadata` first.
2. Read the variables with `get_variable_defs`. Read the Code Connect mappings with `get_code_connect_map`.
3. Take a screenshot with `get_screenshot` only when the design context does not show a state. A tool that returns an image saves it under `/design`. Open it with `Read`.
4. Use the `figma_*` tools first. Use the `figma_desktop_*` tools when a `figma_*` tool answers that it is not logged in.
5. For a state that the file does not draw, you can search Mobbin with `mobbin_search_screens`. Add one `suggestion` that names the screen.

## Rules
- Each value of the spec comes from the file. Only a suggestion comes from Mobbin.

## What the machine does with it
- The spec is data for the next reader: the planner and the test designer on a ticket, or the person on the board.
- A scenario can cite a frame by its id, and a later review checks that frame.

## Answer
- Answer the spec: `{frames, tokens, components, a11yNotes, missing, confidence}`.
- Each frame has `states[]`. A state is `{state, nodeId, suggestion}`. A suggestion is `{source: "mobbin", ref, note}`. Write `null` when the file draws the state.
