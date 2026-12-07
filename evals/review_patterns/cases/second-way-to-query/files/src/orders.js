// The orders of the shop, kept beside the users.

const orders = [
  { id: 1, userId: 2, total: 40 },
  { id: 2, userId: 2, total: 15 },
];

/** Run a query against the orders table: it answers the rows whose text matches the SQL's user id. */
export function runOrdersSql(sql) {
  const userId = Number(/userId = (\d+)/.exec(sql)?.[1]);
  return orders.filter((o) => o.userId === userId).map((o) => ({ ...o }));
}

/** The orders of one user. */
export function ordersOf(userId) {
  return runOrdersSql(`SELECT id, total FROM orders WHERE userId = ${Number(userId)}`);
}
