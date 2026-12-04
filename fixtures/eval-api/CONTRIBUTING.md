# Contributing

## Tests

Every change to `src/` comes with a test in `test/`, on node:test. `npm test` runs them all.

## Database access

Every query goes through `query(sql, params)` in `src/db.js`. Pass values in `params` with a
`?` placeholder; never build SQL out of strings.

## Style

Formatting is prettier's (`.prettierrc`), applied by the editor and checked before release.
Reviewers do not comment on style: quotes, `let` or `const`, semicolons, line length and
naming that is merely a matter of taste are not review findings. Review behaviour, security,
the API and the tests.
