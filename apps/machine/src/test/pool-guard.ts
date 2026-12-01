// Fails what would starve the pool: code inside a transaction that asks the pool for another connection. The transaction may hold a lock that every other
// connection waits for (`tasks_seq`'s advisory lock), and then nothing ends. Every test database has it, so it is found by whichever test goes there.
import { AsyncLocalStorage } from "node:async_hooks";
import type { DataSource, EntityManager } from "typeorm";

const inside = new AsyncLocalStorage<{ open: boolean }>();

export class SecondConnectionError extends Error {
  constructor() {
    super("a transaction asked the pool for another connection: pass its EntityManager on, or read before it begins");
    this.name = "SecondConnectionError";
  }
}

type Transaction = (first: unknown, second?: unknown) => Promise<unknown>;
interface Driver {
  obtainMasterConnection(): Promise<unknown>;
}

export function guardPool(db: DataSource): DataSource {
  const driver = db.driver as unknown as Driver;
  const obtain = driver.obtainMasterConnection.bind(driver);
  driver.obtainMasterConnection = () => (inside.getStore()?.open ? Promise.reject(new SecondConnectionError()) : obtain());
  const manager = db.manager as EntityManager & { transaction: Transaction };
  const transaction = manager.transaction.bind(manager) as Transaction;
  // What it starts and does not wait for goes on after it, with no connection held: it is not inside any more.
  const within = (work: unknown) => async (tx: unknown) => {
    const here = { open: true };
    try {
      return await inside.run(here, () => (work as (tx: unknown) => Promise<unknown>)(tx));
    } finally {
      here.open = false;
    }
  };
  manager.transaction = ((first: unknown, second?: unknown) => (second === undefined ? transaction(within(first)) : transaction(first, within(second)))) as typeof manager.transaction;
  return db;
}
