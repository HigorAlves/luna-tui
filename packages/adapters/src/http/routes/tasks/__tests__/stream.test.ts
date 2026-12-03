// `GET /events` with RFC 0015's additions over a real database: entities on the tasks' cursor, `reset`
// before `ready`, the areas filter, and the cursor a full read starts from.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { DataSource } from "typeorm";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { Pipeline } from "@hardness/application/pipeline";
import { StubStages } from "@hardness/application/pipeline";
import { freshTestDatabase } from "@hardness/testing/database";
import { labelTable, putLabel } from "@hardness/testing/entities";
import { type SseMessage, sse, until } from "@hardness/testing/sse";
import { pruneTombstones } from "@adapters/persistence/prune.ts";
import { createApp } from "../../../app.ts";
import { Bus } from "../../../bus.ts";

let db: DataSource;
let pipeline: Pipeline;
let bus: Bus;
const open: Array<() => Promise<void>> = [];

beforeAll(async () => {
  db = await freshTestDatabase();
  await labelTable(db);
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks, task_tombstones, changes, test_labels cascade");
  await db.query("update stream_state set pruned_seq = 0");
  bus = new Bus();
  pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true });
});
afterEach(async () => {
  await Promise.all(open.splice(0).map((close) => close()));
});

const app = () => createApp({ db, pipeline, bus });
const listen = (path: string): SseMessage[] => {
  const stream = sse(() => app().request(path));
  open.push(stream.close);
  return stream.messages;
};
const ready = (messages: SseMessage[]) => messages.some((m) => m.event === "ready");
const prune = async () => {
  await db.query("update task_tombstones set deleted_at = now() - interval '31 days'");
  await db.query("update changes set at = now() - interval '31 days'");
  await pruneTombstones(db);
};

describe("entities over GET /events", () => {
  it("replays them with the tasks, then streams one once poked, with the value read from the database", async () => {
    const task = await pipeline.createTask({ title: "a" });
    await putLabel(db, "l1", "bug");
    const messages = listen("/events?since=0");
    await until(() => ready(messages), "ready");
    expect(messages.map((m) => m.event)).toEqual(["task.updated", "entity.updated", "ready"]);
    expect(messages[1]).toMatchObject({ entity: "label", id: "l1", value: { name: "bug" } });
    await db.query("delete from test_labels where id = 'l1'");
    bus.publish({ type: "entity.deleted", entity: "label", id: "l1", seq: Number((await db.query("select seq from changes"))[0].seq) });
    await until(() => messages.some((m) => m.event === "entity.deleted"), "the deletion");
    void task;
  });

  it("passes them under source=, which filters tasks alone, and leaves them out of areas=tasks", async () => {
    await pipeline.createTask({ title: "a" });
    await putLabel(db, "l1", "bug");
    const sourced = listen("/events?since=0&source=notch");
    await until(() => ready(sourced), "ready");
    expect(sourced.map((m) => m.event)).toEqual(["entity.updated", "ready"]);
    const tasks = listen("/events?since=0&areas=tasks,runs");
    await until(() => ready(tasks), "ready");
    expect(tasks.map((m) => m.event)).toEqual(["task.updated", "ready"]);
  });

  it("is 400 for an area that does not exist", async () => {
    const response = await app().request("/events?areas=tasks,planets");
    expect(response.status).toBe(400);
    expect(await response.json()).toMatchObject({ error: "invalid_request" });
  });
});

describe("reset over GET /events", () => {
  it("comes before ready in place of the replay once a needed deletion was pruned, and a stream from its seq gets no second one", async () => {
    const a = await pipeline.createTask({ title: "a" });
    const since = await pipeline.lastSeq();
    await pipeline.delete(a.id);
    await pipeline.createTask({ title: "b" });
    await prune();
    const messages = listen(`/events?since=${since}`);
    await until(() => ready(messages), "ready");
    expect(messages.map((m) => m.event)).toEqual(["reset", "ready"]);
    expect(messages[0]).toMatchObject({ reason: "pruned", seq: await pipeline.lastSeq() });
    const again = listen(`/events?since=${messages[0]!.seq as number}`);
    await until(() => ready(again), "ready");
    expect(again.map((m) => m.event)).toEqual(["ready"]);
  });

  it("is sent to a cursor ahead of the sequence", async () => {
    await pipeline.createTask({ title: "a" });
    const last = await pipeline.lastSeq();
    const messages = listen(`/events?since=${last + 1000}`);
    await until(() => ready(messages), "ready");
    expect(messages).toMatchObject([{ event: "reset", reason: "ahead", seq: last }, { event: "ready" }]);
  });
});

describe("X-Luna-Seq on GET /tasks", () => {
  it("is the last number, not the newest row's, so a stream from it never resets after a prune", async () => {
    await pipeline.createTask({ title: "keep" });
    const gone = await pipeline.createTask({ title: "gone" });
    await pipeline.delete(gone.id);
    await prune();
    const response = await app().request("/tasks");
    const seq = Number(response.headers.get("x-luna-seq"));
    const [newest] = (await response.json()) as Array<{ seq: number }>;
    expect(seq).toBeGreaterThan(newest!.seq);
    const messages = listen(`/events?since=${seq}`);
    await until(() => ready(messages), "ready");
    expect(messages.map((m) => m.event)).toEqual(["ready"]);
  });
});
