// `gate` on `POST /tasks/:id/decision`: the id of the gate the client showed. A decision on a gate that is no longer the open one
// is `409 stale_gate` and changes nothing; with no `gate`, a decision answers whatever is open, as it always did.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { Pipeline } from "@hardness/application/pipeline";
import { StubStages } from "@hardness/application/pipeline";
import { freshTestDatabase } from "@hardness/testing/database";
import { previewOn } from "@hardness/testing/policies";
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

describe("a PR review's draft sent back", () => {
  const verdict = { outcome: "pass" as const, detail: { reason: "verdict" } };
  /** A review task at "post the verdict?", and what each run of the reviewer was handed. */
  async function atVerdict() {
    const handed: Array<Array<{ decision: string | null; reason: string | null }>> = [];
    pipeline = new TestPipeline(db, (stage) => async (context) => {
      if (stage === "reviewing") handed.push(context.approvals.map((a) => ({ decision: a.decision, reason: a.reason })));
      return stubs.runnerFor(stage)(context);
    }, { inline: true, policies: previewOn, hasConfig: () => true });
    stubs.plan("reviewing", verdict, verdict);
    const task = await pipeline.createTask({ title: "PR #7", route: "review", source: { kind: "github_pr", repo: "o/a", number: 7, url: "https://github.com/o/a/pull/7", headRef: "feat/7", baseRef: "main" } });
    await pipeline.start(task.id);
    expect((await pipeline.get(task.id)).state).toBe("awaiting_ship");
    return { id: task.id, handed };
  }

  it("with a note, goes back to reviewing, and the reviewer is given the note", async () => {
    for (const body of [{ reason: "drop the nit" }, { comment: "drop the nit" }, { reason: "  ", comment: "drop the nit" }]) {
      const { id, handed } = await atVerdict();
      const gate = await served(id);
      expect(await decide(id, { decision: "sent_back", ...body }), JSON.stringify(body)).toMatchObject({ status: 200 });
      expect(handed).toHaveLength(2);
      expect(handed[1]!.at(-1)).toEqual({ decision: "sent_back", reason: "drop the nit" });
      // The new draft waits at a gate of its own, so the old one is stale.
      expect((await pipeline.get(id)).state).toBe("awaiting_ship");
      expect(await served(id)).not.toBe(gate);
    }
  });

  it("stops the card for you, with the reason, when the draft cannot be written again", async () => {
    const { id } = await atVerdict();
    stubs.reset();
    stubs.plan("reviewing", { outcome: "escalated", detail: { reason: "the card could not be moved to the PR's current head" } });
    expect(await decide(id, { decision: "sent_back", reason: "again" })).toMatchObject({ status: 200, body: { state: "escalated", reason: "the card could not be moved to the PR's current head" } });
  });

  it("stops the card with GitHub's words when the verdict's post is refused, and an approval tries again", async () => {
    const { id } = await atVerdict();
    stubs.plan("shipping", { outcome: "escalated", detail: { reason: "the review of abc1234 was not posted: 422" } });
    expect(await decide(id, { decision: "approved", gate: await served(id) })).toMatchObject({ status: 200, body: { state: "escalated", reason: "the review of abc1234 was not posted: 422" } });
    expect(await decide(id, { decision: "approved", gate: await served(id) })).toMatchObject({ status: 200, body: { state: "pr_watch" } });
  });

  /** A review whose approval was refused because the PR moved: escalated, from shipping. */
  async function refused() {
    const got = await atVerdict();
    stubs.plan("shipping", { outcome: "escalated", detail: { escalation: "head_moved", reason: "the PR moved from abc1234 to def5678" } });
    await decide(got.id, { decision: "approved" });
    return got;
  }
  const view = async (id: string) => ((await (await app().request(`/tasks/${id}`)).json()) as Record<string, any>).task;

  it("serves a moved head as the open gate's escalation, and an approval retries the post", async () => {
    const { id } = await refused();
    expect(await view(id)).toMatchObject({ state: "escalated", reason: "the PR moved from abc1234 to def5678", gate: { state: "escalated", requested: { escalation: "head_moved" } } });
    stubs.plan("shipping", { outcome: "escalated", detail: { escalation: "head_moved", reason: "still moved" } });
    expect(await decide(id, { decision: "approved", gate: await served(id) })).toMatchObject({ status: 200, body: { state: "escalated", reason: "still moved" } });
  });

  it("sent back there, with or without a comment, reviews again to a new draft and posts nothing", async () => {
    for (const body of [{}, { comment: "check the new commit" }]) {
      const { id, handed } = await refused();
      const posts = (await pipeline.stageRuns(id)).filter((r) => r.stage === "shipping").length;
      expect(await decide(id, { decision: "sent_back", gate: await served(id), ...body }), JSON.stringify(body)).toMatchObject({ status: 200, body: { state: "awaiting_ship" } });
      expect(handed).toHaveLength(2);
      expect(handed[1]!.at(-1)).toEqual({ decision: "sent_back", reason: body.comment ?? null });
      expect((await pipeline.stageRuns(id)).filter((r) => r.stage === "shipping")).toHaveLength(posts);
      expect((await view(id)).gate.state).toBe("awaiting_ship");
    }
  });

  it("with none, drops the draft and keeps watching the PR", async () => {
    for (const body of [{}, { reason: null }, { reason: "   " }, { comment: "" }]) {
      const { id, handed } = await atVerdict();
      expect(await decide(id, { decision: "sent_back", ...body }), JSON.stringify(body)).toMatchObject({ status: 200, body: { state: "pr_watch" } });
      expect(handed).toHaveLength(1);
    }
  });
});
