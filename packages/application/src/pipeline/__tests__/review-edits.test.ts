// Pipeline.decide with `edits`: a person's changes are merged over the gate's drafted PR review, under the check that the gate is still the open one.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { previewOn } from "@hardness/testing/policies";
import { freshTestDatabase } from "@hardness/testing/database";

import { Pipeline } from "../pipeline.ts";
import { StubStages } from "../stages/stubs.ts";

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

const drafted = { event: "COMMENT", body: "drafted", comments: [{ path: "a.ts", line: 3, side: "RIGHT", body: "first" }], acknowledged: [{ threadId: "T", recordId: "r" }], headSha: "abc" };
const atGate = async () => {
  stubs.plan("test_design", { outcome: "pass", requested: [{ kind: "pr_review_post", target: "https://github.com/o/a/pull/1", payload: drafted }], detail: { brief: "b", risk: { level: "low", scores: {} } } });
  const task = await pipeline.createTask({ title: "Review" });
  await pipeline.start(task.id);
  return task.id;
};
const payload = async (id: string) => ((await pipeline.approvals(id)).find((a) => a.kind === "awaiting_approval")!.requested as { actions: Array<{ payload: unknown }> }).actions[0]!.payload;

describe("Pipeline.decide with edits", () => {
  it("posts the merged review and keeps headSha and acknowledged as drafted", async () => {
    const id = await atGate();
    await pipeline.decide(id, "approved", undefined, undefined, { edits: { event: "REQUEST_CHANGES", body: "no" } });
    expect(await payload(id)).toEqual({ ...drafted, event: "REQUEST_CHANGES", body: "no" });
  });

  it("refuses edits with a send back, and a stale gate changes nothing", async () => {
    const id = await atGate();
    await expect(pipeline.decide(id, "sent_back", undefined, undefined, { edits: { body: "x" } })).rejects.toMatchObject({ code: "edits_need_approval" });
    await expect(pipeline.decide(id, "approved", undefined, undefined, { gate: "gone", edits: { body: "x" } })).rejects.toMatchObject({ name: "StaleGateError" });
    expect(await payload(id)).toEqual(drafted);
  });
});
