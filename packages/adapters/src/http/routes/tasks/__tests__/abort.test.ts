// `POST /tasks/:id/abort`: a running stage stops for any task. A task at a gate is a 409.
import { TestPipeline } from "@hardness/testing/pipeline";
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

const abort = async (id: string) => {
  const response = await createApp({ db, pipeline, bus: new Bus() }).request(`/tasks/${id}/abort`, { method: "POST" });
  return { status: response.status, body: (await response.json()) as Record<string, unknown> };
};
const atPlanGate = async () => {
  const task = await pipeline.createTask({ title: "Login", source: null });
  await pipeline.start(task.id);
  expect((await pipeline.get(task.id)).state).toBe("awaiting_approval");
  return task.id;
};

describe("POST /tasks/:id/abort at a gate", () => {
  it("is still a 409 for a board task at a gate, which stays there", async () => {
    const id = await atPlanGate();
    expect(await abort(id)).toMatchObject({ status: 409, body: { error: "invalid_transition" } });
    expect(await pipeline.get(id)).toMatchObject({ state: "awaiting_approval" });
    expect((await pipeline.approvals(id)).map((a) => a.decision)).toEqual([null]);
  });
});
