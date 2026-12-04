# Evidence: the script that reads the QA files (no model)

This stage runs no model: the pack has `agent: null`. The factory does the work itself. No model reads this file. It documents the script for a person; `docs/architecture.md` has the full design. This is attempt {{attempt}}, on the branch `{{task.branch}}`.

## Inputs
- The ticket: {{task.title}}
- The QA files that the `e2e` stage wrote under `/out/files/qa/`.

## Procedure
1. List each file under `/out/files/` as an artifact with its `sha256`. The kinds are `qa-manifest`, `screenshot`, `video`, `har`, `audio`, `captions`, `diff`, `findings`, `rules`, `test` and `report`.
2. Read `files/qa/qa-manifest.json`. The outcome is `pass` when its `verdict` is `pass` or `skipped`. It is `fail` for `fail` or `partial`, and when the manifest is missing or unreadable.
3. Write `/out/result.json`. The machine attaches the artifacts to the ticket and publishes them.

## Rules
- The script calls no model and uses no network.
- It reads `/out` only. It does not touch `/work`.

## Answer
The script writes the outcome to `/out/result.json`. No model answers.
