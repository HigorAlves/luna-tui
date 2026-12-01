import type { DataSource } from "typeorm";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { freshTestDatabase } from "../test/database.ts";
import { SecondConnectionError } from "../test/pool-guard.ts";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});

describe("the test database", () => {
  it("refuses a second connection inside a transaction, through the repository and a query alike", async () => {
    await expect(db.transaction(async () => db.query("select 1"))).rejects.toBeInstanceOf(SecondConnectionError);
    await expect(db.transaction("REPEATABLE READ", async () => db.getRepository("Task").find())).rejects.toBeInstanceOf(SecondConnectionError);
    await expect(db.transaction(async () => db.transaction(async (tx) => tx.query("select 1")))).rejects.toBeInstanceOf(SecondConnectionError);
  });

  it("takes the transaction's own connection, one before or after it, and what it starts for later", async () => {
    expect(await db.transaction(async (tx) => tx.query("select 1 as n"))).toEqual([{ n: 1 }]);
    expect(await db.query("select 2 as n")).toEqual([{ n: 2 }]);
    let later!: Promise<unknown>;
    let go!: () => void;
    const wait = new Promise<void>((resolve) => (go = resolve));
    await db.transaction(async () => void (later = wait.then(() => db.query("select 3 as n"))));
    go();
    expect(await later).toEqual([{ n: 3 }]);
  });
});
