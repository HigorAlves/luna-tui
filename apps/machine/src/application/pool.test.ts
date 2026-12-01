// The pool is finite, and every change of a ticket takes one lock that all of them wait for (`tasks_seq`'s advisory lock). A transaction that has the lock
// and asks the pool for another connection waits for a connection that the others hold, who wait for its lock: nothing ends, and Postgres sees no deadlock,
// as the one that has the lock waits outside the database. So nothing inside a transaction may ask for another connection.
import { randomUUID } from "node:crypto";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { poolSizeFor } from "../adapters/persistence/data-source.ts";
import { freshTestDatabase } from "../test/database.ts";
import { previewOn } from "../test/policies.ts";
import { Pipeline } from "./pipeline.ts";
import { StubStages } from "./stages/stubs.ts";

let db: DataSource;
const stubs = new StubStages();
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks cascade");
  stubs.reset();
});

/** Fails by itself: a hang would only be a test that times out, with the pool held. */
async function within<T>(ms: number, what: string, work: Promise<T>): Promise<T> {
  let timer: NodeJS.Timeout | undefined;
  const late = new Promise<never>((_, reject) => (timer = setTimeout(() => reject(new Error(`${what} did not end within ${ms} ms: the pool is starved`)), ms)));
  try {
    return await Promise.race([work, late]);
  } finally {
    clearTimeout(timer);
  }
}
const MANY = poolSizeFor(4) * 2;

describe("more tickets than connections", () => {
  it("escalate at once", async () => {
    const pipeline = new Pipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, maxConcurrentTasks: MANY });
    const ids = await Promise.all(Array.from({ length: MANY }, async (_, i) => (await pipeline.createTask({ title: `t${i}`, repoPath: "/r/a" })).id));
    stubs.plan("triage", ...ids.map(() => ({ outcome: "escalated" as const, detail: { reason: "stuck", escalation: "stuck" } })));
    await within(8_000, "the escalations", Promise.all(ids.map((id) => pipeline.start(id))));
    const states = await Promise.all(ids.map(async (id) => (await pipeline.get(id)).state));
    expect(new Set(states)).toEqual(new Set(["escalated"]));
  }, 15_000);
});

describe("the app's own operations, many at once over few tickets", () => {
  it.each([1, 2, 3, 4, 5])("end, and none deadlocks (%i of 5)", async () => {
    const pipeline = new Pipeline(db, stubs.runnerFor, { inline: false, policies: previewOn, hasConfig: () => true, jiraSite: "https://acme.atlassian.net" });
    const make = async () => (await pipeline.createTask({ title: `PLAT-1 ${randomUUID()}`, repoPath: "/r/a" })).id;
    let ids = await Promise.all(Array.from({ length: 10 }, make));
    const pick = () => ids[Math.floor(Math.random() * ids.length)]!;
    const link = () => ({ key: "PLAT-1", url: "https://acme.atlassian.net/browse/PLAT-1", issueType: null, status: randomUUID(), priority: null, dueAt: null, syncedAt: null, blocked: null });
    const operations: Array<() => Promise<unknown>> = [
      () => pipeline.update(pick(), { title: randomUUID() }),
      () => pipeline.setJira(pick(), link()),
      () => pipeline.record(pick(), "x", {}),
      () => pipeline.start(pick()),
      () => pipeline.decide(pick(), "approved"),
      () => pipeline.abort(pick()),
      async () => void ids.push(await make()),
      async () => {
        const id = pick();
        await pipeline.delete(id);
        ids = ids.filter((other) => other !== id);
      },
      () => pipeline.merge(pick(), pick()),
    ];
    const deadlocks: unknown[] = [];
    // A refusal (a state that does not take it, a ticket that is gone) is an outcome like another; a deadlock is not.
    const told = (error: { code?: string; driverError?: { code?: string } }) => void ((error.driverError?.code ?? error.code) === "40P01" && deadlocks.push(error));
    for (let round = 0; round < 60; round++) {
      while (ids.length < 6) ids.push(await make());
      await within(8_000, `round ${round}`, Promise.all(Array.from({ length: 24 }, () => operations[Math.floor(Math.random() * operations.length)]!().catch(told))));
    }
    await within(8_000, "the shutdown", pipeline.shutdown());
    expect(deadlocks).toEqual([]);
  }, 60_000);
});
