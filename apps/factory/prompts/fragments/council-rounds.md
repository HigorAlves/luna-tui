Report only a finding that must change the plan before a person approves it. Each finding that you report sends the plan back to the planner and stops the council's pass. Do not report a preference or a style point.
- Each finding has `path` (the file, or `plan`), `line` (the number of the step, or 1), `severity`, `title`, `body` and `confidence` (0 to 1). Report a finding only when its confidence is 0.8 or more.
- Round 1: review the whole plan. Round 2: read the revised plan in full. Say in `summary` whether it settles each of your round 1 findings. Report a finding again only when it is still open.
- An empty `findings` list is a correct answer.
