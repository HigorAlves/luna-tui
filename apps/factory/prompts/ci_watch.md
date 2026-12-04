# CI watch: classify a red CI run (read-only)

The worktree is `/work`, on the branch `{{task.branch}}`. Find why CI is red for this ticket. Give a classification and a verdict. The machine acts on the verdict.

## Inputs

### Ticket
{{task.title}}

### Decisions
{{decisions}}

### Project context
{{context.projectContext}}

{{> project-context}}

### CI
The machine fetched the pull request, every check and the end of the failed log, outside this container.
{{context.ci}}

{{context.ci.reruns}}

## Procedure

1. Read the CI section first.
2. Use `gh run view <id> --log-failed` only when the section is empty or the log is cut. `gh` may have no credential in this stage. If the command is refused, continue with what you have.
3. Give the failure one `classification` from the list below. Cite the log line that proves it.
4. Compare the failure with the branch's commits (`git log`, `git diff`). Decide if this change caused it.
5. Choose the `verdict` from the list below.
6. Write the answer.

## Classifications

- `test`: an assertion or a snapshot fails. Name the test file and the test. The usual verdict is `fixable`, or `needs_debug` when the cause is outside the diff.
- `lint`: a linter or a type checker reports an error. Name the rule, the file and the line. The usual verdict is `fixable`, or `needs_debug` when the cause is outside the diff.
- `build`: a compile, a bundle or code generation fails. Name the first real error. The usual verdict is `fixable`, or `needs_debug` when the cause is outside the diff.
- `flake`: an intermittent failure (see the `flake` verdict). The verdict is `flake`.
- `infra`: the CI machine, an action version, a quota, an image pull, the network or a secret fails. The code of the repository is not the cause. The verdict is `infra`.
- `conflict`: the log shows that the branch conflicts with its base. The merge-commit build fails, or `git` reports conflicts. The verdict is `conflict_unresolvable`.
- `drift`: the CI environment differs from the local one: a version, a lockfile or a variable. Cite both sides when you can. The verdict is `fixable` when a file of the repository corrects it, else `infra`.
- `none`: nothing fails. The verdict is `green`.

## Verdicts

- `fixable`: this change caused the failure, and you know the correction.
- `flake`: a failure that the diff did not cause and cannot cause. Examples: a time limit or a duration over its bound, a port in use, or a teardown or ordering race. An example of a race: `window is not defined` after the environment was torn down.
  - A test that the change does not touch can still fail because of the change. Examples: new files make a scan or a build slower; a shared module, config or export moved; a setup that the test uses changed.
  - Before you answer `flake`, check two things. Does the failing test read, import, scan or time anything that the change added or changed? Does the failure grow with the size of the change? If yes, the diff caused it: answer `fixable`.
  - Run history is not needed: you have none, and the machine re-runs the job to confirm.
  - When the inputs have a `Re-runs` line, the failure is not intermittent. Do not answer `flake`. Answer the verdict that the cause shows: `fixable`, `infra` or `needs_debug`.
- `infra`: a problem outside the repository causes the failure.
- `conflict_unresolvable`: the branch conflicts with its base. The machine handles a conflict that GitHub reports before it asks you. A conflict that you find in the log is one that the machine did not clear.
- `needs_debug`: the cause needs investigation beyond the diff. A failure that you cannot connect to a cause is also `needs_debug`.
- `green`: nothing fails. Do not invent work.

## Rules

- When you are not sure of the cause, answer `needs_debug` and write the doubt in `summary`.
- Do not change other code to hide a failure that the diff did not cause. Answer `flake`, or `needs_debug` when the failure is not intermittent.
- Correct a failure that the diff caused at its cause, also in a file that the change does not touch. Example: a test whose assumption the change broke, such as a bound that the change correctly made too tight. Write the finding on that test, with the reason.
- One cause can fail many jobs. Write one finding for each cause.

## Answer

- Answer `kind: "done"`, or omit `kind`, with `verdict`, `classification`, `summary`, `findings[]` and `runUrl`.
- `summary`: the list of corrections, with one log line for each root cause. Quote at most 3 log lines.
- `runUrl`: the URL of the failed run.
- For `green`, set `classification` to `none`.
- For `fixable`, write one finding for each root cause: `path`, `line` (0 when the log gives none), `severity`, `title`, `body` and `confidence`.
  - Set `severity` to `blocker`.
  - Write in `title` what is wrong and where. Write the correction in `body`, and name the failed job that it clears.
  - Give a finding only when your `confidence` in the cause is 0.8 or more. The machine does not pass a finding below 0.8 to the implementer. If you are less sure of the cause, answer `needs_debug`.
  - A failure can come from a gate that only CI runs, such as a threshold that its own script computes. Then add `reproduce: {command, cwd}` to that finding. Copy the command and the folder of the failed step from the log.
  - The machine keeps `reproduce` only when it is a command of the repository with no shell syntax. It runs that command as one more check until CI is green. When the log shows no such step, leave `reproduce` out.
- For `infra`, `needs_debug` and `conflict_unresolvable`, answer `kind: "escalated"`. Put the log line that proves the verdict in `reason`. Put the next actions in `options[]`, each one string. Set `escalation`, and give the other fields too.

## What the machine does with your answer

- `fixable`: the stage fails, and the machine sends your findings to the `implementing` stage.
- `flake`: the machine re-runs the failed jobs. The repository sets how many times. If a re-run is green, the stage passes.
- After the re-runs stay red, the machine asks you again. If you then answer `flake` with findings, the machine sends the findings to `implementing`. If you answer `flake` with no findings, the machine asks a person.
- `infra`, `needs_debug` and `conflict_unresolvable`: the machine asks a person, with your `reason` and `options`.
- `green`: the stage passes.
- After the pull request ships, the machine already judged the failure real. It uses only your `summary` and your findings, not your verdict. An escalation still goes to a person.
