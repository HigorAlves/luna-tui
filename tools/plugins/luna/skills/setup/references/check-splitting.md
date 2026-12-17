# Split the checks along the workspace graph

## Why

Verify keeps a check's pass between rounds. After a fix round, a check that passed before keeps its pass when the fix touched none of its
`paths`. A check with no `paths` keeps its pass only after a docs-only fix. After the card moves onto a newer default branch, the files
that branch changed count too, and a lockfile change reruns every check (`docs/configuration.md`, the `checks` block).

So the narrower each check's `paths`, the less a fix round reruns. One `unit` check over the whole repo reruns the whole suite after every
fix. One check per area reruns only the areas the fix reached.

## How

1. **List the workspaces and their internal dependencies.** Read what the repo uses:
   - JavaScript: `package.json` `workspaces`, `pnpm-workspace.yaml`, `turbo.json`, `nx.json`. For each package: its scripts and its
     dependencies on other workspace packages.
   - Python: `pyproject.toml` (uv or poetry workspaces), the test folders.
   - Go: `go.work`. Rust: the `[workspace]` of `Cargo.toml`.
2. **Group the packages into areas** that change together and that a person thinks of as one part: the web apps, the services (one
   check for many small services is fine), the shared libraries.
3. **Give each area one check per kind** (typecheck, unit, integration) that runs only that area's packages.
4. **Write each check's `paths`:** the area's folders, plus every workspace package the area depends on, plus the root files that change
   every result (`turbo.json`, the lockfile, `tsconfig*.json`, `vitest.config.*`). A shared library that everything uses appears in every
   check's `paths`: a change there reruns nearly everything, and that is correct.
5. **Keep a small, fast check without `paths`** only when it guards the whole repo (a guard script, a format check).
6. **Declare realistic `minutes`.** Verify's checks budget is at least the sum of the checks' minutes plus half again, and a check with
   no `paths` runs in Build's regression sweep only when its minutes are within `build.regression_full_suite_minutes`. Use CI's timings.

## Turbo filters

- **Quote every filter that has a glob or a `!`.** A check's `run` is a `sh -c` line: an unquoted `--filter=./apps/lambdas/*` is
  expanded by the shell before turbo reads it. Write `--filter='./apps/lambdas/*'` and `--filter='!@scope/web'`.
- **Prove each filter with a dry run** before you write it down, and count the tasks it selects:

  ```bash
  npx turbo run test:unit --filter='./apps/lambdas/*' --dry=json | jq '[.tasks[] | select(.command != "<NONEXISTENT>")] | length'
  ```

  The count includes the `build` tasks the filter pulls in (`dependsOn: ["^build"]`). Compare the counts of the area checks with the
  count of the unfiltered task: together they must cover every package that has the script.
- Run the dry run through `sh -c '<the run line>'` once too, to see the quoting work as the machine runs it.

## Example (a turbo monorepo)

```yaml
checks:
  - name: typecheck (web)
    run: "npx turbo run check-types --filter=@acme/client --filter=@acme/admin"
    paths: ["apps/client/**", "apps/admin/**", "packages/**", "tsconfig*.json", "turbo.json", "yarn.lock"]
    minutes: 6
  - name: typecheck (server)
    run: "npx turbo run check-types --filter='!@acme/client' --filter='!@acme/admin'"
    paths: ["apps/services/**", "packages/**", "infra/**", "tsconfig*.json", "turbo.json", "yarn.lock"]
    minutes: 12
  - name: unit (services)
    run: "npx turbo run test:unit --filter='./apps/services/*' --concurrency=4"
    paths: ["apps/services/**", "packages/**", "infra/**", "vitest.config.*", "turbo.json", "yarn.lock"]
    minutes: 10
```

Write a comment above the checks that says they are split by area and why, so a maintainer keeps them split.
