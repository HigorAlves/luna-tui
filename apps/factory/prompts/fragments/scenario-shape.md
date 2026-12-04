Each scenario is `{criterion_ref, type, given, when, then, data_needs[], layer}`.
- `criterion_ref`: the id of the one criterion that the scenario proves (C1, C2, ...). Each scenario proves one criterion.
- `type`: `happy`, `edge` or `failure`.
- `given`, `when`, `then`: one short sentence each. Write `then` as a sentence from the spec: it is what a test asserts, and the machine uses it as the title.
- When a command of the repository proves the scenario, write the command in `when`, in backticks, as the repository runs it. Then write `then` as "it exits 0". A scenario with no automated check is still valid.
- `data_needs`: the fixtures or accounts that the scenario needs.
- `layer`: `unit`, `integration` or `e2e`. Use the lowest layer that can prove the criterion. Use `e2e` only for what a page in a browser shows. Use `integration` for a running server, an API or a CLI.
- `frame_ref`: the id of the design frame that a browser scenario checks (optional).

Do not write scenario ids: the machine numbers the scenarios.
