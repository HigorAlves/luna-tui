Each scenario is `{criterion_ref, type, given, when, then, data_needs[], layer}`.
- `criterion_ref`: the id of the one criterion that the scenario proves (C1, C2, ...). Each scenario proves one criterion.
- `type`: `happy`, `edge` or `failure`.
- `given`, `when`, `then`: one short sentence each. Write `then` as a sentence from the spec: it is what a test asserts, and the machine uses it as the title. Two scenarios with the same `then` are one scenario.
- `data_needs`: the fixtures or accounts that the scenario needs. Write `[]` when it needs none.
- `layer`: `unit`, `integration` or `e2e`. Use the lowest layer that can prove the criterion. Use `e2e` only for what a page in a browser shows. Use `integration` for a running server, an API or a CLI.
- `frame_ref`: the id of the design frame that an `e2e` scenario checks (optional).
- `replaces`: the id of the earlier scenario that this one takes the place of (only on a later round).

Do not write scenario ids: the machine numbers the scenarios.
