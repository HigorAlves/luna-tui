// What an escalated gate says about itself when it opens: the contract's fields, filled at the one place every stop passes through.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { TaskState } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import type { Policy } from "@hardness/domain/projects";
import { freshTestDatabase } from "@hardness/testing/database";
import { PREVIEW_ON } from "@hardness/testing/policies";
import { Pipeline } from "../pipeline.ts";
import type { StageResult, StageRunner } from "@application/shared/ports.ts";
import { StubStages } from "../stages/stubs.ts";

let db: DataSource;
const stubs = new StubStages();

beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks cascade");
  stubs.reset();
});

const stop = (detail: Record<string, unknown>): StageRunner => async () => ({ outcome: "escalated", detail } satisfies StageResult);
const policiesWith = (minutes: number): { for: () => Promise<Policy> } => ({ for: async () => ({ ...PREVIEW_ON, factory: { ...PREVIEW_ON.factory, gates: { escalated: { auto_after_minutes: minutes, auto_max: 2, auto_card_max: 10 } } } }) });
const build = (implementing: StageRunner, policies: { for: () => Promise<Policy> } = policiesWith(5)) =>
  new TestPipeline(db, (stage: TaskState) => (stage === "implementing" ? implementing : stubs.runnerFor(stage)), { inline: true, policies, hasConfig: () => true, escalationDecide: { decide: null } });
async function stoppedCard(p: Pipeline) {
  const task = await p.createTask({ title: "Login" });
  await p.start(task.id);
  await p.decide(task.id, "approved");
  const gate = (await p.approvals(task.id)).find((a) => a.kind === "escalated" && a.decision === null)!;
  return { id: task.id, gate, task: await p.get(task.id) };
}

describe("the gate that opens for a stop", () => {
  it("carries the suggestion, whose fault it is and when the machine will answer, filled at once", async () => {
    const { gate } = await stoppedCard(build(stop({ escalation: "flaky_tests", reason: "the same test failed once" })));
    expect(gate.requested).toMatchObject({ reason: "the same test failed once", fault: "base", escalation: "flaky_tests" });
    expect((gate.requested.options as string[])[0]).toMatch(/^Run the failing tests again\./);
    const auto = gate.requested.auto as { at: string; action: string; attempt: number; of: number };
    expect(auto).toMatchObject({ action: "suggestion", attempt: 1, of: 2 });
    // Counted from the row's own time, five minutes on.
    expect(Math.abs(Date.parse(auto.at) - (gate.createdAt.getTime() + 5 * 60_000))).toBeLessThan(5_000);
  });

  it("says why it waits for a person where only a person answers, and gives no suggestion there", async () => {
    const { gate } = await stoppedCard(build(stop({ escalation: "design_budget", escalationFact: "design_budget", reason: "the design budget is spent" })));
    expect(gate.requested).toMatchObject({ auto: null, autoOff: expect.stringMatching(/design budget/) });
    expect(gate.requested.options ?? []).toEqual([]);
  });

  it("says the clock is off when luna.yaml turns it off", async () => {
    const { gate } = await stoppedCard(build(stop({ escalation: "flaky_tests", reason: "x" }), policiesWith(0)));
    expect(gate.requested).toMatchObject({ auto: null, autoOff: expect.stringMatching(/auto_after_minutes: 0/) });
  });

  it("replaces git's raw progress lines with the conflicting files, on the gate, the card and the event", async () => {
    const progress = "Rebasing (1/24)\rRebasing (2/24)\rRebasing (24/24)\r";
    const { gate, task, id } = await stoppedCard(build(stop({ escalation: "merge_conflict", escalationFact: "merge_conflict", reason: progress, conflicts: ["src/a.ts", "src/b.ts"] })));
    const expected = "The ui-designer's commits conflict with the implementer's in src/a.ts, src/b.ts.";
    expect(gate.requested.reason).toBe(expected);
    expect(task.reason).toBe(expected);
    const moved = (await build(stop({}), policiesWith(5)).events(id)).findLast((e) => e.kind === "transition" && e.payload.to === "escalated");
    expect(moved?.payload.reason).toBe(expected);
    // A person merges the helper's commits: the machine suggests nothing for this stop.
    expect(gate.requested.options).toEqual([]);
  });

  it("keeps a stop's own suggestion, fault, failing line and what was tried", async () => {
    const { gate } = await stoppedCard(build(stop({ escalation: "other", reason: "the agent could not install a dependency", options: ["run the install again"], fault: "environment", failing: "fetch failed", tried: ["installed twice, 30 s apart"] })));
    expect(gate.requested).toMatchObject({ options: ["run the install again"], fault: "environment", failing: "fetch failed", tried: ["installed twice, 30 s apart"] });
    expect(gate.requested.auto).toMatchObject({ action: "suggestion" });
  });

  it("gives a stop of the machine's own making (the run cap) its fields too: nothing is empty but the suggestion, which only a person could act on", async () => {
    const p = build(async () => ({ outcome: "fail" as const, detail: { error: `a different failure ${Math.random()}` } }));
    const { gate } = await stoppedCard(p);
    expect(gate.requested).toMatchObject({ fault: "change", auto: null, autoOff: expect.stringMatching(/runs/) });
  });
});
