Before the code exists, the test writer writes one test for each scenario, and the test must fail. So write each scenario about a result that the change adds or changes: before the change, a test of it fails. The machine asks no failing test for three kinds of scenario:
- A command check. Its `when` runs one command of the repository in backticks, in one of the forms below. Its `then` is "it exits 0". The machine runs the command after the code exists. The command must exist in the repository before the change. The machine knows only these forms:
  - a root `package.json` script, run with the package manager of the repository: `pnpm lint`, `yarn test`, `npm run build`;
  - a script of a package in a sub-folder: `pnpm --filter <name> <script>` or `yarn workspace <name> <script>`;
  - a check command of `luna.yaml`, exactly as it is written there;
  - a file under `scripts/`, run by its path: `node scripts/check.mjs`, `bash scripts/lint.sh`;
  - `cargo test`, `cargo clippy`, `cargo build`, `cargo fmt`, `go test`, `go vet` or `pytest`.
  Any other command is not a command check, for example `npx tsc` or `make test`. A command that the change adds is a behaviour: write a scenario about what it does. A scenario that says only "the file passes" or "the build is green" is not a command check. The test writer cannot test it.
- An `e2e` scenario. When the change touches a page, the `e2e` stage runs it in a browser after the code exists.
- A scenario that is already true before the change. The test writer lists it in `holdsToday` with the reason, and the `verifying` stage checks it later. Write one only when its criterion is an invariant, for example "no dependency is added". Start its `given` with "Before and after the change". Do not add one as an extra edge case.

When the plan changes only documentation, the machine asks no failing test for any scenario. A line under "Rules" then says how to write those scenarios.

Do not write a scenario that no test and no command can check, for example "nothing else changes" or "the code is clean". Write an `edge` or `failure` scenario only for a limit or an error that the criterion names. A refusal that the code already makes is not a result of the change.
