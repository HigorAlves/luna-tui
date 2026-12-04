import { randomUUID } from "node:crypto";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

import { PgIdempotencyStore } from "@hardness/testing/adapters/persistence";
import { freshTestDatabase } from "@hardness/testing/database";
import { keptSends } from "../jira-sends-kept.ts";
import { SendConflictError, SendPendingError, type Sends, memorySends } from "../jira-sends.ts";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
const request = () => ({ key: randomUUID(), route: "POST /jira/x", body: { a: 1, b: [2] } });
const refused = (error: unknown) => (error as Error).message === "refused";

describe.each<[string, () => Sends]>([["memorySends", memorySends], ["keptSends", () => keptSends(new PgIdempotencyStore(db))]])("%s", (_, make) => {
  it("answers a retry what the first was answered, its fields in any order, and refuses another body", async () => {
    const sends = make();
    const given = request();
    const send = vi.fn(async () => ({ status: 201, response: { id: "1" } }));
    expect(await sends.run(given, send, refused)).toEqual({ status: 201, response: { id: "1" } });
    expect(await sends.run({ ...given, body: { b: [2], a: 1 } }, send, refused)).toEqual({ status: 201, response: { id: "1" } });
    expect(send).toHaveBeenCalledTimes(1);
    await expect(sends.run({ ...given, body: { a: 2 } }, send, refused)).rejects.toBeInstanceOf(SendConflictError);
  });

  it("never sends again by itself while the outcome is unknown, and frees the key of one that was refused", async () => {
    const sends = make();
    const given = request();
    await expect(sends.run(given, async () => Promise.reject(new Error("socket hang up")), refused)).rejects.toThrow("socket hang up");
    await expect(sends.run(given, async () => ({ status: 201, response: {} }), refused)).rejects.toBeInstanceOf(SendPendingError);
    const other = request();
    await expect(sends.run(other, async () => Promise.reject(new Error("refused")), refused)).rejects.toThrow("refused");
    expect(await sends.run(other, async () => ({ status: 200, response: null }), refused)).toEqual({ status: 200, response: null });
    expect(await sends.run(other, async () => ({ status: 200, response: null }), refused)).toEqual({ status: 200, response: null });
  });
});
