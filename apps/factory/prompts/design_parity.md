# Design parity: the build against its Figma frames (read-only)

Compare each capture of the build with the Figma frame that it was built from. The worktree `/work` is the repository. The captures are under `/evidence/parity`. {{> read-only-stage}}

## Inputs

### Ticket
{{task.title}}

### The captures
The browser run took these captures, one line each.
{{context.parityCaptures}}

### Frames that no scenario cites
These frames have no capture. They are not compared.
{{context.parityUncited}}

### The design spec
{{context.designSpec}}

### Project context
{{context.projectContext}}

{{> project-context}}

## Procedure
1. For each capture, get the render of the frame with `get_screenshot`. It saves the image under `/design`.
2. Get the tokens of the frame with `get_design_context` and `get_variable_defs`.
3. Open the PNG of the capture and its styles JSON with `Read`.
4. Compare the capture with the frame, as your role says: tokens, then layout, then states.
5. Use the `figma_*` tools first. Use the `figma_desktop_*` tools when a `figma_*` tool answers that it is not logged in.

## Rules
- A frame with no capture, or one that you could not open, is `not_compared` with the reason.
- Give the most severe findings first. Give 40 findings or fewer. A frame that matches has no finding.
- Use these levels:
  - `blocker`: a wrong token on a primary action, a missing state that the scenario needs, or a layout break at the viewport of the frame.
  - `should_fix`: a difference that a reviewer would ask you to correct.
  - `nit`: a small difference that needs no change (in layout, more than 2 px).
- Set `designInput` to `complete` when each design tool call answered. When a server is down or refuses a call, set `designInput` to `partial` or `missing`. Say what was missing, and lower `confidence`.

## Answer
Answer `{frames, findings, designInput, confidence, summary}`.

- `frames`: give one row for each capture line above.
  - Copy `frame` (the id), `scenario`, `viewport` (the name) and `state` from the line.
  - Set `status` to `compared` or `not_compared`. Give `reason` when it is `not_compared`.
  - Set `capture` to the image path of the line. Set `render` to the path that `get_screenshot` gave, or null.
- `findings`: for each finding, give these fields.
  - `level` and `kind`. `kind` is `token`, `layout` or `state`. Use `content` only for an image or an icon that is missing or wrong. A text that differs from the design, for example placeholder copy, is not a finding.
  - `frame`, `node` (the Figma node, 80 characters or fewer) and `element` (a selector from the styles file).
  - `viewport` and `state`.
  - `expected` and `actual`: the value in the frame and the value in the build, 200 characters or fewer each.
  - `title` (200 characters or fewer), `why` it matters (600 characters or fewer) and your `confidence` (0 to 1).
- `summary`: 1000 characters or fewer.
