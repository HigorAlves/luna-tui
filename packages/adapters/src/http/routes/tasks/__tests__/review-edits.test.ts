// A person edits the review the machine drafted before approving it: `POST /tasks/:id/decision` with `edits` merges them over the gate's `pr_review_post` action.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { previewOn } from "@hardness/testing/policies";

import { Pipeline, StubStages } from "@hardness/application/pipeline";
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

const decide = async (id: string, body: Record<string, unknown>) => {
  const response = await createApp({ db, pipeline, bus: new Bus() }).request(`/tasks/${id}/decision`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
  return { status: response.status, body: (await response.json()) as Record<string, any> };
};
const drafted = {
  event: "COMMENT",
  body: "drafted",
  comments: [{ path: "a.ts", line: 3, side: "RIGHT", body: "first" }, { path: "b.ts", line: 9, side: "RIGHT", body: "second" }],
  threadReplies: [{ threadId: "T1", body: "reply", resolve: false, by: "decision", settleRecord: "rec1" }],
  acknowledged: [{ threadId: "T2", recordId: "rec2" }],
  headSha: "abc123",
};
const atGate = async (actions: unknown[] = [{ kind: "pr_review_post", target: "https://github.com/o/a/pull/1", payload: drafted }]) => {
  stubs.plan("test_design", { outcome: "pass", requested: actions as never, detail: { brief: "b", risk: { level: "low", scores: {} } } });
  const task = await pipeline.createTask({ title: "Review" });
  await pipeline.start(task.id);
  return task.id;
};
const open = async (id: string) => (await pipeline.approvals(id)).find((a) => a.decision === null)!;
const posted = async (id: string) => ((await pipeline.approvals(id)).find((a) => a.kind === "awaiting_approval")!.requested as any).actions[0].payload;

describe("POST /tasks/:id/decision with edits", () => {
  it("merges the edits over the drafted review, keeps what a person cannot edit, and records the edit", async () => {
    const id = await atGate();
    const gate = await open(id);
    const edits = { event: "APPROVE", body: "looks good", comments: [{ path: "a.ts", line: 3, body: "changed" }], threadReplies: [{ threadId: "T1", body: "edited reply", resolve: true }] };
    expect(await decide(id, { decision: "approved", approval: gate.id, edits })).toMatchObject({ status: 200 });
    expect(await posted(id)).toEqual({
      event: "APPROVE",
      body: "looks good",
      comments: [{ path: "a.ts", line: 3, side: "RIGHT", body: "changed" }],
      threadReplies: [{ threadId: "T1", body: "edited reply", resolve: true, by: "decision", settleRecord: "rec1" }],
      acknowledged: drafted.acknowledged,
      headSha: "abc123",
    });
    expect((await pipeline.events(id)).filter((e) => e.kind === "review.edited").map((e) => e.payload)).toEqual([{ parts: ["event", "body", "comments", "threadReplies"] }]);
  });

  it("leaves a part that is not in edits as drafted", async () => {
    const id = await atGate();
    expect((await decide(id, { decision: "approved", edits: { body: "only this" } })).status).toBe(200);
    expect(await posted(id)).toEqual({ ...drafted, body: "only this" });
  });

  it("is refused with a decision other than approved, with no review to edit, with an unknown thread, and with a field it does not know", async () => {
    const id = await atGate();
    expect(await decide(id, { decision: "sent_back", edits: { body: "x" } })).toMatchObject({ status: 400, body: { error: "edits_need_approval" } });
    expect(await decide(id, { decision: "approved", edits: { threadReplies: [{ threadId: "NOPE", body: "x", resolve: false }] } })).toMatchObject({ status: 400, body: { error: "unknown_thread" } });
    expect((await decide(id, { decision: "approved", edits: { headSha: "evil" } })).status).toBe(400);
    expect((await decide(id, { decision: "approved", edits: { comments: Array.from({ length: 16 }, () => ({ path: "a", line: 1, body: "x" })) } })).status).toBe(400);
    expect((await pipeline.approvals(id)).find((a) => a.decision === null)).toBeDefined();
    const plain = await atGate([]);
    expect(await decide(plain, { decision: "approved", edits: { body: "x" } })).toMatchObject({ status: 409, body: { error: "no_review_to_edit" } });
  });

  it("keeps the stale_gate check and changes nothing when the gate is gone", async () => {
    const id = await atGate();
    const gate = await open(id);
    expect(await decide(id, { decision: "approved", approval: "not-the-gate", edits: { body: "x" } })).toMatchObject({ status: 409, body: { error: "stale_gate" } });
    expect(await open(id)).toMatchObject({ id: gate.id });
    expect(await posted(id)).toEqual(drafted);
  });
});
