// A task snapshot (`GET /tasks`, `GET /tasks/:id`, `task.updated` and the replay) says what the
// last stage said and what the gate asks, so a client back from sleep needs no GET per task.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { Task } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { previewOn } from "@hardness/testing/policies";

import { Pipeline } from "@hardness/application/pipeline";
import { StubStages } from "@hardness/application/pipeline";
import { freshTestDatabase } from "@hardness/testing/database";
import { createApp } from "../../../app.ts";
import { Bus } from "../../../bus.ts";

let db: DataSource;
const stubs = new StubStages();
let pipeline: Pipeline;

beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks cascade");
  stubs.reset();
  pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
});

const app = () => createApp({ db, pipeline, bus: new Bus() });
const one = async (id: string) => ((await (await app().request(`/tasks/${id}`)).json()) as { task: Task }).task;
const all = async () => (await (await app().request("/tasks")).json()) as Task[];

describe("a task snapshot's lastRun and gate", () => {
  it("are null for a task nothing ran on", async () => {
    const task = await pipeline.createTask({ title: "Login" });
    expect(await one(task.id)).toMatchObject({ lastRun: null, gate: null });
    expect((await all())[0]).toMatchObject({ lastRun: null, gate: null });
  });

  it("carry the stage's summary and the plan the gate asks you to approve, in one task and in the list", async () => {
    stubs.plan("test_design", { outcome: "pass", detail: { summary: "Adds an error to the login form", brief: "b", confidence: "high" } });
    const task = await pipeline.createTask({ title: "Login" });
    await pipeline.start(task.id);
    const snapshot = await one(task.id);
    expect(snapshot.lastRun).toEqual({ stage: "test_design", engine: null, outcome: "pass", summary: "Adds an error to the login form", at: expect.any(String) });
    expect(snapshot.gate).toEqual({ id: expect.any(String), state: "awaiting_approval", requested: expect.objectContaining({ summary: "Adds an error to the login form", brief: "b" }) });
    expect((await all())[0]).toMatchObject({ lastRun: snapshot.lastRun, gate: snapshot.gate });
  });

  it("cut a long summary to 2000 characters, and drop the gate once it is answered", async () => {
    stubs.plan("test_design", { outcome: "pass", detail: { summary: "x".repeat(5000) } });
    const task = await pipeline.createTask({ title: "Login" });
    await pipeline.start(task.id);
    expect((await one(task.id)).lastRun?.summary).toHaveLength(2000);
    await pipeline.decide(task.id, "approved");
    const after = await one(task.id);
    // The stubs carry the approved plan through to the shipping gate.
    expect(after.state).toBe("awaiting_ship");
    expect(after.lastRun?.stage).toBe("evidence");
    expect(after.gate?.state).toBe("awaiting_ship");
  });

  it("show a failed stage's error when it said nothing else", async () => {
    stubs.plan("triage", { outcome: "fail", detail: { error: "no repo" } });
    const task = await pipeline.createTask({ title: "Login" });
    await pipeline.start(task.id);
    expect(await one(task.id)).toMatchObject({ state: "escalated", lastRun: { stage: "triage", outcome: "fail", summary: "no repo" }, gate: { state: "escalated" } });
  });

  it("ride on the replayed task.updated too", async () => {
    stubs.plan("test_design", { outcome: "pass", detail: { summary: "s" } });
    const task = await pipeline.createTask({ title: "Login" });
    await pipeline.start(task.id);
    const response = await app().request("/events?since=0");
    const reader = response.body!.getReader();
    let text = "";
    while (!text.includes("event: ready")) text += new TextDecoder().decode((await reader.read()).value);
    await reader.cancel();
    const updated = JSON.parse(/event: task.updated\ndata: (.*)/.exec(text)![1]!) as { task: Task };
    expect(updated.task).toMatchObject({ lastRun: { stage: "test_design", summary: "s" }, gate: { state: "awaiting_approval" } });
  });
});

describe("a task snapshot's classification", () => {
  it("is what intake stored from triage_signals, in one task and in the list; null on a task intake did not classify", async () => {
    const classification = { kind: "bug", area: "board", ready: true, size: 1, confidence: 0.85, at: "2026-11-03T12:00:00.000Z", model: "typesafe-ai/jev" };
    const classified = await pipeline.createTask({ title: "Board crashes", classification });
    const plain = await pipeline.createTask({ title: "Login" });
    expect((await one(classified.id)).classification).toEqual(classification);
    expect((await one(plain.id)).classification).toBeNull();
    expect((await all()).map((t) => t.classification)).toEqual([classification, null]);
  });
});

describe("GET /tasks/:id carries the ship view", () => {
  const detail = async (id: string, shipView?: (taskId: string) => Promise<unknown>) => {
    const res = await createApp({ db, pipeline, bus: new Bus(), ...(shipView ? { shipView: shipView as never } : {}) }).request(`/tasks/${id}`);
    return (await res.json()) as { ship?: unknown };
  };

  it("is null with no ship reader, and null for a card the reader knows nothing about", async () => {
    const task = await pipeline.createTask({ title: "Login" });
    expect((await detail(task.id)).ship).toBeNull();
    expect((await detail(task.id, async () => null)).ship).toBeNull();
  });

  it("is what the reader gives for the card's id", async () => {
    const task = await pipeline.createTask({ title: "Login" });
    const seen: string[] = [];
    // A whole ShipView, as the watch answers it, so the answer fits the route's documented schema.
    const ship = { pr: { slug: "o/a", number: 3, url: "https://github.com/o/a/pull/3" }, head: "abc1234", ready: true, checklist: [{ id: "ci", ok: true, detail: "green" }], autoMerge: { allowed: false, reason: "a person merges this repository's PRs" }, review: { required: null, by: null }, fixRounds: 0, queued: false, quietSince: null, lastEvent: null, at: null };
    const out = await detail(task.id, async (id) => (seen.push(id), ship));
    expect(seen).toEqual([task.id]);
    expect(out.ship).toMatchObject({ ready: true, pr: { number: 3 } });
  });
});
