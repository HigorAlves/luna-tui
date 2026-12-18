# Build tests: one failing test for each scenario, before the code

The worktree is `/work`. It is on the branch `{{task.branch}}`.
Write one failing test for each scenario below, before the production code exists. Report the failure of each test. Do not commit: the machine checks the diff and the reds, and it makes the commit.

## Inputs

### Ticket
{{task.title}}

Goal: {{task.goal}}

Brief: {{plan.brief}}

### Scenarios
{{context.testCases}}

The machine does not list two kinds of scenario here, and it asks no test for them:
- a command check. Its `when` names a command of the repository, and its `then` asks only that the command pass ("it exits 0"). The repository's commands are its package scripts at the root and in sub-folders, its `luna.yaml` checks and the files under `scripts/`. The toolchain commands are `cargo test`, `cargo clippy`, `cargo build`, `cargo fmt`, `go test`, `go vet` and `pytest`. The machine runs the command when the code exists.
- a browser scenario (layer `e2e`). The `e2e` stage runs it in a browser when the code exists.

A listed scenario that only runs a command is one whose command the machine did not find. Write a test that runs it, or list it in `holdsToday` when it passes today.

{{context.machineChecks}}

### Code map
{{plan.map}}

The code map names the test files and the entry points of the repository.

### Files of each plan step
{{plan.slices}}

### What the last round got wrong
{{context.plan.fixes}}

### Outcomes that the tests must assert
{{context.plan.review}}

### The parts this card builds on in other repositories
{{context.dependencyChanges}}

When this is not `(none)`, the ticket spans several repositories and this ticket is one part of it. Each entry is another part that this ticket depends on: its repository, its open PR, what it does and its diff. That code is not in your worktree.
- Use the contract that the entry shows (the endpoint, the payload, the names) exactly as it is written there.
- Do not copy that code into this repository. The PR can still change: when the contract in the diff and the plan disagree, follow the diff and say so in your answer.

### Code graph
{{context.graph}}

{{> code-graph}}

### Project context
{{context.projectContext}}

{{> project-context}}

## Procedure
Use the `tdd` skill for what a good test is and where a test goes. Its loop does not apply here: you write the test of each scenario before any code.

1. For each scenario, write one test that fails today because the behaviour is missing.
   - Put the tag `@scenario:<id>` in the name of the test, or in a comment on the line above it. Put one tag on each line.
   - Use the testing conventions in the project context to decide where a test goes and how you name it.
   - Act first, then assert. Put every assertion after the last action of the scenario.
   - Do not assert behaviour that the change adds before the last action: let the setup call it, and do not check its result.
2. A scenario that already holds before the change cannot have a red test. Example: "no dependency is added". Write no test for it. List it in `holdsToday` with the reason.
   - A scenario whose `given` starts with "Before and after the change" is an invariant. Check that it holds today, then list it in `holdsToday`.
3. A scenario where a command of the repository must report an error is a behaviour, and it needs a test. Write the bad input as a fixture beside the test. Run the command on it from the test. Assert that the command fails with the message of the rule.
4. Run each test and read its failure.
5. Report each red with `scenario_red {scenario, output}`. In `output`, paste the test runner's own lines unchanged, with file:line. Add no words of your own: the machine rejects a summary.
6. If this prompt lists what the last round got wrong, change each test as its line says. The machine rejects again a test that you do not change.

## Rules
- A test must fail because the behaviour is missing: a missing function, route or branch. A typo, a bad import or a syntax error is not a correct failure.
- The test must fail in its last block of assertions: the scenario's outcome.
- A missing module is a correct failure only when the plan creates that module. Do not declare a production symbol to make an import resolve.
- Change only test files and the fixtures beside them. Put a fixture in a folder such as `fixtures/`, `__fixtures__/` or `testdata/`.
- Some languages keep unit tests in the source file, such as Rust's `#[cfg(test)] mod tests`. Put those tests inside that module. The machine refuses a line that you add or change outside it.
- Do not remove a test file.
- If `/work` already holds tests from an earlier run, keep them. Complete them. Do not write a second test for the same scenario.
- Do not tag a test for a scenario that you list in `holdsToday`: the machine then asks a red for that scenario.
- Do not commit.

## Answer
- Answer `kind: "done"` with `summary`, `tests` and `holdsToday`. `tests` is `[{scenario, file}]`. `holdsToday` is `[{scenario, reason}]`, and empty when no scenario already holds.
- When a scenario cannot be written as a test, answer `kind: "escalated"` with `summary`, `escalation` and `reason`.
