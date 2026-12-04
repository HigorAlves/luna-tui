// `POST /tasks/:id/gate/hold`: a person asks the open escalated gate to wait, or to go back to the clock.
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
  pipeline = new TestPipeline(db, (stage) => (stage === "implementing" ? async () => ({ outcome: "escalated" as const, detail: { escalation: "flaky_tests", reason: "a test failed once" } }) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
});

const post = async (id: string, body: unknown) => {
  const response = await createApp({ db, pipeline, bus: new Bus() }).request(`/tasks/${id}/gate/hold`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
  return { status: response.status, body: (await response.json()) as Record<string, any> };
};
const escalated = async () => {
  const task = await pipeline.createTask({ title: "Login" });
  await pipeline.start(task.id);
  await pipeline.decide(task.id, "approved");
  return task.id;
};
const gate = async (id: string) => (await pipeline.approvals(id)).find((a) => a.kind === "escalated" && a.decision === null)!;

describe("POST /tasks/:id/gate/hold", () => {
  it("holds the gate (auto.held) and takes the hold off again", async () => {
    const id = await escalated();
    expect((await gate(id)).requested.auto).toMatchObject({ attempt: 1, of: 2 });
    expect((await post(id, { hold: true })).status).toBe(200);
    expect((await gate(id)).requested.auto).toMatchObject({ held: true });
    expect((await post(id, { hold: false })).status).toBe(200);
    expect((await gate(id)).requested.auto).not.toHaveProperty("held");
  });

  it("refuses a body that is not a boolean (400) and a card with no escalated gate (409)", async () => {
    const id = await escalated();
    expect((await post(id, { hold: "yes" })).status).toBe(400);
    expect((await post(id, {})).status).toBe(400);
    const other = await pipeline.createTask({ title: "Other" });
    expect(await post(other.id, { hold: true })).toMatchObject({ status: 409, body: { error: "no_escalation" } });
  });
});
