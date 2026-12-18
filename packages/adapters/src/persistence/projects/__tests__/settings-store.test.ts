import type { DataSource } from "typeorm";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";
import { instanceIdOf } from "../settings-store.ts";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});

describe("the database's identity", () => {
  it("stays, is another in a new database, and is read from the stream's state", async () => {
    const id = await instanceIdOf(db);
    expect(id).toMatch(/^[0-9a-f-]{36}$/);
    expect(await instanceIdOf(db)).toBe(id);
    expect(await instanceIdOf(db)).toBe(((await db.query("select instance_id from stream_state")) as Array<{ instance_id: string }>)[0]!.instance_id);
    await db.query("delete from stream_state");
    await db.query("insert into stream_state default values");
    expect(await instanceIdOf(db)).not.toBe(id);
  });
});
