// A ticket's numbers (RFC 0015): per column, kept still by a write nobody sees, stamped by a touch, and
// announced on commit, whoever wrote the row.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { StaleSeqError } from "@hardness/domain/tasks";
import { Pipeline } from "@hardness/application/pipeline";
import { StubStages } from "@hardness/application/pipeline";
import { TEST_DATABASE_URL, freshTestDatabase } from "@hardness/testing/database";
import { until } from "@hardness/testing/sse";
import { createApp } from "@adapters/http/app.ts";
import { Bus } from "@adapters/http/bus.ts";
import { ChangeFeed } from "@adapters/http/change-feed.ts";
import { toTask } from "@adapters/http/serialize.ts";
import { listenTo } from "../../listen.ts";
import { PgTaskStore } from "../task-store.ts";

let db: DataSource;
let store: PgTaskStore;
let pipeline: Pipeline;

beforeAll(async () => {
  db = await freshTestDatabase();
  store = new PgTaskStore(db);
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks, task_tombstones cascade");
  pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true });
});
const newTask = (title = "a") => store.createTask({ title, description: "", criteria: [], repoPath: null, source: null });
const read = async (id: string) => (await store.getTask(id))!;

describe("a ticket's field numbers", () => {
  it("are none on a new row, then the number of each column's last change", async () => {
    const { id } = await newTask();
    expect((await read(id)).fieldSeq).toEqual({});
    await store.updateTask(id, { title: "b" });
    const one = await read(id);
    expect(one.fieldSeq).toEqual({ title: Number(one.seq) });
    await store.updateTask(id, { title: "b", description: "d", repoPath: "/r" });
    const two = await read(id);
    // The tickets' trigger keeps the wire names of the fields it knows beside the columns': one number, two names.
    expect(two.fieldSeq).toEqual({ title: Number(one.seq), description: Number(two.seq), repo_path: Number(two.seq), repoPath: Number(two.seq) });
  });

  it("stay with the number when a write changes nothing a client sees", async () => {
    const { id } = await newTask();
    await store.updateTask(id, { title: "b" });
    const before = await read(id);
    await store.updateTask(id, { title: "b" });
    await store.updateTask(id, { queuedAt: new Date() });
    await db.query("update tasks set updated_at = now() - interval '3 days' where id = $1", [id]);
    const after = await read(id);
    expect([after.seq, after.fieldSeq]).toEqual([before.seq, before.fieldSeq]);
  });

  it("are stamped by a touch, for the fields it names, and updated_at stays", async () => {
    const { id } = await newTask();
    const before = await read(id);
    await db.query("select task_touch($1, $2)", [id, ["labels", "due_at"]]);
    const after = await read(id);
    expect(Number(after.seq)).toBeGreaterThan(Number(before.seq));
    expect(after.fieldSeq).toEqual({ labels: Number(after.seq), due_at: Number(after.seq) });
    expect(after.updatedAt).toEqual(before.updatedAt);
    await db.query("select task_touch($1)", [id]);
    expect(Number((await read(id)).seq)).toBeGreaterThan(Number(after.seq));
  });

  it("stamp the ticket when its open gate changes, as a partial approval does", async () => {
    const { id } = await newTask();
    await db.query("insert into approvals (task_id, kind, requested) values ($1, 'awaiting_approval', '{}')", [id]);
    const opened = await read(id);
    expect(opened.fieldSeq).toMatchObject({ gate: Number(opened.seq) });
    await db.query(`update approvals set requested = '{"approvers":["ana"]}' where task_id = $1`, [id]);
    const partial = await read(id);
    expect(Number(partial.seq)).toBeGreaterThan(Number(opened.seq));
    await db.query("update approvals set requested = requested where task_id = $1", [id]);
    expect((await read(id)).seq).toBe(partial.seq);
  });
});

describe("PATCH /tasks/{id} with If-Match", () => {
  const patch = (id: string, body: unknown, seq?: number | string) =>
    createApp({ db, pipeline, bus: new Bus() }).request(`/tasks/${id}`, { method: "PATCH", body: JSON.stringify(body), headers: { "content-type": "application/json", ...(seq === undefined ? {} : { "if-match": String(seq) }) } });

  it("refuses a field that changed since (409 stale_seq, with the task as it is), and takes another field", async () => {
    const { id } = await newTask();
    const base = Number((await read(id)).seq);
    expect((await patch(id, { title: "mine" }, base)).status).toBe(200);
    const stale = await patch(id, { title: "theirs", description: "d" }, base);
    expect(stale.status).toBe(409);
    expect(await stale.json()).toMatchObject({ error: "stale_seq", message: `title changed after ${base}`, current: { id, title: "mine", description: "" } });
    expect((await patch(id, { description: "d" }, base)).status).toBe(200);
    expect(await read(id)).toMatchObject({ title: "mine", description: "d" });
  });

  it("needs no If-Match, and refuses a quoted one (400)", async () => {
    const { id } = await newTask();
    expect((await patch(id, { title: "x" })).status).toBe(200);
    expect((await patch(id, { title: "y" }, '"12"')).status).toBe(400);
  });

  it("lets exactly one of two edits made on the same number through", async () => {
    const { id } = await newTask();
    const base = Number((await read(id)).seq);
    const results = await Promise.allSettled([pipeline.update(id, { title: "one" }, base), pipeline.update(id, { title: "two" }, base)]);
    expect(results.map((r) => r.status).sort()).toEqual(["fulfilled", "rejected"]);
    expect((results.find((r) => r.status === "rejected") as PromiseRejectedResult).reason).toBeInstanceOf(StaleSeqError);
  });
});

describe("a committed change", () => {
  it("is published whoever wrote it, raw SQL too, never before it commits, and nothing is for a write nobody sees", async () => {
    const bus = new Bus();
    const said: string[] = [];
    bus.subscribe((m) => void said.push(m.type === "task.updated" ? m.task.title : m.type));
    const feed = new ChangeFeed({ bus, listen: listenTo(TEST_DATABASE_URL), lastSeq: () => store.lastSeq(), changesSince: (s) => store.changesSince(s), serialize: async (row) => toTask(row), settleMs: 5 });
    await feed.start();
    try {
      const { id } = await newTask("made");
      await until(() => said.includes("made"), "the create");
      const open = db.createQueryRunner();
      await open.connect();
      await open.startTransaction();
      await open.query("update tasks set title = 'raw' where id = $1", [id]);
      await new Promise((resolve) => setTimeout(resolve, 60));
      expect(said).not.toContain("raw");
      await open.commitTransaction();
      await open.release();
      await until(() => said.includes("raw"), "the raw update");
      await store.updateTask(id, { title: "raw" });
      await new Promise((resolve) => setTimeout(resolve, 60));
      expect(said).toEqual(["made", "raw"]);
      // The run's own messages, with no path.
      const run = await store.insertStageRun({ taskId: id, stage: "triage", attempt: 1 });
      await store.markStageRunStarted(run, { containerId: "c", inputCommit: null, engine: "claude:haiku" });
      await store.updateStageRun(run, { status: "passed", outcome: "pass", transcriptPath: "/host/path", outputCommit: null, ended: true });
      await until(() => said.includes("run.ended"), "the run's end");
      expect(said.slice(2)).toEqual(["run.started", "run.started", "run.ended"]);
      // A dropped connection is made again, and what was missed is read.
      await db.query("select pg_terminate_backend(pid) from pg_stat_activity where application_name = 'luna-stream' and datname = current_database()");
      await db.query("update tasks set title = 'missed' where id = $1", [id]);
      await until(() => said.includes("missed"), "the change made while disconnected", 5000);
    } finally {
      await feed.stop();
    }
  });
});
