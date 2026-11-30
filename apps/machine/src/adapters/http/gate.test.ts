// `gate` on `POST /tasks/:id/decision`: the id of the gate the client showed. A decision on a gate that is no longer the open one
// is `409 stale_gate` and changes nothing; with no `gate`, a decision answers whatever is open, as it always did.
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { Pipeline } from "../../application/pipeline.ts";
import { StubStages } from "../../application/stages/stubs.ts";
import { freshTestDatabase } from "../../test/database.ts";
import { previewOn } from "../../test/policies.ts";
import { createApp } from "./app.ts";
import { Bus } from "./bus.ts";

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
  pipeline = new Pipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
});

const app = () => createApp({ db, pipeline, bus: new Bus() });
const decide = async (id: string, body: Record<string, unknown>) => {
  const response = await app().request(`/tasks/${id}/decision`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
  return { status: response.status, body: (await response.json()) as Record<string, any> };
};
/** The gate's id as the task is served (`GET /tasks/{id}`: `task.gate.id`). */
const served = async (id: string): Promise<string> => ((await (await app().request(`/tasks/${id}`)).json()) as Record<string, any>).task.gate.id;
const atPlanGate = async () => {
  const task = await pipeline.createTask({ title: "Login", criteria: ["c1"] });
  await pipeline.start(task.id);
  return task.id;
};
const open = async (id: string) => (await pipeline.approvals(id)).filter((a) => a.decision === null).map((a) => a.id);

describe("POST /tasks/:id/decision with a gate", () => {
  it("decides the gate it names", async () => {
    const id = await atPlanGate();
    expect(await decide(id, { decision: "approved", gate: await served(id) })).toMatchObject({ status: 200 });
  });

  it("refuses a gate that is no longer the open one, whatever the decision, and changes nothing", async () => {
    const id = await atPlanGate();
    const old = await served(id);
    await decide(id, { decision: "sent_back", reason: "again", gate: old });
    const now = await served(id);
    expect(now).not.toBe(old);
    const events = (await pipeline.events(id)).length;
    for (const decision of ["approved", "sent_back", "changes_requested", "rejected"]) {
      expect(await decide(id, { decision, reason: "x", gate: old }), decision).toMatchObject({ status: 409, body: { error: "stale_gate", message: expect.any(String) } });
    }
    expect(await open(id)).toEqual([now]);
    expect((await pipeline.events(id)).length).toBe(events);
  });

  it("says stale, not an invalid transition, when no gate is open any more", async () => {
    const id = await atPlanGate();
    const old = await served(id);
    await decide(id, { decision: "rejected", gate: old });
    expect(await decide(id, { decision: "approved", gate: old })).toMatchObject({ status: 409, body: { error: "stale_gate" } });
  });

  it("checks the gate again under the task's lock, so a gate replaced meanwhile is not answered", async () => {
    const id = await atPlanGate();
    const old = await served(id);
    // Two decisions on the same gate at once: the one that loses finds another gate open.
    const got = await Promise.all([decide(id, { decision: "sent_back", reason: "a", gate: old }), decide(id, { decision: "sent_back", reason: "b", gate: old })]);
    expect(got.map((g) => g.status).sort()).toEqual([200, 409]);
    expect(got.find((g) => g.status === 409)!.body.error).toBe("stale_gate");
  });

  it("answers whatever is open when no gate is named", async () => {
    const id = await atPlanGate();
    expect(await decide(id, { decision: "approved" })).toMatchObject({ status: 200 });
  });
});
