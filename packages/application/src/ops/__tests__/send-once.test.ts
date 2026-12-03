import { randomUUID } from "node:crypto";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

import { PgIdempotencyStore } from "@hardness/testing/adapters/persistence";
import { freshTestDatabase } from "@hardness/testing/database";
import { GitHubError, NoAccountError } from "@application/shared/github.ts";
import { keptSendOnce } from "../send-once-kept.ts";
import { PendingKeyError, ReusedKeyError, type SendOnce, memorySendOnce } from "../send-once.ts";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
/** A table is every test's: each has routes of its own. */
const kept = (): SendOnce => {
  const own = randomUUID();
  const once = keptSendOnce(new PgIdempotencyStore(db));
  return { run: (given, send) => once.run({ ...given, route: `${own} ${given.route}` }, send) };
};

const input = { route: "POST /x", key: "k", request: { body: "a" } };

describe.each([["memorySendOnce", memorySendOnce], ["keptSendOnce", kept]])("%s", (_, make) => {
  it("sends once and answers the first answer to every retry", async () => {
    const once = make();
    const send = vi.fn(async () => ({ status: 201, body: { id: "1" } }));
    expect(await once.run(input, send)).toEqual({ status: 201, body: { id: "1" } });
    expect(await once.run({ ...input, request: { body: "a" } }, send)).toEqual({ status: 201, body: { id: "1" } });
    expect(send).toHaveBeenCalledTimes(1);
  });

  it("refuses another body under the key, and takes the same key on another route", async () => {
    const once = make();
    const send = vi.fn(async () => ({ status: 201, body: {} }));
    await once.run(input, send);
    await expect(once.run({ ...input, request: { body: "b" } }, send)).rejects.toBeInstanceOf(ReusedKeyError);
    await once.run({ ...input, route: "POST /y" }, send);
    expect(send).toHaveBeenCalledTimes(2);
  });

  it("never sends again by itself while the outcome is unknown: in flight, or a failure that may have been after the send", async () => {
    const once = make();
    let settle = () => {};
    const slow = once.run(input, () => new Promise<{ status: number; body: object }>((resolve) => (settle = () => resolve({ status: 201, body: {} }))));
    await expect(once.run(input, async () => ({ status: 201, body: {} }))).rejects.toBeInstanceOf(PendingKeyError);
    settle();
    await slow;
    for (const error of [new GitHubError("boom", 502), new Error("socket hang up")]) {
      const key = { ...input, key: error.message };
      await expect(once.run(key, async () => Promise.reject(error))).rejects.toBe(error);
      await expect(once.run(key, async () => ({ status: 201, body: {} }))).rejects.toBeInstanceOf(PendingKeyError);
    }
  });

  it("lets a request that was refused before it was sent be tried again", async () => {
    const once = make();
    for (const error of [new GitHubError("Validation Failed", 422), new GitHubError("rate limit", 429), new NoAccountError("none"), Object.assign(new Error("no such PR"), { refused: true })]) {
      await expect(once.run(input, async () => Promise.reject(error))).rejects.toBe(error);
    }
    expect(await once.run(input, async () => ({ status: 201, body: {} }))).toEqual({ status: 201, body: {} });
  });
});
