// The pool is finite, and every change of a ticket takes one lock that all of them wait for (`tasks_seq`'s advisory lock). A transaction that has the lock
// and asks the pool for another connection waits for a connection that the others hold, who wait for its lock: nothing ends, and Postgres sees no deadlock,
// as the one that has the lock waits outside the database. So nothing inside a transaction may ask for another connection.
import { TestPipeline } from "@hardness/testing/pipeline";
import { randomUUID } from "node:crypto";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { poolSizeFor } from "@hardness/adapters/persistence";
import { streamChangeLog } from "@hardness/adapters/persistence";
import { ticketStores } from "../tickets.ts";
import { freshTestDatabase } from "@hardness/testing/database";
import { previewOn } from "@hardness/testing/policies";
import { Budgets, PlannerClock, Planner, Sessions, silent } from "@hardness/application/tickets";
import { Pipeline, StubStages } from "@hardness/application/pipeline";

let db: DataSource;
const stubs = new StubStages();
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks, task_tombstones, planner_items, project_counters, budgets, idempotency_keys, changes cascade");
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
/** `abort`, in the operations below. */
const ABORT = 5;
const MANY = poolSizeFor(4) * 2;

describe("more tickets than connections", () => {
  it("escalate at once", async () => {
    const pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, maxConcurrentTasks: MANY });
    const ids = await Promise.all(Array.from({ length: MANY }, async (_, i) => (await pipeline.createTask({ title: `t${i}`, repoPath: "/r/a" })).id));
    stubs.plan("triage", ...ids.map(() => ({ outcome: "escalated" as const, detail: { reason: "stuck", escalation: "stuck" } })));
    await within(8_000, "the escalations", Promise.all(ids.map((id) => pipeline.start(id))));
    const states = await Promise.all(ids.map(async (id) => (await pipeline.get(id)).state));
    expect(new Set(states)).toEqual(new Set(["escalated"]));
  }, 15_000);
});

/** A small seeded generator (mulberry32): the same seed draws the same choices, so a red run can be played again. */
function seeded(seed: number): () => number {
  let state = seed >>> 0;
  return () => {
    state = (state + 0x6d2b79f5) >>> 0;
    let t = state;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

describe("the app's own operations, many at once over few tickets", () => {
  // 60 rounds of 24 operations draw each kind of operation about 55 times: a kind that never succeeds in one run is a defect, not bad luck. To play a red run again, set POOL_STRESS_SEED to the seed in its message.
  it("end, and none deadlocks", async () => {
    const seed = process.env.POOL_STRESS_SEED ? Number(process.env.POOL_STRESS_SEED) : Date.now() % 2 ** 32;
    const random = seeded(seed);
    try {
      const stores = ticketStores({ db, changes: streamChangeLog() });
      const pipeline = new TestPipeline(db, stubs.runnerFor, { inline: false, policies: previewOn, hasConfig: () => true, jiraSite: "https://acme.atlassian.net", ...stores.pipelineOptions });
      const planner = new Planner(stores.planner, silent());
      const sessions = new Sessions(pipeline);
      const budgets = new Budgets({ store: stores.budgets, pipeline, planner: stores.planner, news: silent() });
      const clock = new PlannerClock({ store: stores.planner, pipeline, settings: stores.settings });
      const keyed = (sent: unknown) => ({ key: randomUUID(), sent });
      const any = <T>(of: readonly T[]): T => of[Math.floor(random() * of.length)]!;
      const entity = (name: "project" | "label" | "template", body: object) => planner.create(name, body, keyed(body)).then((made) => made.id);
      let project = await entity("project", { name: "One", prefix: "ONE" });
      let label = await entity("label", { name: "red", hue: 1 });
      const templates = [await entity("template", { title: "a", projectId: project, labels: [label] }), await entity("template", { title: "b", projectId: project, labels: [label] })];
      const make = async () => (await pipeline.createTask({ title: `PLAT-1 ${randomUUID()}`, repoPath: "/r/a", projectId: project, labels: [label] })).id;
      let ids = await Promise.all(Array.from({ length: 10 }, make));
      const pick = () => any(ids);
      const newest = 2 ** 40;
      const child = async (kind: "comment" | "subtask") => {
        const id = pick();
        const body = kind === "comment" ? { body: "x", author: "person", name: null, kind: "note" } : { text: "x" };
        const made = kind === "comment" ? await planner.comment(id, body, keyed(body)) : await planner.subtask(id, body as { text: string }, keyed(body));
        await Promise.all([kind === "comment" ? planner.editComment(id, made.id, { body: "y" }, newest) : planner.editSubtask(id, made.id, { done: true }, newest), planner.removeChild(kind, id, made.id)].map((p) => (p as Promise<unknown>).catch(told)));
      };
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
        // The planner's.
        () => planner.setPlan(pick(), { projectId: any([project, null]), labels: any([[label], []]), day: any(["2026-12-01", null]), order: random() }, newest),
        () => planner.setPlan(pick(), { estimateMinutes: Math.floor(random() * 100) + 1 }, newest),
        () => planner.edit("template", any(templates), { title: randomUUID() }, newest),
        () => planner.edit("project", project, { name: randomUUID() }, newest),
        async () => {
          const gone = label;
          label = await entity("label", { name: randomUUID().slice(0, 8), hue: 1 });
          await Promise.all([planner.remove("label", gone), ...templates.map((id) => planner.edit("template", id, { title: randomUUID(), labels: [label] }, newest).catch(told))]);
        },
        async () => {
          const gone = project;
          project = await entity("project", { name: "Next", prefix: randomUUID().replace(/[^a-z]/g, "").slice(0, 5).toUpperCase().padEnd(3, "X") });
          await Promise.all([planner.remove("project", gone), ...templates.map((id) => planner.edit("template", id, { projectId: project }, newest).catch(told))]);
        },
        () => child("comment"),
        () => child("subtask"),
        () => pipeline.createBatch([{ ref: "a", idempotencyKey: randomUUID(), title: "a", projectId: project }, { ref: "b", idempotencyKey: randomUUID(), title: "b", projectId: project, dependsOnRefs: ["a"] }]).then((made) => void ids.push(...made.map((m) => m.task.id))),
        async () => {
          const id = pick();
          const sessionId = randomUUID();
          await sessions.take(id, { sessionId, agent: "codex", client: "stress" });
          await sessions.report(id, { sessionId, reportKey: randomUUID(), status: "working", summary: "x" });
          await any([() => sessions.release(id, { sessionId }), () => sessions.handoff(id, { sessionId })])();
        },
        () => budgets.raise("project", project, Math.ceil(random() * 1e6)),
        () => budgets.raise("day", "today", Math.ceil(random() * 1e6)),
        () => clock.pass(),
        () => pipeline.glances(ids),
        () => pipeline.changesSince(0),
      ];
      const worked = operations.map(() => 0);
      const deadlocks: unknown[] = [];
      // A refusal (a state that does not take it, a ticket that is gone) is an outcome like another; a deadlock is not.
      const told = (error: { code?: string; driverError?: { code?: string } }) => void ((error.driverError?.code ?? error.code) === "40P01" && deadlocks.push(error));
      for (let round = 0; round < 60; round++) {
        while (ids.length < 6) ids.push(await make());
        await within(8_000, `round ${round}`, Promise.all(Array.from({ length: 24 }, () => { const i = Math.floor(random() * operations.length); return operations[i]!().then(() => void (worked[i] = worked[i]! + 1), told); })));
      }
      await within(8_000, "the shutdown", pipeline.shutdown());
      expect(deadlocks).toEqual([]);
      // Each of them really ran. `abort` alone may not: a stub's stage ends before anybody aborts it.
      expect(worked.filter((n, i) => n === 0 && i !== ABORT)).toEqual([]);
    } catch (error) {
      throw new Error(`pool stress failed with POOL_STRESS_SEED=${seed}: ${error instanceof Error ? error.message : String(error)}`, { cause: error });
    }
  }, 60_000);
});
