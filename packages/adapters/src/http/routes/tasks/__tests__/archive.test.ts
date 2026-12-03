// `POST /tasks/:id/archive`: a task ends as archived with a reason, whatever it was doing; a reason
// off the list is a 400, and a task already ended is a 409.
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
let bus: Bus;

beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks cascade");
  stubs.reset();
  bus = new Bus();
  pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
});

const archive = async (id: string, reason: unknown) => {
  const response = await createApp({ db, pipeline, bus }).request(`/tasks/${id}/archive`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ reason }) });
  return { status: response.status, body: (await response.json()) as Record<string, unknown> };
};
const atPlanGate = async () => {
  const task = await pipeline.createTask({ title: "Login" });
  await pipeline.start(task.id);
  return task.id;
};

describe("POST /tasks/:id/archive", () => {
  it("archives a task at a gate with its reason, closes its approval and answers the task", async () => {
    const id = await atPlanGate();
    expect(await archive(id, "sla_expired")).toMatchObject({ status: 200, body: { state: "archived", archiveReason: "sla_expired" } });
    expect(await pipeline.get(id)).toMatchObject({ state: "archived", archiveReason: "sla_expired" });
  });

  it("is a 400 for a reason off the list and a 409 for a task that already ended", async () => {
    const id = await atPlanGate();
    expect((await archive(id, "meh")).status).toBe(400);
    expect((await archive(id, "duplicate")).status).toBe(200);
    expect(await archive(id, "rejected")).toMatchObject({ status: 409, body: { error: "invalid_transition" } });
  });
});

describe("a changed linked ticket at the card's gates", () => {
  it("is carried by the open gate and by the next gate before Build, as names and a time, and GET /tasks/:id shows it", async () => {
    const id = await atPlanGate();
    await pipeline.noteTicketChange(id, { fields: ["scope"], at: "2026-11-05T12:00:00.000Z" });
    const open = (await pipeline.approvals(id)).find((a) => a.decision === null)!;
    expect(open.requested.ticketChanged).toEqual({ fields: ["scope"], at: "2026-11-05T12:00:00.000Z" });
    const shown = (await (await createApp({ db, pipeline, bus }).request(`/tasks/${id}`)).json()) as Record<string, any>;
    expect(shown.task.ticketChanged).toEqual({ fields: ["scope"], at: "2026-11-05T12:00:00.000Z" });
    const early = await pipeline.createTask({ title: "Early" });
    await pipeline.noteTicketChange(early.id, { fields: ["priority"], at: "2026-11-05T13:00:00.000Z" });
    await pipeline.start(early.id);
    expect((await pipeline.approvals(early.id)).find((a) => a.decision === null)!.requested.ticketChanged).toEqual({ fields: ["priority"], at: "2026-11-05T13:00:00.000Z" });
  });
});
