# eval-api

A tiny API module with no dependencies. It has no server: each module exports the functions
a route would call.

- `src/db.js`: a fake database. `query(sql, params)` records every call in `queries` and
  answers from an in-memory `users` table. It understands one `WHERE <column> = ?`,
  `ORDER BY <column>` and `LIMIT ?`, so a test reads the recorded SQL and params to see what
  the code asked for.
- `src/users.js`: the user lookups.
- `src/files.js`: serves the static files under `public/`.

`npm test` runs the node:test suites in `test/`.
