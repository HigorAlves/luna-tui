import { TestPipeline } from "@hardness/testing/pipeline";
import { join } from "node:path";
import { PREVIEW_ON, previewOn } from "@hardness/testing/policies";

import { type TaskState } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { StubStages } from "../stages/stubs.ts";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { DecisionTruth } from "@application/agents/decision-truth.ts";
import { TransitionError } from "@hardness/domain/tasks";
import type { StageRunner } from "@application/shared/ports.ts";
import { PgTaskStore } from "@hardness/testing/adapters/persistence";
import { freshTestDatabase } from "@hardness/testing/database";
import { ApproverRequiredError, OutsideApproverRequiredError, Pipeline, RejectNotAllowedError, SameApproverError } from "../pipeline.ts";
import { gitPort } from "@hardness/testing/adapters/git";
import type { CloseReport } from "../close-task.ts";
import { readsSlackText } from "../task-scope.ts";
import { type Telemetry, noTelemetry } from "@application/agents/telemetry.ts";
import { recordingTelemetry } from "./pipeline-fixture.ts";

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
  // The last test's loops may still be writing events (a queued task claimed as the test ended);
  // truncating under them deadlocks. Wind them down first.
  await pipeline?.shutdown();
  await db.query("truncate tasks cascade");
  stubs.reset();
  pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
});

/** A ticket in Intake (draft), ready for `pipeline.start()` to run triage. */
const newTask = () => pipeline.createTask({ title: "Login page", criteria: ["Bad password shows an error"] });

/** Starts a task and approves the one plan gate (after triage and the plan stage), which reaches the implementer. */
async function startAndApprove(id: string) {
  await pipeline.start(id);
  return pipeline.decide(id, "approved");
}

const stagesRun = async (id: string): Promise<TaskState[]> =>
  (await pipeline.stageRuns(id)).map((run) => run.stage);

describe("approvers", () => {
  const atGate = async (level: "low" | "high") => {
    stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", risk: { level, scores: {} } } });
    const task = await newTask();
    await pipeline.start(task.id);
    return task.id;
  };

  it("keeps the approver's name on any approval, and approves a plan that is not High risk at once", async () => {
    const id = await atGate("low");
    expect((await pipeline.decide(id, "approved", undefined, undefined, { approver: "ana" })).state).toBe("awaiting_ship");
    expect((await pipeline.approvals(id))[0]).toMatchObject({ decision: "approved", response: { approver: "ana" } });
  });

  it("holds a High-risk plan for a second, distinct name; the first is on the gate as 1 of 2", async () => {
    const id = await atGate("high");
    const held = await pipeline.decide(id, "approved", undefined, undefined, { approver: "ana" });
    expect(held.state).toBe("awaiting_approval");
    const [gate] = await pipeline.approvals(id);
    expect(gate).toMatchObject({ decision: null, requested: { approvers: ["ana"], risk: { level: "high" } } });
    expect((await pipeline.events(id)).filter((e) => e.kind === "approval.partial")).toHaveLength(1);

    const done = await pipeline.decide(id, "approved", "ok", undefined, { approver: "bo" });
    expect(done.state).toBe("awaiting_ship");
    expect((await pipeline.approvals(id))[0]).toMatchObject({ decision: "approved", response: { approvers: ["ana", "bo"], approver: "bo" } });
  });

  it("forgets the first approver when the plan or the cases change: both names must approve the same plan", async () => {
    stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", risk: { level: "high", scores: {} }, cases: [{ title: "t0", criterion: "c", approach: "a" }] } });
    const task = await newTask();
    await pipeline.start(task.id);
    await pipeline.decide(task.id, "approved", undefined, undefined, { approver: "ana" });
    await pipeline.editPlan(task.id, { brief: "wider: migrate the users table" });
    expect((await pipeline.approvals(task.id))[0]!.requested.approvers).toEqual([]);
    // Bo is now the first approver of the edited plan, not the second of Ana's.
    expect((await pipeline.decide(task.id, "approved", undefined, undefined, { approver: "bo" })).state).toBe("awaiting_approval");
    await pipeline.editCases(task.id, [{ title: "t1", criterion: "c", approach: "a" }]);
    expect((await pipeline.approvals(task.id))[0]!.requested.approvers).toEqual([]);
  });

  it("refuses the same name twice and a High-risk approval with no name, leaving the gate open", async () => {
    const id = await atGate("high");
    await expect(pipeline.decide(id, "approved")).rejects.toBeInstanceOf(ApproverRequiredError);
    await pipeline.decide(id, "approved", undefined, undefined, { approver: "ana" });
    await expect(pipeline.decide(id, "approved", undefined, undefined, { approver: "ana" })).rejects.toBeInstanceOf(SameApproverError);
    expect((await pipeline.get(id)).state).toBe("awaiting_approval");
  });

  describe("from outside the owning team", () => {
    /** A pipeline whose CODEOWNERS says who owns what; the code map's own `owners` is whatever the mapper wrote. */
    const withCodeowners = (owners: string[] | null, codeowners = true, calls?: string[][]) =>
      new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, owners: async (_repo, paths) => (calls?.push(paths), owners === null ? null : { owners: owners.length ? [{ path: paths[0] ?? "a.ts", owners }] : [], codeowners }) });
    const atHigh = async (p: Pipeline, mapOwners: string[] = [], level: "high" | "low" = "high", extra: Record<string, unknown> = {}) => {
      stubs.reset();
      stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", risk: { level, scores: {} }, map: { components: [], files: [{ path: "a.ts", role: "change" }, { path: "r.ts", role: "read" }], entry_points: [], owners: mapOwners, confidence: 0.8 }, ...extra } });
      const task = await p.createTask({ title: "Billing", repoPath: "/r/a" });
      await p.start(task.id);
      return task.id;
    };

    it("refuses a second approver when both are CODEOWNERS' owners, and takes one from outside", async () => {
      const p = withCodeowners(["@ana", "@bo"]);
      const id = await atHigh(p);
      await p.decide(id, "approved", undefined, undefined, { approver: "ana" });
      await expect(p.decide(id, "approved", undefined, undefined, { approver: "bo" })).rejects.toBeInstanceOf(OutsideApproverRequiredError);
      expect((await p.get(id)).state).toBe("awaiting_approval");
      expect((await p.approvals(id))[0]!.requested.approvers).toEqual(["ana"]);
      expect((await p.decide(id, "approved", undefined, undefined, { approver: "carla" })).state).toBe("awaiting_ship");
    });

    it("reads no owner a model wrote: a mapper that answers no owners, or a stranger, changes nothing", async () => {
      for (const mapOwners of [[], ["@nobody"]]) {
        const p = withCodeowners(["@ana", "@bo"]);
        const id = await atHigh(p, mapOwners);
        await p.decide(id, "approved", undefined, undefined, { approver: "ana" });
        await expect(p.decide(id, "approved", undefined, undefined, { approver: "bo" })).rejects.toBeInstanceOf(OutsideApproverRequiredError);
      }
    });

    it("asks CODEOWNERS about the map's change and test files and the plan's step files, not the files it only reads", async () => {
      const calls: string[][] = [];
      const p = withCodeowners(["@ana"], true, calls);
      const id = await atHigh(p);
      await p.decide(id, "approved", undefined, undefined, { approver: "ana" });
      expect(calls.at(-1)).toEqual(["a.ts"]);
    });

    it("lets an owner and a person from outside approve in either order", async () => {
      const p = withCodeowners(["@ana"]);
      const id = await atHigh(p);
      await p.decide(id, "approved", undefined, undefined, { approver: "carla" });
      expect((await p.decide(id, "approved", undefined, undefined, { approver: "ana" })).state).toBe("awaiting_ship");
    });

    it("skips the condition when the repo has no CODEOWNERS or no rule matches, and does not ask it of a plan that is not high", async () => {
      for (const p of [withCodeowners([]), withCodeowners(["@ana"], false)]) {
        const id = await atHigh(p);
        await p.decide(id, "approved", undefined, undefined, { approver: "ana" });
        expect((await p.decide(id, "approved", undefined, undefined, { approver: "bo" })).state).toBe("awaiting_ship");
      }
      const low = withCodeowners(["@ana"]);
      const id = await atHigh(low, [], "low");
      expect((await low.decide(id, "approved", undefined, undefined, { approver: "ana" })).state).toBe("awaiting_ship");
    });

    it("keeps the owners the gate was opened with when CODEOWNERS cannot be read at approval time", async () => {
      const throwing = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, owners: async () => { throw new Error("boom"); } });
      const id = await atHigh(throwing, [], "high", { ruleOwners: { state: "ok", owners: ["@ana", "@bo"] } });
      await throwing.decide(id, "approved", undefined, undefined, { approver: "ana" });
      await expect(throwing.decide(id, "approved", undefined, undefined, { approver: "bo" })).rejects.toBeInstanceOf(OutsideApproverRequiredError);
      expect((await throwing.decide(id, "approved", undefined, undefined, { approver: "carla" })).state).toBe("awaiting_ship");
    });

    it("does not enforce the condition when the owners could not be read (no port, a null answer, a throw): two names still close it", async () => {
      const throwing = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, owners: async () => { throw new Error("boom"); } });
      for (const p of [pipeline, withCodeowners(null), throwing]) {
        const id = await atHigh(p, ["@ana"]);
        await p.decide(id, "approved", undefined, undefined, { approver: "ana" });
        expect((await p.decide(id, "approved", undefined, undefined, { approver: "bo" })).state).toBe("awaiting_ship");
      }
    });
  });

  it("reads the rule from the gate as it is when the approval closes it: an edit that raised the risk is seen, and a race cannot approve past it", async () => {
    stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["c1"], assumptions: [], risk: { level: "medium", scores: {} } } });
    const task = await newTask();
    await pipeline.start(task.id);
    await pipeline.editPlan(task.id, { risk: { level: "high", reason: "billing" } });
    await expect(pipeline.decide(task.id, "approved")).rejects.toBeInstanceOf(ApproverRequiredError);
    // Raced: whichever lands first, a task that reached the build had two names if the risk was high when it closed.
    stubs.reset();
    stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["c1"], assumptions: [], risk: { level: "medium", scores: {} } } });
    const racing = await newTask();
    await pipeline.start(racing.id);
    await Promise.allSettled([pipeline.decide(racing.id, "approved", undefined, undefined, { approver: "ana" }), pipeline.editPlan(racing.id, { risk: { level: "high", reason: "billing" } })]);
    const after = await pipeline.get(racing.id);
    const closed = (await pipeline.approvals(racing.id)).find((a) => a.decision === "approved");
    const names = (closed?.response as { approvers?: string[] } | null | undefined)?.approvers ?? [];
    const wasHigh = (closed?.requested.risk as { level?: string } | undefined)?.level === "high";
    expect(after.state === "awaiting_approval" ? closed === undefined : !wasHigh || names.length >= 2).toBe(true);
  });

  it("counts two simultaneous different approvers once each, never losing one", async () => {
    const id = await atGate("high");
    const results = await Promise.allSettled([
      pipeline.decide(id, "approved", undefined, undefined, { approver: "ana" }),
      pipeline.decide(id, "approved", undefined, undefined, { approver: "bo" }),
    ]);
    expect(results.every((r) => r.status === "fulfilled")).toBe(true);
    expect((await pipeline.get(id)).state).toBe("awaiting_ship");
    expect((await pipeline.approvals(id))[0]!.response).toMatchObject({ approvers: expect.arrayContaining(["ana", "bo"]) });
  });
});

describe("the preview gate follows ship.preview", () => {
  const pack = { summary: "s", format: "text" as const, scenarios: [], findings: [], outOfMap: [], risk: "low" as const, rollback: "revert", howToVerify: "run it", commitSha: "9c1f0e2a7b3d", media: [], at: "2026-11-04T00:00:00.000Z" };
  const walk = async (options: Record<string, unknown>) => {
    const p = new TestPipeline(db, new StubStages().runnerFor, { inline: true, hasConfig: () => true, ...options });
    const task = await p.createTask({ title: "Login page", criteria: ["Bad password shows an error"], evidence: pack });
    await p.start(task.id);
    await p.decide(task.id, "approved", undefined, undefined, { approver: "ana" });
    return { p, id: task.id };
  };

  it("with ship.preview off (the default) Evidence passes straight to shipping: no awaiting_ship gate is opened", async () => {
    const { p, id } = await walk({});
    expect((await p.get(id)).state).not.toBe("awaiting_ship");
    expect((await p.approvals(id)).some((a) => a.kind === "awaiting_ship")).toBe(false);
    expect((await p.stageRuns(id)).some((r) => r.stage === "shipping")).toBe(true);
  });

  it("with ship.preview on the card waits at awaiting_ship, and approving runs shipping", async () => {
    const { p, id } = await walk({ policies: previewOn });
    expect((await p.get(id)).state).toBe("awaiting_ship");
    expect((await p.stageRuns(id)).some((r) => r.stage === "shipping")).toBe(false);
    await p.decide(id, "approved");
    expect((await p.stageRuns(id)).some((r) => r.stage === "shipping")).toBe(true);
  });
});

describe("the ship approval (the release question after readiness)", () => {
  const pack = (risk: "low" | "high") => ({ summary: "s", format: "text" as const, scenarios: [], findings: [], outOfMap: [], risk, rollback: "revert", howToVerify: "run it", commitSha: "9c1f0e2a7b3d", media: [], at: "2026-11-04T00:00:00.000Z" });
  /** A task whose plan Ana approved and whose preview gate is approved: the watch then asks the release question with these details. */
  const atRelease = async (risk: "low" | "high", extra: Record<string, unknown> = {}) => {
    stubs.plan("awaiting_ship", { outcome: "needs_input", detail: { gate: "ship_approval", head: "h1", risk, question: "safe to release now?", ...extra } });
    const task = await pipeline.createTask({ title: "Login page", criteria: ["Bad password shows an error"], evidence: pack(risk) });
    await pipeline.start(task.id);
    await pipeline.decide(task.id, "approved", undefined, undefined, { approver: "ana" });
    expect((await pipeline.get(task.id)).state).toBe("awaiting_ship");
    await pipeline.decide(task.id, "approved");
    const open = (await pipeline.approvals(task.id)).find((a) => a.decision === null);
    expect(open?.requested.gate).toBe("ship_approval");
    return task.id;
  };

  it("the preview gate of a High-risk pack takes no name any more: the release question comes after readiness", async () => {
    stubs.plan("awaiting_ship", { outcome: "needs_input", detail: { gate: "ship_approval", head: "h1", risk: "high" } });
    const task = await pipeline.createTask({ title: "Billing", criteria: ["c"], evidence: pack("high") });
    await pipeline.start(task.id);
    await pipeline.decide(task.id, "approved", undefined, undefined, { approver: "ana" });
    await expect(pipeline.decide(task.id, "approved")).resolves.toMatchObject({ state: "awaiting_ship" });
  });

  it("needs no name for a low-risk release question, and runs the merge on approval", async () => {
    const id = await atRelease("low");
    expect((await pipeline.decide(id, "approved")).state).toBe("closed");
    expect((await stagesRun(id)).slice(-2)).toEqual(["shipping", "reviewing_memory"]);
  });

  it("lets the plan's approver release a High-risk card, named or not, when the repo asks one approver of a High-risk plan (the default)", async () => {
    const one = { ...PREVIEW_ON, factory: { ...PREVIEW_ON.factory, plan: { ...PREVIEW_ON.factory.plan, approvers: { ...PREVIEW_ON.factory.plan.approvers, high: 1 } } } };
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: { for: async () => one }, hasConfig: () => true });
    for (const approver of ["ana", undefined]) {
      stubs.plan("awaiting_ship", { outcome: "needs_input", detail: { gate: "ship_approval", head: "h1", risk: "high", question: "safe to release now?" } });
      const task = await p.createTask({ title: "Login page", criteria: ["Bad password shows an error"], evidence: pack("high") });
      await p.start(task.id);
      await p.decide(task.id, "approved", undefined, undefined, { approver: "ana" });
      await p.decide(task.id, "approved");
      expect((await p.approvals(task.id)).find((a) => a.decision === null)?.requested.gate).toBe("ship_approval");
      expect((await p.decide(task.id, "approved", undefined, undefined, approver ? { approver } : {})).state, String(approver)).toBe("closed");
    }
  });

  it("releases a High-risk card on the board's approval with no name, though the gate names release owners: they name who may approve on GitHub", async () => {
    const one = { ...PREVIEW_ON, factory: { ...PREVIEW_ON.factory, plan: { ...PREVIEW_ON.factory.plan, approvers: { ...PREVIEW_ON.factory.plan.approvers, high: 1 } } } };
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: { for: async () => one }, hasConfig: () => true });
    stubs.plan("awaiting_ship", { outcome: "needs_input", detail: { gate: "ship_approval", head: "h1", risk: "high", question: "safe to release now?", releaseOwners: ["@acme/approvers"] } });
    const task = await p.createTask({ title: "Login page", criteria: ["c"], evidence: pack("high") });
    await p.start(task.id);
    await p.decide(task.id, "approved", undefined, undefined, { approver: "ana" });
    await p.decide(task.id, "approved");
    expect((await p.decide(task.id, "approved")).state).toBe("closed");
  });

  it("refuses a High-risk approval with no name, and leaves the question open", async () => {
    const id = await atRelease("high");
    await expect(pipeline.decide(id, "approved")).rejects.toBeInstanceOf(ApproverRequiredError);
    await expect(pipeline.decide(id, "approved")).rejects.toThrow(/ship/);
    expect((await pipeline.get(id)).state).toBe("awaiting_ship");
  });

  it("refuses the plan's approver, with another case or a trailing space too", async () => {
    const id = await atRelease("high");
    await expect(pipeline.decide(id, "approved", undefined, undefined, { approver: "ana" })).rejects.toBeInstanceOf(SameApproverError);
    await expect(pipeline.decide(id, "approved", undefined, undefined, { approver: "Ana " })).rejects.toBeInstanceOf(SameApproverError);
    expect((await pipeline.get(id)).state).toBe("awaiting_ship");
  });

  it("when the gate names release owners, a board approval is not checked against them: the board is the harness owner's", async () => {
    const id = await atRelease("high", { releaseOwners: ["bo", "cy"] });
    const moved = await pipeline.decide(id, "approved", undefined, undefined, { approver: "dee" });
    expect(moved.state).toBe("closed");
  });

  it("keeps the approver and the head the question was asked about on the approval", async () => {
    const id = await atRelease("high");
    await pipeline.decide(id, "approved", undefined, undefined, { approver: "bo" });
    const gate = (await pipeline.approvals(id)).filter((a) => a.kind === "awaiting_ship" && a.requested.gate === "ship_approval").at(-1)!;
    expect(gate).toMatchObject({ decision: "approved", response: { approver: "bo", head: "h1" } });
  });

  it("a rejection archives the card with reason rejected and keeps the comment", async () => {
    const id = await atRelease("high");
    const out = await pipeline.decide(id, "rejected", "not today");
    expect(out).toMatchObject({ state: "archived", archiveReason: "rejected" });
    const gate = (await pipeline.approvals(id)).filter((a) => a.requested.gate === "ship_approval").at(-1)!;
    expect(gate).toMatchObject({ decision: "rejected", reason: "not today" });
    // The question is asked only when the checklist passes, so a rejection is a person refusing a ready PR: a row with checklist ids only (none failed).
    expect((await pipeline.events(id)).find((e) => e.kind === "ship.override")?.payload).toEqual({ kind: "rejected_ready", items: [] });
  });

  it("a person's send-back at the release question is refused: there is nothing to run again", async () => {
    const id = await atRelease("low");
    await expect(pipeline.decide(id, "sent_back", "redo")).rejects.toBeInstanceOf(TransitionError);
    expect((await pipeline.get(id)).state).toBe("awaiting_ship");
  });

  it("the preview gate is still not rejectable, and a send-back there runs Evidence again", async () => {
    const task = await pipeline.createTask({ title: "Login page", criteria: ["c"], evidence: pack("low") });
    await pipeline.start(task.id);
    await pipeline.decide(task.id, "approved", undefined, undefined, { approver: "ana" });
    await expect(pipeline.decide(task.id, "rejected", "no")).rejects.toBeInstanceOf(RejectNotAllowedError);
    await pipeline.decide(task.id, "sent_back", "redo");
    expect((await pipeline.stageRuns(task.id)).filter((r) => r.stage === "evidence")).toHaveLength(2);
  });
});

describe("the open release question is probed once per poll interval", () => {
  const pack = { summary: "s", format: "text" as const, scenarios: [], findings: [], outOfMap: [], risk: "high" as const, rollback: "revert", howToVerify: "run it", commitSha: "9c1f0e2a7b3d", media: [], at: "2026-11-04T00:00:00.000Z" };
  const learned: string[] = [];
  const build = async (probe: (t: unknown, g: unknown) => Promise<"merged" | "closed" | "withdraw" | "keep">, shipProbeMs: number | null = 0) => {
    const truth = new DecisionTruth({ setTruth: async (p, id) => (learned.push(`${p}:${id}`), true), read: async () => ({ answer: {} }) as never }, { told: async () => {} });
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, shipGateProbe: probe as never, shipProbeMs, truth });
    stubs.plan("awaiting_ship", { outcome: "needs_input", detail: { gate: "ship_approval", head: "h1", risk: "high", decisions: { finding_classify: ["rec1"] } } });
    const task = await p.createTask({ title: "Billing", criteria: ["c"], evidence: pack });
    await p.start(task.id);
    await p.decide(task.id, "approved", undefined, undefined, { approver: "ana" });
    await p.decide(task.id, "approved");
    learned.length = 0;
    expect((await p.approvals(task.id)).find((a) => a.decision === null)?.requested.gate).toBe("ship_approval");
    return { p, id: task.id };
  };

  it("a PR merged on GitHub closes the gate as an automatic approval: no name asked, no ground truth, and shipping records the merge", async () => {
    const { p, id } = await build(async () => "merged");
    await p.tick();
    const gate = (await p.approvals(id)).filter((a) => a.requested.gate === "ship_approval").at(-1)!;
    expect(gate).toMatchObject({ decision: "approved", response: { auto: true } });
    expect(learned).toEqual([]);
    expect((await stagesRun(id)).slice(-2)).toEqual(["shipping", "reviewing_memory"]);
  });

  it("a PR closed on GitHub archives the card with pr_closed", async () => {
    const { p, id } = await build(async () => "closed");
    await p.tick();
    expect(await p.get(id)).toMatchObject({ state: "archived", archiveReason: "pr_closed" });
  });

  it("a head that moved or a checklist that no longer passes withdraws the gate, and the watch runs again", async () => {
    const { p, id } = await build(async () => "withdraw");
    stubs.plan("awaiting_ship", { outcome: "pass" });
    const before = (await stagesRun(id)).filter((s) => s === "awaiting_ship").length;
    await p.tick();
    const gate = (await p.approvals(id)).filter((a) => a.requested.gate === "ship_approval")[0]!;
    expect(gate).toMatchObject({ decision: "sent_back", reason: "the PR changed: asked again when it is ready" });
    expect((await stagesRun(id)).filter((s) => s === "awaiting_ship").length).toBe(before + 1);
    expect(learned).toEqual([]);
  });

  it("keep leaves the gate alone, and the probe runs at most once per interval", async () => {
    const probe = vi.fn(async () => "keep" as const);
    const { p, id } = await build(probe, 60_000);
    await p.tick();
    await p.tick();
    expect(probe).toHaveBeenCalledTimes(1);
    expect((await p.get(id)).state).toBe("awaiting_ship");
    expect((await p.approvals(id)).find((a) => a.decision === null)).toBeDefined();
  });

  it("with no machine-wide interval the repository's ship.poll_minutes sets it (five by default)", async () => {
    const probe = vi.fn(async () => "keep" as const);
    const { p } = await build(probe, null);
    await p.tick();
    await p.tick();
    expect(probe).toHaveBeenCalledTimes(1);
  });

  it("a probe that throws leaves the gate open", async () => {
    const { p, id } = await build(async () => {
      throw new Error("github down");
    });
    await p.tick();
    expect((await p.approvals(id)).find((a) => a.decision === null)).toBeDefined();
  });

  it("a person's approval is ground truth for the finding records on the gate; a rejection writes none", async () => {
    const approved = await build(async () => "keep");
    await approved.p.decide(approved.id, "approved", undefined, undefined, { approver: "bo" });
    expect(learned).toEqual(["finding_classify:rec1"]);
    const rejected = await build(async () => "keep");
    await rejected.p.decide(rejected.id, "rejected", "no");
    expect(learned).toEqual([]);
  });

  it("does not probe the preview gate", async () => {
    const probe = vi.fn(async () => "merged" as const);
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, shipGateProbe: probe, shipProbeMs: 0 });
    const task = await p.createTask({ title: "Login", criteria: ["c"], evidence: pack });
    await p.start(task.id);
    await p.decide(task.id, "approved", undefined, undefined, { approver: "ana" });
    await p.tick();
    expect(probe).not.toHaveBeenCalled();
  });
});

describe("an approving review on GitHub is the release approval", () => {
  const pack = (risk: "low" | "high") => ({ summary: "s", format: "text" as const, scenarios: [], findings: [], outOfMap: [], risk, rollback: "revert", howToVerify: "run it", commitSha: "9c1f0e2a7b3d", media: [], at: "2026-11-04T00:00:00.000Z" });
  const one = { for: async () => ({ ...PREVIEW_ON, factory: { ...PREVIEW_ON.factory, plan: { ...PREVIEW_ON.factory.plan, approvers: { ...PREVIEW_ON.factory.plan.approvers, high: 1 } } } }) };
  /** A card whose plan Ana approved and whose release question is open; the probe says who approved the PR on GitHub. */
  const at = async (approvedBy: string[], options: { risk?: "low" | "high"; owners?: string[]; policies?: typeof previewOn; head?: string; byComment?: string[] } = {}) => {
    const risk = options.risk ?? "high";
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: options.policies ?? previewOn, hasConfig: () => true, shipGateProbe: (async () => ({ approvedBy, head: options.head ?? "h1", ...(options.byComment ? { byComment: options.byComment } : {}) })) as never, shipProbeMs: 0 });
    stubs.plan("awaiting_ship", { outcome: "needs_input", detail: { gate: "ship_approval", head: "h1", risk, question: "safe to release now?", ...(options.owners ? { releaseOwners: options.owners } : {}) } });
    const task = await p.createTask({ title: "Billing", criteria: ["c"], evidence: pack(risk) });
    await p.start(task.id);
    await p.decide(task.id, "approved", undefined, undefined, { approver: "ana" });
    await p.decide(task.id, "approved");
    expect((await p.approvals(task.id)).find((a) => a.decision === null)?.requested.gate).toBe("ship_approval");
    return { p, id: task.id };
  };
  const stillOpen = async (p: Pipeline, id: string) => {
    expect((await p.get(id)).state).toBe("awaiting_ship");
    expect((await p.approvals(id)).find((a) => a.decision === null)?.requested.gate).toBe("ship_approval");
    expect((await p.events(id)).some((e) => e.kind === "release.approved_on_github")).toBe(false);
  };

  it("approves the release in the reviewer's name, with the head, logs it, and ships", async () => {
    const { p, id } = await at(["cy"]);
    await p.tick();
    const gate = (await p.approvals(id)).filter((a) => a.requested.gate === "ship_approval").at(-1)!;
    expect(gate).toMatchObject({ decision: "approved", response: { approver: "cy", head: "h1" } });
    expect((await p.events(id)).find((e) => e.kind === "release.approved_on_github")?.payload).toMatchObject({ approver: "cy", head: "h1" });
    expect((await stagesRun(id)).slice(-2)).toEqual(["shipping", "reviewing_memory"]);
  });

  it("when the repo asks two people, the plan's approver's review is not the release approval, another reviewer's is", async () => {
    const same = await at(["Ana "]);
    await same.p.tick();
    await stillOpen(same.p, same.id);
    const both = await at(["ana", "cy"]);
    await both.p.tick();
    expect((await both.p.approvals(both.id)).filter((a) => a.requested.gate === "ship_approval").at(-1)).toMatchObject({ decision: "approved", response: { approver: "cy" } });
  });

  it("by default (one approver) the plan's approver's own review releases a High-risk card", async () => {
    const { p, id } = await at(["ana"], { policies: one });
    await p.tick();
    expect((await p.get(id)).state).toBe("closed");
  });

  it("when the gate names release owners, only a review by one of them counts", async () => {
    const stranger = await at(["cy"], { owners: ["bo"] });
    await stranger.p.tick();
    await stillOpen(stranger.p, stranger.id);
    const owner = await at(["cy", "@Bo"], { owners: ["@bo"] });
    await owner.p.tick();
    expect((await owner.p.approvals(owner.id)).filter((a) => a.requested.gate === "ship_approval").at(-1)).toMatchObject({ decision: "approved", response: { approver: "@Bo" } });
  });

  it("a /ship comment is the release approval too, logged as a comment, with the login and the head", async () => {
    const { p, id } = await at(["me"], { byComment: ["me"], policies: one });
    await p.tick();
    expect((await p.approvals(id)).filter((a) => a.requested.gate === "ship_approval").at(-1)).toMatchObject({ decision: "approved", response: { approver: "me", head: "h1", github: true } });
    expect((await p.events(id)).find((e) => e.kind === "release.approved_on_github")?.payload).toMatchObject({ approver: "me", head: "h1", how: "comment" });
  });

  it("a review is logged as a review", async () => {
    const { p, id } = await at(["cy"]);
    await p.tick();
    expect((await p.events(id)).find((e) => e.kind === "release.approved_on_github")?.payload).toMatchObject({ approver: "cy", how: "review" });
  });

  it("the separate-approver rule applies to a /ship comment: the plan's approver cannot release by it when two are asked, another person can", async () => {
    const same = await at(["Ana"], { byComment: ["Ana"] });
    await same.p.tick();
    await stillOpen(same.p, same.id);
    const other = await at(["ana", "cy"], { byComment: ["ana", "cy"] });
    await other.p.tick();
    expect((await other.p.approvals(other.id)).filter((a) => a.requested.gate === "ship_approval").at(-1)).toMatchObject({ decision: "approved", response: { approver: "cy" } });
    expect((await other.p.events(other.id)).find((e) => e.kind === "release.approved_on_github")?.payload).toMatchObject({ how: "comment" });
  });

  it("named release owners apply to a /ship comment", async () => {
    const stranger = await at(["cy"], { owners: ["bo"], byComment: ["cy"] });
    await stranger.p.tick();
    await stillOpen(stranger.p, stranger.id);
  });

  it("a review on another head than the one asked about does not count", async () => {
    const { p, id } = await at(["cy"], { head: "h0" });
    await p.tick();
    await stillOpen(p, id);
  });

  it("applies to a low-risk release question too", async () => {
    const { p, id } = await at(["cy"], { risk: "low" });
    await p.tick();
    expect((await p.get(id)).state).toBe("closed");
  });
});

describe("decision truth at the plan gate", () => {
  const ids = { coverage_check: "rc", plan_check: "rp", risk_score: "rr" };
  const answers: Record<string, Record<string, unknown>> = {
    rc: { pins: { value: true, p: 0.9 }, redundancy: { score: 0, confidence: 0.8 }, untestable: { value: false, p: 0.1 } },
    rp: { fits_record: { score: 2, confidence: 0.9 }, risk_appropriate: { value: true, p: 0.9 } },
    rr: { blast_radius: { score: 0, confidence: 0.9 }, reversibility: { score: 0, confidence: 0.9 }, data_sensitivity: { score: 0, confidence: 0.9 }, complexity: { choice: "S", confidence: 0.9 } },
  };
  const setup = async (act: (p: Pipeline, id: string) => Promise<unknown>) => {
    const learned: Array<{ pack: string; recordId: string; label: unknown; source: string; taskId?: string }> = [];
    const truth = new DecisionTruth({ setTruth: async (pack, recordId, t) => (learned.push({ pack, recordId, label: t.label, source: t.source }), true), read: async (_pack, id) => ({ answer: answers[id]! }) as never }, { told: async () => {} });
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, truth });
    stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["c1"], cases: [{ title: "t", criterion: "c1", approach: "x" }], decisions: ids } });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await act(p, task.id);
    return { learned, p, id: task.id };
  };

  it("confirms the three checks when the plan is approved untouched", async () => {
    const { learned } = await setup((p, id) => p.decide(id, "approved", undefined, undefined, { approver: "ana" }));
    expect(learned.map((l) => [l.pack, l.source]).sort()).toEqual([["coverage_check", "plan_approved"], ["plan_check", "plan_approved"], ["risk_score", "plan_approved"]]);
    expect(learned.find((l) => l.pack === "coverage_check")!.label).toEqual({ pins: { value: true }, redundancy: { score: 0 }, untestable: { value: false } });
  });

  it("contradicts coverage_check when the cases were edited, and the plan checks on a send-back", async () => {
    const edited = await setup(async (p, id) => {
      await p.editCases(id, [{ title: "t2", criterion: "c1", approach: "y" }] as never);
      await p.decide(id, "approved", undefined, undefined, { approver: "ana" });
    });
    expect(edited.learned.find((l) => l.pack === "coverage_check")).toMatchObject({ source: "plan_edited", label: { pins: { value: false }, untestable: { value: true } } });
    expect(edited.learned.find((l) => l.pack === "plan_check")).toMatchObject({ source: "plan_approved" });
    const sent = await setup((p, id) => p.decide(id, "sent_back", "again"));
    expect(sent.learned.map((l) => l.source)).toEqual(["plan_sent_back", "plan_sent_back"]);
  });

  it("says a finding a person shipped with was not a blocker: the ship gate's finding_classify records get that truth, a send-back none", async () => {
    for (const decision of ["approved", "sent_back"] as const) {
      const { learned, p, id } = await setup(async (pl, taskId) => {
        stubs.plan("evidence", { outcome: "pass", detail: { evidence: { risk: "low" }, decisions: { finding_classify: ["f1", "f2"] } } });
        await pl.decide(taskId, "approved", undefined, undefined, { approver: "ana" });
      });
      learned.length = 0;
      expect((await p.get(id)).state).toBe("awaiting_ship");
      await p.decide(id, decision, "r");
      if (decision === "approved") expect(learned.map((l) => [l.pack, l.recordId, l.label, l.source])).toEqual([["finding_classify", "f1", { severity: { choice: ["should_fix", "nit"] } }, "ship_approved"], ["finding_classify", "f2", { severity: { choice: ["should_fix", "nit"] } }, "ship_approved"]]);
      else expect(learned).toEqual([]);
    }
  });

  it("logs decision.truth on the task: ids and source, no payload", async () => {
    const { p, id } = await setup(async () => {});
    await p.logDecisionTruth(id, { pack: "worth_learning", recordId: "r1", source: "retro_approved" });
    expect((await p.events(id)).filter((e) => e.kind === "decision.truth").map((e) => e.payload)).toEqual([{ pack: "worth_learning", recordId: "r1", source: "retro_approved" }]);
  });

  it("learns nothing from an auto-approval", async () => {
    const { learned } = await setup((p, id) => p.decide(id, "approved", "auto", undefined, { auto: true }));
    expect(learned).toEqual([]);
  });
});

describe("the whole pipeline with stub stages", () => {
  it("runs every stage once and closes after your three approvals", async () => {
    const task = await newTask();
    await startAndApprove(task.id);
    expect((await pipeline.get(task.id)).state).toBe("awaiting_ship");

    // The retro had nothing to propose: the second approval (the preview gate's) is the last click, the retro closes the card.
    const closed = await pipeline.decide(task.id, "approved");

    expect(closed.state).toBe("closed");
    expect(await stagesRun(task.id)).toEqual([
      "triage",
      "test_design",
      "implementing",
      "verifying",
      "e2e",
      "delivering",
      "ci_watch",
      "evidence",
      "awaiting_ship",
      "shipping",
      "reviewing_memory",
    ]);
    const approvals = await pipeline.approvals(task.id);
    expect(approvals.map((a) => a.kind)).toEqual(["awaiting_approval", "awaiting_ship"]);
    expect(approvals.every((a) => a.decision === "approved" && a.decidedAt)).toBe(true);
  });
});

describe("telemetry", () => {
  it("tells the telemetry about each stage run: a span in the task's session, the container when it starts, the outcome and usage when it ends", async () => {
    const { telemetry, spans } = recordingTelemetry();
    let traceEnvSeen: Record<string, string> | undefined;
    const triage: StageRunner = async ({ started, traceEnv }) => {
      traceEnvSeen = traceEnv;
      await started?.({ container: "hardness-abc-triage-1", inputCommit: "deadbeef", engine: "claude:opus" });
      return {
        outcome: "pass",
        detail: { summary: "a plan" },
        usage: { turns: 3, costUsd: 0.05 },
        events: [{ at: "2026-11-03T00:00:00.000Z", kind: "note", payload: { note: "hello" } }],
        run: { transcriptPath: "/state/runs/r1/transcript.log", info: { runtime: "claude", engine: "claude:opus", modelId: "claude-opus-5-5", sdk: { name: "sdk", version: "1" }, fingerprint: "b".repeat(64) } },
      };
    };
    const traced = new TestPipeline(db, (stage) => (stage === "triage" ? triage : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true, telemetry });
    const task = await traced.createTask({ title: "Login page", criteria: ["Bad password shows an error"] });
    await traced.start(task.id);
    const span = spans.find((s) => s.start.stage === "triage")!;
    expect(span.start).toMatchObject({ kind: "stage", pack: "triage", engine: null, sessionId: task.id, taskId: task.id, stage: "triage", attempt: 1 });
    expect(span.events.map((e) => e.name)).toEqual(["started", "note"]);
    expect(span.events[0]!.payload).toEqual({ container: "hardness-abc-triage-1", engine: "claude:opus" });
    expect(span.end).toMatchObject({ outcome: "pass", status: "passed", engine: "claude:opus", summary: "a plan", turns: 3, costUsd: 0.05, transcriptPath: "/state/runs/r1/transcript.log", info: { modelId: "claude-opus-5-5" } });
    expect(typeof span.end!.durationMs).toBe("number");
    expect(traceEnvSeen).toEqual({ LMNR_SPAN_CONTEXT: "ctx-1" });
    await traced.shutdown();
  });
});

describe("a card from Slack in a trace", () => {
  const slack = { kind: "slack" as const, channel: "C1", ts: "17.5", permalink: "https://acme.slack.com/p1" };
  /** Each span's calls in order, and whether the code inside the stage reads Slack text. */
  function marking() {
    const calls: Array<[string, string]> = [];
    const telemetry: Telemetry = {
      ...noTelemetry(),
      mode: "full",
      run: (start) => ({ event: (name) => void calls.push([start.stage!, name]), traceId: () => null, holdsSlackText: () => void calls.push([start.stage!, "marked"]), childEnv: () => (calls.push([start.stage!, "env"]), {}), end: async () => void calls.push([start.stage!, "end"]) }),
    };
    return { telemetry, calls };
  }

  it("is marked before a container could get the key, in every stage, and the packs asked inside know it", async () => {
    const { telemetry, calls } = marking();
    const inside: boolean[] = [];
    const triage: StageRunner = async () => (inside.push(readsSlackText()), { outcome: "pass", detail: { summary: "x" } });
    const traced = new TestPipeline(db, (stage) => (stage === "triage" ? triage : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true, telemetry });
    const task = await traced.createTask({ title: "Login page", criteria: ["x"], source: slack });
    await traced.start(task.id);
    expect(calls.filter(([stage]) => stage === "triage").map(([, what]) => what).slice(0, 2)).toEqual(["marked", "env"]);
    for (const stage of new Set(calls.map(([s]) => s))) expect(calls.filter(([s]) => s === stage)[0]![1], stage).toBe("marked");
    expect(inside).toEqual([true]);
    await traced.shutdown();
  });

  it("is not a card from anywhere else", async () => {
    const { telemetry, calls } = marking();
    const inside: boolean[] = [];
    const triage: StageRunner = async () => (inside.push(readsSlackText()), { outcome: "pass", detail: { summary: "x" } });
    const traced = new TestPipeline(db, (stage) => (stage === "triage" ? triage : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true, telemetry });
    const task = await traced.createTask({ title: "Login page", criteria: ["x"], source: { kind: "github", repo: "o/a", number: 1, url: "https://github.com/o/a/issues/1" } });
    await traced.start(task.id);
    expect(calls.some(([, what]) => what === "marked")).toBe(false);
    expect(inside).toEqual([false]);
    await traced.shutdown();
  });

  it("is marked too when the duplicate check reads it, as the card or as a candidate", async () => {
    const reads: boolean[] = [];
    const decide = async () => (reads.push(readsSlackText()), { answer: {} as never });
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, dedup: { decide } });
    const text = { title: "Checkout fails on the second attempt with a declined card", description: "Checkout fails on the second attempt with a declined card in production", criteria: ["x"], repoPath: "/r/a" };
    const first = await p.createTask({ ...text, source: slack });
    await p.start((await p.createTask(text)).id);
    expect(reads).toEqual([true]);
    await p.start(first.id);
    expect(reads.slice(1)).not.toContain(false);
    await p.shutdown();
  });
});

describe("closing", () => {
  it("runs the close step after the last approval and logs the report", async () => {
    const closing = new TestPipeline(db, stubs.runnerFor, {
      policies: previewOn,
      inline: true, hasConfig: () => true,
      closeDeps: {
        git: gitPort,
        exec: async () => ({ code: 0, stdout: "", stderr: "" }),
        worktreeRemove: false,
      },
    });
    const created = await closing.createTask({ title: "Login page", criteria: ["Bad password shows an error"] });
    await closing.start(created.id);
    for (let i = 0; i < 2; i++) await closing.decide(created.id, "approved");

    expect((await closing.get(created.id)).state).toBe("closed");
    const event = (await closing.events(created.id)).find((e) => e.kind === "task.closed");
    const report = event?.payload as unknown as CloseReport;
    expect(report.steps.map((s) => s.step)).toEqual(["worktree"]);
  });

  it("logs a failed step instead of failing the approval", async () => {
    const closing = new TestPipeline(db, stubs.runnerFor, {
      policies: previewOn,
      inline: true, hasConfig: () => true,
      closeDeps: {
        git: gitPort,
        exec: async () => ({ code: 1, stdout: "", stderr: "disk gone" }),
      },
    });
    const created = await closing.createTask({ title: "Login page", criteria: ["x"] });
    await closing.start(created.id);
    await new PgTaskStore(db).updateTask(created.id, { worktreePath: "/wt/card", repoPath: "/repos/app" });
    for (let i = 0; i < 2; i++) await closing.decide(created.id, "approved");

    expect((await closing.get(created.id)).state).toBe("closed");
    const event = (await closing.events(created.id)).find((e) => e.kind === "task.closed");
    expect((event?.payload as unknown as CloseReport).steps).toContainEqual(
      expect.objectContaining({ step: "worktree", ok: false }),
    );
  });
});

describe("memory review decision", () => {
  const closing = () =>
    new TestPipeline(db, stubs.runnerFor, {
      policies: previewOn,
      inline: true, hasConfig: () => true,
      closeDeps: { git: gitPort, exec: async () => ({ code: 0, stdout: "", stderr: "" }), worktreeRemove: false },
    });

  async function toMemoryGate(p: Pipeline) {
    // The retro runs in reviewing_memory; with rules to propose the card waits there for a person.
    stubs.plan("reviewing_memory", { outcome: "pass", detail: { rules: { markdown: "- r\n" } } });
    const created = await p.createTask({ title: "Login page", criteria: ["x"] });
    await p.start(created.id);
    for (let i = 0; i < 2; i++) await p.decide(created.id, "approved");
    return created.id;
  }

  it("stores applyRules and the reason on the approval and skips the rules step", async () => {
    const p = closing();
    const id = await toMemoryGate(p);
    await p.decide(id, "approved", "rules skipped", { applyRules: false });

    const gate = (await p.approvals(id)).find((a) => a.kind === "reviewing_memory");
    expect(gate).toMatchObject({ decision: "approved", reason: "rules skipped", response: { applyRules: false } });
    const event = (await p.events(id)).find((e) => e.kind === "task.closed");
    const steps = (event?.payload as unknown as CloseReport).steps;
    expect(steps[0]).toMatchObject({ step: "rules", note: expect.stringMatching(/^skipped/) });
  });

  it("a retro with nothing to propose closes the card with no click; a retro that fails closes it too, and the reason is kept", async () => {
    const p = closing();
    stubs.plan("reviewing_memory", { outcome: "pass", detail: { rules: null, note: "no retro" } });
    const quiet = await p.createTask({ title: "Quiet", criteria: ["x"] });
    await p.start(quiet.id);
    for (let i = 0; i < 2; i++) await p.decide(quiet.id, "approved");
    expect((await p.get(quiet.id)).state).toBe("closed");
    expect((await p.events(quiet.id)).some((e) => e.kind === "task.closed")).toBe(true);
    expect((await p.approvals(quiet.id)).find((a) => a.kind === "reviewing_memory")).toBeUndefined();

    stubs.plan("reviewing_memory", { outcome: "fail", detail: { reason: "the retro broke" } });
    const broken = await p.createTask({ title: "Broken", criteria: ["x"] });
    await p.start(broken.id);
    for (let i = 0; i < 2; i++) await p.decide(broken.id, "approved");
    expect((await p.get(broken.id)).state).toBe("closed");
    expect((await p.events(broken.id)).some((e) => e.kind === "transition" && e.payload.to === "closed" && e.payload.reason === "the retro broke")).toBe(true);
  });

  it("a merged card's close writes the retro's truth, records only the misses the Build Report declared, and logs card.learned with counts", async () => {
    const { mkdtemp, readFile } = await import("node:fs/promises");
    const { tmpdir } = await import("node:os");
    const stateDir = await mkdtemp(join(tmpdir(), "retro-truth-"));
    const misses: string[][] = [];
    const facts = { predicted: { size: "small", risk: "low", estLoc: 10 }, actual: { added: 3, removed: 1, retries: { verify: 0, e2e: 0, ci: 0, total: 0 }, escalations: 0, format: "text", durationMin: 5, overrides: 0 }, runs: 3 };
    const p = new TestPipeline(db, stubs.runnerFor, {
      policies: previewOn,
      inline: true, hasConfig: () => true,
      closeDeps: { git: gitPort, exec: async () => ({ code: 0, stdout: "", stderr: "" }), worktreeRemove: false },
      retroOutputs: { stateDir, facts: async () => facts, graph: { recordMisses: async (_repo: string, miss: { files: string[] }) => void misses.push(miss.files) }, declaredFiles: async () => ["src/a.ts"] },
    });
    stubs.plan("shipping", { outcome: "pass", detail: { merged: { sha: "m1" }, prUrl: "https://github.com/o/a/pull/7", number: 7 } });
    stubs.plan("reviewing_memory", { outcome: "pass", detail: { rules: { markdown: "- r\n", graphMisses: ["src/a.ts", "src/model-only.ts"], recalibration: [{ dimension: "size", predicted: "small", actual: "small", note: "fine" }] } } });
    const created = await p.createTask({ title: "Login page", criteria: ["x"], repoPath: "/r/a" });
    await p.start(created.id);
    for (let i = 0; i < 2; i++) await p.decide(created.id, "approved");
    await p.decide(created.id, "approved", undefined, { applyRules: false });
    expect(misses).toEqual([["src/a.ts"]]);
    const doc = JSON.parse(await readFile(join(stateDir, "ground-truth", "retro", `${created.id}.json`), "utf8"));
    expect(doc).toMatchObject({ schema: 1, retroRan: true, adopted: false, recalibration: [{ dimension: "size", note: "fine" }] });
    const events = await p.events(created.id);
    expect(events.find((e) => e.kind === "ground_truth.written")?.payload).toMatchObject({ kind: "retro" });
    expect(events.find((e) => e.kind === "card.learned")?.payload).toMatchObject({ misses: 1 });
  });

  it("a merged card teaches size_estimate the counted lines (no counted files: est_files stays unlabelled), reading the record from the plan stage's finish; a card that did not merge teaches nothing", async () => {
    const { mkdtemp } = await import("node:fs/promises");
    const { tmpdir } = await import("node:os");
    const stateDir = await mkdtemp(join(tmpdir(), "retro-size-"));
    const facts = { predicted: { size: "small", risk: "low", estLoc: 10 }, actual: { added: 30, removed: 10, retries: { verify: 0, e2e: 0, ci: 0, total: 0 }, escalations: 0, format: "text", durationMin: 5, overrides: 0 }, runs: 3 };
    const run = async (merged: boolean) => {
      const learned = vi.fn(async () => true);
      const p = new TestPipeline(db, stubs.runnerFor, {
        policies: previewOn,
        inline: true, hasConfig: () => true,
        closeDeps: { git: gitPort, exec: async () => ({ code: 0, stdout: "", stderr: "" }), worktreeRemove: false },
        retroOutputs: { stateDir, facts: async () => facts },
        truth: { learned } as never,
      });
      stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["x"], decisions: { size_estimate: "rec-size", risk_score: "rec-risk" } } });
      stubs.plan("shipping", merged ? { outcome: "pass", detail: { merged: { sha: "m1" }, prUrl: "https://github.com/o/a/pull/7", number: 7 } } : { outcome: "pass", detail: {} });
      stubs.plan("reviewing_memory", { outcome: "pass", detail: { rules: { markdown: "- r\n", graphMisses: [] } } });
      const created = await p.createTask({ title: "Sized", criteria: ["x"], repoPath: "/r/a" });
      await p.start(created.id);
      for (let i = 0; i < 2; i++) await p.decide(created.id, "approved");
      await p.decide(created.id, "approved", undefined, { applyRules: false });
      return { learned, id: created.id };
    };
    const merged = await run(true);
    const calls = (merged.learned.mock.calls as unknown as Array<[{ pack: string }]>).map((c) => c[0]).filter((f) => f.pack === "size_estimate");
    expect(calls).toEqual([{ pack: "size_estimate", recordId: "rec-size", label: { est_loc: { score: 0 } }, kind: "fact", source: "merged_size", taskId: merged.id }]);
    const open = await run(false);
    expect((open.learned.mock.calls as unknown as Array<[{ pack: string }]>).filter((c) => c[0].pack === "size_estimate")).toEqual([]);
  });

  it("writes the retro file and the added-finding file for a repository that keeps truth, and neither for one that does not (learning.truth: false)", async () => {
    const { mkdtemp } = await import("node:fs/promises");
    const { tmpdir } = await import("node:os");
    const { existsSync } = await import("node:fs");
    const facts = { predicted: { size: "small", risk: "low", estLoc: 10 }, actual: { added: 3, removed: 1, retries: { verify: 0, e2e: 0, ci: 0, total: 0 }, escalations: 0, format: "text", durationMin: 5, overrides: 0 }, runs: 3 };
    const run = async (keeps: boolean) => {
      const stateDir = await mkdtemp(join(tmpdir(), "retro-gate-"));
      const p = new TestPipeline(db, stubs.runnerFor, {
        policies: previewOn,
        inline: true, hasConfig: () => true,
        closeDeps: { git: gitPort, exec: async () => ({ code: 0, stdout: "", stderr: "" }), worktreeRemove: false },
        retroOutputs: { stateDir, facts: async () => facts },
        truthKept: async () => keeps,
      });
      stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["x"] } });
      stubs.plan("shipping", { outcome: "pass", detail: { merged: { sha: "m1" }, prUrl: "https://github.com/o/a/pull/7", number: 7 } });
      stubs.plan("reviewing_memory", { outcome: "pass", detail: { rules: { markdown: "- r\n", graphMisses: [] } } });
      const created = await p.createTask({ title: "Gate", criteria: ["x"], repoPath: "/r/a" });
      await p.start(created.id);
      await p.decide(created.id, "approved");
      expect((await p.get(created.id)).state).toBe("awaiting_ship");
      await p.addFinding(created.id, { title: "missed", severity: "nit" });
      const verify = existsSync(join(stateDir, "ground-truth", "verify"));
      await p.decide(created.id, "approved").catch(() => {});
      await p.decide(created.id, "approved", undefined, { applyRules: false }).catch(() => {});
      return { verify, retro: existsSync(join(stateDir, "ground-truth", "retro")), state: (await p.get(created.id)).state };
    };
    expect(await run(true)).toMatchObject({ verify: true, retro: true });
    expect(await run(false)).toMatchObject({ verify: false, retro: false });
  });

  it("offers the rules step by default when the gate carries rules", async () => {
    const p = closing();
    const id = await toMemoryGate(p);
    await p.decide(id, "approved");
    const event = (await p.events(id)).find((e) => e.kind === "task.closed");
    expect((event?.payload as unknown as CloseReport).steps.map((s) => s.step)[0]).toBe("rules");
  });
});

describe("awaiting_ship holds a stage or a gate", () => {
  const park = (id: string, state: TaskState) => db.query("update tasks set state = $2, queued = false, updated_at = now() - interval '5 minutes' where id = $1", [id, state]);

  it("writes gate: true on the transition row that opens a gate, and only then", async () => {
    const task = await newTask();
    await startAndApprove(task.id);
    const rows = (await pipeline.events(task.id)).filter((e) => e.kind === "transition");
    const opened = rows.find((e) => e.payload.to === "awaiting_ship");
    expect(opened?.payload.gate).toBe(true);
    expect(rows.filter((e) => e.payload.gate === true).map((e) => e.payload.to)).toEqual(expect.arrayContaining(["awaiting_approval", "awaiting_ship"]));
    expect(rows.find((e) => e.payload.to === "implementing")?.payload.gate).toBeUndefined();
  });

  it("tick escalates a card at awaiting_ship with no open approval and no loop, as a stuck running card", async () => {
    const task = await pipeline.createTask({ title: "watched" });
    await park(task.id, "awaiting_ship");
    await pipeline.tick();
    expect(await pipeline.get(task.id)).toMatchObject({ state: "escalated", resumeTo: "awaiting_ship" });
  });

  it("tick leaves a card at awaiting_ship with an open approval alone", async () => {
    const task = await newTask();
    await startAndApprove(task.id);
    expect((await pipeline.get(task.id)).state).toBe("awaiting_ship");
    await db.query("update tasks set updated_at = now() - interval '5 minutes' where id = $1", [task.id]);
    await pipeline.tick();
    expect((await pipeline.get(task.id)).state).toBe("awaiting_ship");
  });

  it("recover runs the watch again for a card at awaiting_ship with no approval, as a host poller", async () => {
    const task = await pipeline.createTask({ title: "watched" });
    await park(task.id, "awaiting_ship");
    const seen: TaskState[] = [];
    pipeline = new TestPipeline(db, (stage) => (stage === "awaiting_ship" ? async () => (seen.push(stage), { outcome: "pass" as const }) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    expect(await pipeline.recover()).toBe(0);
    expect(seen).toEqual(["awaiting_ship"]);
    expect((await pipeline.events(task.id)).some((e) => e.kind === "stage.restarted" && e.payload.stage === "awaiting_ship")).toBe(true);
    expect((await pipeline.get(task.id)).state).toBe("closed");
  });

  it("approving the preview gate starts the watch; the ship approval's own approval starts the merge", async () => {
    const task = await newTask();
    await startAndApprove(task.id);
    expect((await pipeline.get(task.id)).state).toBe("awaiting_ship");
    const before = (await stagesRun(task.id)).filter((s) => s === "awaiting_ship").length;
    await pipeline.decide(task.id, "approved");
    const ran = await stagesRun(task.id);
    expect(ran.filter((s) => s === "awaiting_ship").length).toBe(before + 1);
    expect(ran.slice(-2)).toEqual(["shipping", "reviewing_memory"]);
    expect((await pipeline.get(task.id)).state).toBe("closed");

    const second = await newTask();
    stubs.plan("awaiting_ship", { outcome: "needs_input", detail: { gate: "ship_approval", head: "abc" } });
    await startAndApprove(second.id);
    await pipeline.decide(second.id, "approved");
    // The preview gate approved, then the watch asked the release question: it waits with its own approval.
    expect((await pipeline.get(second.id)).state).toBe("awaiting_ship");
    const open = (await pipeline.approvals(second.id)).find((a) => a.decision === null);
    expect(open?.requested.gate).toBe("ship_approval");
    await pipeline.decide(second.id, "approved");
    expect((await stagesRun(second.id)).slice(-2)).toEqual(["shipping", "reviewing_memory"]);
    expect((await pipeline.get(second.id)).state).toBe("closed");
  });

  it("a shipping run that is not ready hands the card back to the watch; media refresh and the escalation head_moved run e2e", async () => {
    const task = await newTask();
    stubs.plan("shipping", { outcome: "fail", detail: { notReady: true, reason: "CI is red" } });
    await startAndApprove(task.id);
    await pipeline.decide(task.id, "approved");
    const ran = await stagesRun(task.id);
    expect(ran.slice(-4)).toEqual(["shipping", "awaiting_ship", "shipping", "reviewing_memory"]);
    expect((await pipeline.get(task.id)).state).toBe("closed");

    const refresh = await newTask();
    stubs.plan("awaiting_ship", { outcome: "escalated", detail: { escalation: "head_moved", refresh: "media", reason: "a fix changed a scenario" } });
    await startAndApprove(refresh.id);
    await pipeline.decide(refresh.id, "approved");
    expect((await stagesRun(refresh.id)).filter((st) => st === "e2e")).toHaveLength(2);
  });

  it("abort at awaiting_ship with an open approval is still refused", async () => {
    const task = await newTask();
    await startAndApprove(task.id);
    await expect(pipeline.abort(task.id)).rejects.toThrow();
    expect((await pipeline.get(task.id)).state).toBe("awaiting_ship");
  });
});

describe("closing the loop", () => {
  it("logs ship.merged (not task.shipped) with the merge, its method and the pack's facts when shipping passes with a merge, and not otherwise", async () => {
    const merged = await newTask();
    stubs.plan("shipping", { outcome: "pass", detail: { merged: { sha: "m".repeat(40), by: "machine", method: "rebase" }, prUrl: "https://github.com/o/a/pull/3", number: 3 } });
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
    await p.start(merged.id);
    for (let i = 0; i < 2; i++) await p.decide(merged.id, "approved");
    const event = (await p.events(merged.id)).find((e) => e.kind === "ship.merged");
    expect(event?.payload).toMatchObject({ title: merged.title, prUrl: "https://github.com/o/a/pull/3", number: 3, mergedSha: "m".repeat(40), by: "machine", method: "rebase", media: [] });
    expect((await p.events(merged.id)).map((e) => e.kind)).not.toContain("task.shipped");

    stubs.reset();
    const plain = await newTask();
    await p.start(plain.id);
    for (let i = 0; i < 2; i++) await p.decide(plain.id, "approved");
    expect((await p.events(plain.id)).map((e) => e.kind)).not.toContain("ship.merged");
  });
});

describe("a card whose own PR merged while it was outside the ship watch", () => {
  it("ends the way a shipped card ends: ship.merged, the retro, no CI watch or Evidence, and the runner is told the PRs recorded for the card", async () => {
    const ran: string[] = [];
    const seen: Array<number[] | undefined> = [];
    const detail = { merged: { sha: "m".repeat(40), at: "2026-11-10T00:36:48Z", by: "person" }, prUrl: "https://github.com/o/a/pull/214", number: 214, alreadyMerged: true };
    const p = new TestPipeline(db, (stage) => async (context) => {
      ran.push(stage);
      if (stage === "delivering") {
        seen.push(context.recordedPrs);
        return { outcome: "pass", detail, events: [{ at: new Date().toISOString(), kind: "pr.opened", payload: { url: "https://github.com/o/a/pull/214", number: 214 } }] };
      }
      return stubs.runnerFor(stage)(context);
    }, { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await newTask();
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(ran).toContain("reviewing_memory");
    expect(ran).not.toContain("ci_watch");
    expect(ran).not.toContain("evidence");
    expect(seen).toEqual([[]]);
    const events = await p.events(task.id);
    expect(events.find((e) => e.kind === "ship.merged")?.payload).toMatchObject({ prUrl: "https://github.com/o/a/pull/214", number: 214, mergedSha: "m".repeat(40), by: "person" });
  });

  it("hands Deliver the numbers of the PRs it opened for the card, oldest first", async () => {
    const seen: Array<number[] | undefined> = [];
    const opened = (number: number) => ({ outcome: "pass" as const, detail: { prNumber: number }, events: [{ at: new Date().toISOString(), kind: "pr.opened", payload: { url: `u/${number}`, number } }] });
    const results = [opened(214), opened(221), opened(230)];
    const p = new TestPipeline(db, (stage) => async (context) => {
      if (stage === "delivering") return seen.push(context.recordedPrs), results[seen.length - 1]!;
      if (stage === "ci_watch") return { outcome: "fail", detail: { error: "red" } };
      return stubs.runnerFor(stage)(context);
    }, { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await newTask();
    await p.start(task.id);
    for (let i = 0; i < 2; i++) await p.decide(task.id, "approved");
    expect(seen[0]).toEqual([]);
    expect(seen.length).toBeGreaterThan(1);
    expect(seen[1]).toEqual([214]);
  });
});

describe("a PR closed without a merge archives its card", () => {
  const closed = { outcome: "fail" as const, detail: { prClosed: true } };
  const reasons = async (p: Pipeline, id: string) => ({ task: await p.get(id), kinds: (await p.events(id)).map((e) => e.kind) });

  it("the watch answering prClosed archives the card with pr_closed and runs the close step", async () => {
    stubs.plan("awaiting_ship", closed);
    const closes: string[] = [];
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, releaseKept: async (id) => void closes.push(id), closeDeps: { git: gitPort, exec: async () => ({ code: 0, stdout: "", stderr: "" }), worktreeRemove: false } });
    const task = await newTask();
    await p.start(task.id);
    await p.decide(task.id, "approved", undefined, undefined, { approver: "ana" });
    await p.decide(task.id, "approved");
    const out = await reasons(p, task.id);
    expect(out.task).toMatchObject({ state: "archived", archiveReason: "pr_closed" });
    expect(closes).toContain(task.id);
    // The real close step ran (its report is logged), not just the kept-sandbox release.
    expect(out.kinds).toContain("task.closed");
    expect(out.kinds).not.toContain("ship.merged");
  });

  it("shipping answering prClosed archives it too, and an escalation is not what a closed PR becomes", async () => {
    stubs.plan("shipping", closed);
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await newTask();
    await p.start(task.id);
    await p.decide(task.id, "approved", undefined, undefined, { approver: "ana" });
    await p.decide(task.id, "approved");
    expect(await p.get(task.id)).toMatchObject({ state: "archived", archiveReason: "pr_closed" });
  });

  it("prClosed from any other stage is just a failure: nothing but those two stages archives on it", async () => {
    stubs.plan("evidence", closed);
    const task = await newTask();
    await pipeline.start(task.id);
    await pipeline.decide(task.id, "approved", undefined, undefined, { approver: "ana" });
    expect((await pipeline.get(task.id)).state).not.toBe("archived");
  });
});

describe("the Build Report and the Verify Report ride on the finishes", () => {
  const finish = async (id: string, stage: string) => (await pipeline.events(id)).filter((e) => e.kind === "stage.finished" && e.payload.stage === stage).at(-1);

  it("attaches the Build Report to the passing implementing finish and the Verify Report to the passing ci_watch finish", async () => {
    stubs.plan("implementing", { outcome: "pass", run: { outputCommit: "b17" }, detail: { scope: { facts: { changed: ["src/a.ts"], undeclared: [], removedTests: [] } } } });
    stubs.plan("verifying", { outcome: "pass", detail: { findings: [{ path: "src/a.ts", line: 2, severity: "nit", title: "name", body: "b", confidence: 0.5 }], results: [{ outcome: "pass" }] } });
    stubs.plan("delivering", { outcome: "pass", detail: { prNumber: 42 } });
    const task = await newTask();
    await startAndApprove(task.id);
    expect((await pipeline.get(task.id)).state).toBe("awaiting_ship");

    const build = (await finish(task.id, "implementing"))?.payload.detail as { report?: { headSha: string; diffSummary: { files: string[] }; scopeCheck: { clean: boolean } } };
    expect(build.report).toMatchObject({ headSha: "b17", diffSummary: { files: ["src/a.ts"] }, scopeCheck: { clean: true }, version: 2 });
    const verify = (await finish(task.id, "ci_watch"))?.payload.detail as { report?: { prNumber: number; findings: { title: string }[]; tests: { total: number } } };
    expect(verify.report).toMatchObject({ prNumber: 42, tests: { total: 1 }, version: 2 });
    expect(verify.report?.findings.map((f) => f.title)).toEqual(["name"]);

    const reports = await pipeline.reports(task.id);
    expect(reports.build).toMatchObject({ headSha: "b17" });
    expect(reports.verify).toMatchObject({ prNumber: 42 });
  });

  it("leaves a failing finish without a report, and the reports null before their stage passed", async () => {
    stubs.plan("implementing", { outcome: "fail" });
    const task = await newTask();
    await startAndApprove(task.id);
    const first = (await pipeline.events(task.id)).find((e) => e.kind === "stage.finished" && e.payload.stage === "implementing");
    expect(first?.payload).toMatchObject({ status: "failed" });
    expect(first?.payload.detail).toBeUndefined();
    expect(await pipeline.reports((await newTask()).id)).toEqual({ build: null, verify: null });
  });
});

describe("the rows the diagram names that had none", () => {
  const kinds = async (id: string) => (await pipeline.events(id)).map((e) => e.kind);

  it("logs verify.findings, ci.status and evidence.media_ready once, with counts only, beside the finishes", async () => {
    stubs.plan("verifying", { outcome: "pass", detail: { findings: [{ path: "a", line: 1, severity: "bug", title: "free text", body: "more free text", confidence: 1 }] } });
    stubs.plan("ci_watch", { outcome: "pass", detail: { checks: [{ name: "a", state: "SUCCESS" }, { name: "b", state: "FAILURE" }] } });
    stubs.plan("evidence", { outcome: "pass", detail: { artifactCount: 2 } });
    const task = await newTask();
    await startAndApprove(task.id);
    const events = await pipeline.events(task.id);
    const row = (kind: string) => events.filter((e) => e.kind === kind);
    expect(row("verify.findings").map((e) => e.payload)).toEqual([{ count: 1, blockers: 1, shouldFix: 0, nits: 0 }]);
    expect(row("ci.status").map((e) => e.payload)).toEqual([{ state: "red", total: 2, failed: 1 }]);
    expect(row("evidence.media_ready").map((e) => e.payload)).toEqual([{ count: 2 }]);
    expect(JSON.stringify(row("verify.findings"))).not.toContain("free text");
  });

  it("logs card.fast_lane when triage chose the fast lane, and nothing for the plan route", async () => {
    const plain = await newTask();
    await pipeline.start(plain.id);
    expect(await kinds(plain.id)).not.toContain("card.fast_lane");
    stubs.plan("triage", { outcome: "pass", detail: { outcome: "fast_lane" } });
    const fast = await newTask();
    await pipeline.start(fast.id);
    expect((await kinds(fast.id)).filter((k) => k === "card.fast_lane")).toHaveLength(1);
  });
});
