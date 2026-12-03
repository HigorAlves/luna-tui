// The jobs' store: the same rules over Postgres and in memory.
import { randomUUID } from "node:crypto";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import type { JobStore } from "@hardness/application/ops";
import { freshTestDatabase } from "@hardness/testing/database";
import { memoryJobStore } from "@hardness/testing/memory-jobs";
import { PgJobStore } from "../job-store.ts";
import { AddJobs1795710000000 } from "../../migrations/1795710000000-AddJobs.ts";
import { MIGRATIONS } from "../../migrations/index.ts";

let db: DataSource;
const migrate = async (way: "up" | "down") => {
  const runner = db.createQueryRunner();
  await new AddJobs1795710000000()[way](runner);
  await runner.release();
};
beforeAll(async () => {
  db = await freshTestDatabase();
  if (!MIGRATIONS.includes(AddJobs1795710000000)) await migrate("up");
});
afterAll(async () => {
  await db.destroy();
});

const AT = new Date("2026-12-01T10:00:00Z");
const later = (s: number) => new Date(AT.getTime() + s * 1000);

describe.each<[string, () => Promise<JobStore>]>([
  ["Postgres", async () => (await db.query("truncate jobs"), new PgJobStore(db))],
  ["memory", async () => memoryJobStore()],
])("%s", (_, fresh) => {
  let store: JobStore;
  beforeEach(async () => {
    store = await fresh();
  });
  const make = (at = AT) => store.insert({ id: randomUUID(), kind: "design_spec", at });

  it("keeps a job from queued to its end, and changes it only from the state named", async () => {
    const job = await make();
    expect(job).toEqual({ id: job.id, kind: "design_spec", state: "queued", createdAt: AT.toISOString(), startedAt: null, finishedAt: null, error: null, result: null });
    expect(await store.update(job.id, ["running"], { state: "done" })).toBeNull();
    expect(await store.update(job.id, ["queued"], { state: "running", startedAt: later(1) })).toMatchObject({ state: "running", startedAt: later(1).toISOString() });
    const done = await store.update(job.id, ["running"], { state: "done", finishedAt: later(2), result: { kind: "spec", list: [1, "two"] } });
    expect(done).toMatchObject({ state: "done", finishedAt: later(2).toISOString(), result: { kind: "spec", list: [1, "two"] }, error: null });
    expect(await store.get(job.id)).toEqual(done);
    expect(await store.update(job.id, ["running"], { state: "failed", error: { error: "e", message: "m" } })).toBeNull();
    const failed = await make();
    expect(await store.update(failed.id, ["queued"], { state: "failed", error: { error: "e", message: "m" } })).toMatchObject({ error: { error: "e", message: "m" }, result: null });
    expect(await store.get(randomUUID())).toBeNull();
    expect(await store.get("not-an-id")).toBeNull();
  });

  it("lists what was made since, newest first, and forgets what is old", async () => {
    const [a, b, c] = [await make(AT), await make(later(10)), await make(later(20))];
    expect((await store.list(AT)).map((j) => j.id)).toEqual([c.id, b.id]);
    await store.prune(later(15));
    expect(await store.get(a.id)).toBeNull();
    expect((await store.list(later(-1))).map((j) => j.id)).toEqual([c.id]);
  });

  it("fails what a stopped machine left, and nothing that ended", async () => {
    const [queued, running, done] = [await make(), await make(), await make()];
    await store.update(running.id, ["queued"], { state: "running" });
    await store.update(done.id, ["queued"], { state: "done", result: 1 });
    expect((await store.failLeft(later(5), { error: "interrupted", message: "m" })).sort()).toEqual([queued.id, running.id].sort());
    expect(await store.get(running.id)).toMatchObject({ state: "failed", error: { error: "interrupted" }, finishedAt: later(5).toISOString() });
    expect(await store.get(done.id)).toMatchObject({ state: "done", result: 1 });
    expect(await store.failLeft(later(6), { error: "interrupted", message: "m" })).toEqual([]);
  });
});

it("the migration goes back", async () => {
  await migrate("down");
  await migrate("up");
});
