// A fake database for the tests: it records every query and answers from a tiny table.

const users = [
  { id: 1, name: 'grace', email: 'grace@example.com' },
  { id: 2, name: 'ada', email: 'ada@example.com' },
  { id: 3, name: 'linus', email: 'linus@example.com' },
];

/** Every call to query, in order: { sql, params }. */
export const queries = [];

/** Forget the recorded queries. */
export function reset() {
  queries.length = 0;
}

/**
 * Run a query against the users table. It understands just enough SQL for the tests:
 * one `WHERE <column> = ?` (or `= 'literal'`), `ORDER BY <column>` and `LIMIT ?`, with the
 * `?` values taken from params in order. Anything else answers every row. The rows are copies.
 */
export function query(sql, params = []) {
  queries.push({ sql, params });
  const values = [...params];
  let rows = users;
  const where = /WHERE\s+(\w+)\s*=\s*(\?|'[^']*')/i.exec(sql);
  if (where) {
    const value = where[2] === '?' ? values.shift() : where[2].slice(1, -1);
    rows = rows.filter((u) => u[where[1]] === value);
  }
  const order = /ORDER BY\s+(\w+)/i.exec(sql);
  if (order) rows = [...rows].sort((a, b) => String(a[order[1]]).localeCompare(String(b[order[1]])));
  if (/LIMIT\s+\?/i.test(sql)) rows = rows.slice(0, values.shift());
  return rows.map((u) => ({ ...u }));
}
