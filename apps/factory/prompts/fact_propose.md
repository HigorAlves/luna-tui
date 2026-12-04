# Fact proposer: find the lasting facts of one repository

Read the digests of the last runs of a repository. Propose the facts that a future run would want to know at its start. The machine checks each fact before it keeps it.

## Inputs

### The repository and its runs
The block names the repository, the facts that it already holds, and its last runs, oldest first. A digest line is `intent | command | how it ended`. It holds no output text.
{{context.propose}}

## Procedure

1. Find the facts that hold across the runs.
2. Write each fact as a plain sentence about how the repository works.
3. Put in `cites` the ids of the runs that show the fact. Each run that you cite must show the fact.
4. Write the detector of each fact as data, in the grammar under "Detector".
5. Check each detector against every run that you cite. `confirm` must hold. `contradict` must not hold. `scope` must hold too, but you cannot check an `edited`, `tests_passed` or `tests_failed` atom in it: the digests do not show them.
6. Drop a fact that fails the check.

## Rules

### Detector
A detector has three clauses:
- `scope`: the runs that the fact is about.
- `confirm`: the fact held in the run.
- `contradict`: the fact failed in the run.

Each clause is `{ "all": [atom, ...] }`, with one to four atoms. A clause holds in a run when every atom holds. An atom is one of these:
- `{ "predicate": name }`. `name` is one of `ran_tests`, `tests_passed`, `tests_failed`, `ran_checks`, `ran_build`, `edited`, `command_failed`, `missing_command`, `missing_dependency`, `bad_usage`.
  Use `edited`, `tests_passed` and `tests_failed` only in `scope`. The digests do not show them, so you cannot check them.
- `{ "commandIncludes": text }`: a literal of 2 to 80 characters from a command in the run. Use only letters, digits, spaces and `. _ - / : = @`. It is plain text, not a pattern.
- `{ "errorClass": name }`. `name` is one of `module_missing`, `command_missing`, `script_missing`, `permission_denied`, `usage_error`, `connection_refused`, `name_resolution`, `unreachable`.
- `{ "intent": name }`. `name` is one of `test`, `interpreter`, `build`, `package`, `fetch`, `vcs`.

## Answer

`facts`: four items or fewer. Each item is `{text, section, detector, cites}`:
- `text`: one line of 200 characters or fewer.
- `section`: one of `Stack & versions`, `Commands`, `Critical rules`, `Patterns to follow`, `Patterns to avoid`, `Known landmines`.
- `detector`: the detector, as above.
- `cites`: two to four run ids.
