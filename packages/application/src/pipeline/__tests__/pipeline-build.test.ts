import { TestPipeline } from "@hardness/testing/pipeline";
import { factoryConfigOf } from "@hardness/contracts";
import { previewOn } from "@hardness/testing/policies";

import { type EngineId, type TaskState } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { StubStages } from "../stages/stubs.ts";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { tagged } from "@application/agents/decision-truth.ts";
import type { StageContext, StageResult, StageRunner } from "@application/shared/ports.ts";
import { PgTaskStore } from "@hardness/testing/adapters/persistence";
import { freshTestDatabase } from "@hardness/testing/database";
import { Pipeline, testPathsIn } from "../pipeline.ts";
import { DEFAULT_POLICY } from "@hardness/domain/projects";
import { gitPort } from "@hardness/testing/adapters/git";
import { fail } from "./pipeline-fixture.ts";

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

describe("a plan found wrong comes back to the planner with its evidence", () => {
  const seen: Array<NonNullable<StageContext["replan"]> | undefined> = [];
  const capturing = (stage: TaskState): StageRunner => {
    const inner = stubs.runnerFor(stage);
    return (context) => {
      if (stage === "test_design") seen.push(context.replan);
      return inner(context);
    };
  };
  const wrong = (from: "implementing" | "verifying") => ({ outcome: "escalated" as const, detail: { escalation: "plan_wrong", reason: "the plan names a module that does not exist", error: `tsc: cannot find module x\n${"noise ".repeat(600)}last line`, findings: [{ title: "x is missing", path: "a.ts", line: 3 }], from } });

  it("keeps the evidence when a person sends the re-plan back at its gate", async () => {
    seen.length = 0;
    const p = new TestPipeline(db, capturing, { inline: true, policies: previewOn, hasConfig: () => true });
    stubs.plan("verifying", wrong("verifying"));
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(seen).toHaveLength(2);
    await p.decide(task.id, "sent_back", "the scenarios are short");
    expect(seen).toHaveLength(3);
    expect(seen[2]).toEqual(seen[1]);
  });

  it.each(["implementing", "verifying"] as const)("from %s: the plan stage runs again, the record is untouched, and the planner is told who raised it, why and the output's tail", async (from) => {
    seen.length = 0;
    const p = new TestPipeline(db, capturing, { inline: true, policies: previewOn, hasConfig: () => true });
    stubs.plan(from, wrong(from));
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    const recordBefore = (await p.get(task.id)).record;
    await p.decide(task.id, "approved");
    expect(seen[0]).toBeUndefined();
    expect(seen.length).toBe(2);
    expect(seen[1]).toMatchObject({ raised_by: from, reason: "the plan names a module that does not exist", findings: ["a.ts:3 x is missing"], output: expect.stringMatching(/last line$/) });
    expect(seen[1]!.output!.length).toBeLessThanOrEqual(2000);
    expect((await p.get(task.id)).record).toEqual(recordBefore);
    expect((await p.events(task.id)).some((e) => e.kind === "transition" && e.payload.to === "triage" && e.payload.from !== "draft")).toBe(false);
  });

  it("a second plan_wrong on the same card escalates to a person", async () => {
    seen.length = 0;
    const p = new TestPipeline(db, capturing, { inline: true, policies: previewOn, hasConfig: () => true });
    stubs.plan("implementing", wrong("implementing"), wrong("implementing"));
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect((await p.get(task.id)).state).toBe("awaiting_approval");
    await p.decide(task.id, "approved");
    expect((await p.get(task.id)).state).toBe("escalated");
  });

  const thin = {
    outcome: "pass" as const,
    detail: {
      brief: "b",
      criteria: ["c1"],
      assumptions: [],
      slices: [{ title: "s", est_loc: 5, touchpoints: ["a.ts"], acceptance: ["ok"] }],
      cases: [],
      plan: { goal: "g", steps: [{ id: "P1", title: "s", est_loc: 5, touchpoints: ["a.ts"], acceptance: ["ok"], files: ["a.ts"] }], acceptance_criteria: [{ id: "C1", text: "c1" }], out_of_scope: [], assumptions: [], rollback: "revert", version: 2 },
      risk: { level: "low", scores: {} },
    },
  };

  it("the entry contract: a v2.2 gate missing a scenario and a map goes back to the planner with the list, once, and a row on the stream", async () => {
    seen.length = 0;
    const p = new TestPipeline(db, capturing, { inline: true, policies: previewOn, hasConfig: () => true });
    stubs.plan("test_design", thin, thin);
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await new PgTaskStore(db).updateTask(task.id, { record: { goal: "g" } as never });
    await p.decide(task.id, "approved");
    expect(seen.length).toBe(2);
    expect(seen[1]).toMatchObject({ raised_by: "the machine's check before the build", reason: expect.stringMatching(/scenario for criterion C1.*code map/) });
    expect((await p.events(task.id)).filter((e) => e.kind === "build.entry_contract")).toHaveLength(1);
    expect((await p.get(task.id)).state).toBe("awaiting_approval");
    await p.decide(task.id, "approved");
    expect((await p.get(task.id)).state).toBe("escalated");
  });

  it("the entry contract: a gate approved before v2.2 (brief, slices, a case, no plan object) still builds", async () => {
    const ran: TaskState[] = [];
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async () => (ran.push(stage), { outcome: "fail" as const }) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(ran).toContain("implementing");
  });

  it("a plan stage that runs for any other reason carries no replan", async () => {
    seen.length = 0;
    const p = new TestPipeline(db, capturing, { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "sent_back", "again");
    expect(seen.every((r) => r === undefined)).toBe(true);
  });
});

describe("why Build escalated is a typed decision", () => {
  const choice = (label: string, confidence: number) => ({ reason: { choice: label, confidence } });
  const agentStop = (word: string) => ({ outcome: "escalated" as const, detail: { escalation: word, reason: "I cannot go on", summary: "stopped at slice 2", error: "Error: boom at a.ts:3" } });
  const build = (decide: ((pack: string, check: unknown) => Promise<Record<string, unknown>>) | null, implementing: StageRunner) =>
    new TestPipeline(db, (stage) => (stage === "implementing" ? implementing : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true, escalationDecide: { decide: decide as never } });
  const approvedCard = async (p: Pipeline) => {
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    return task.id;
  };
  const lastMove = async (p: Pipeline, id: string) => (await p.events(id)).findLast((e) => e.kind === "transition" && e.payload.to === "escalated")?.payload;

  it("takes the decision's reason over the agent's word, routes by it, and keeps the agent's word beside it on the gate with the confidence, the summary and the output's tail", async () => {
    const asked: unknown[] = [];
    const p = build(async (pack, check) => (asked.push([pack, check]), choice("env_broken", 0.9)), async () => agentStop("plan_wrong"));
    const id = await approvedCard(p);
    expect(asked).toHaveLength(1);
    expect(await lastMove(p, id)).toMatchObject({ escalation: "env_broken" });
    const gate = (await p.approvals(id)).find((a) => a.kind === "escalated")!;
    expect(gate.requested).toMatchObject({ escalationDecision: { reason: "env_broken", confidence: 0.9, source: "decision", agentReason: "plan_wrong" }, summary: "stopped at slice 2", outputTail: expect.stringContaining("boom at a.ts:3") });
  });

  it("sends a decided plan_wrong back to the planner, once", async () => {
    const seen: string[] = [];
    const p = build(async () => choice("plan_wrong", 0.95), async () => (seen.push("run"), agentStop("other")));
    await approvedCard(p);
    expect(seen.length).toBe(1);
    expect((await p.events((await p.list())[0]!.id)).some((e) => e.kind === "transition" && e.payload.to === "test_design" && e.payload.escalation === "plan_wrong")).toBe(true);
  });

  it("is `other` for a person under the bar, and leaves the agent's word when no decision can run", async () => {
    const low = build(async () => choice("plan_wrong", 0.3), async () => agentStop("flaky_tests"));
    expect(await lastMove(low, await approvedCard(low))).toMatchObject({ escalation: "other" });
    const none = build(null, async () => agentStop("flaky_tests"));
    expect(await lastMove(none, await approvedCard(none))).toMatchObject({ escalation: "flaky_tests" });
  });

  it("does not give the judge the machine's own spent-budget sentence as the agent's words", async () => {
    const asked: Array<{ escalation: { agentWord?: string; facts: unknown } }> = [];
    const events = spentLedger("red");
    const p = build(async (_pack, check) => (asked.push(check as never), choice("too_complex", 0.9)), async () => ({ outcome: "fail" as const, events }));
    await approvedCard(p);
    expect(asked.length).toBeGreaterThan(0);
    for (const check of asked) {
      expect(check.escalation).not.toHaveProperty("agentWord");
      expect(JSON.stringify(check.escalation.facts)).toMatch(/budget/i);
    }
  });

  it("ends a spent budget at a person as the typed kind budget, whatever the decision called it, with no more runs", async () => {
    const ran: number[] = [];
    const events = Array.from({ length: 16 }, (_, i) => ({ at: new Date(i).toISOString(), kind: i % 2 ? "slice.green" : "slice.red", payload: { id: 1 } }));
    const p = build(async () => choice("flaky_tests", 0.9), async () => (ran.push(1), { outcome: "fail" as const, events, detail: { error: "FAIL a.test.ts" } }));
    const id = await approvedCard(p);
    expect(ran).toHaveLength(1);
    expect(await lastMove(p, id)).toMatchObject({ escalation: "budget" });
    // The gate says so too, so the board and the machine's table (`STOPS.budget`) agree without reading the reason's words.
    const gate = (await p.approvals(id)).find((a) => a.kind === "escalated" && a.decision === null);
    expect(gate?.requested).toMatchObject({ escalation: "budget", escalationDecision: { reason: "budget" } });
    expect(gate?.requested.auto).toBeNull();
  });

  // Sixteen ledger rows spend the iterations; `tail` says how the ledger ends: slices landing (a green last) or one slice red again and again.
  const spentLedger = (tail: "green" | "red") => Array.from({ length: 16 }, (_, i) => ({ at: new Date(i).toISOString(), kind: tail === "red" && i >= 14 ? "slice.red" : i % 2 ? "slice.green" : "slice.red", payload: { id: 1 } }));

  it("gives a decided too_complex the stronger model once, when the ledger ends on a slice red after real attempts, with one fresh full budget counted from its own start, then a person, and never twice", async () => {
    const ran: number[] = [];
    const events = spentLedger("red");
    const p = build(async () => choice("too_complex", 0.9), async () => (ran.push(1), { outcome: "fail" as const, events }));
    const id = await approvedCard(p);
    expect(ran).toHaveLength(2);
    expect((await p.events(id)).filter((e) => e.kind === "build.budget_reset")).toHaveLength(1);
    expect(await lastMove(p, id)).toMatchObject({ escalation: "budget" });
    expect((await p.get(id)).state).toBe("escalated");
  });

  it("does not give a decided too_complex the stronger model when the ledger shows no real attempts: a spent budget alone is no evidence of difficulty", async () => {
    const ran: number[] = [];
    const events = spentLedger("green");
    const p = build(async () => choice("too_complex", 0.9), async () => (ran.push(1), { outcome: "fail" as const, events }));
    const id = await approvedCard(p);
    expect(ran).toHaveLength(1);
    expect((await p.get(id)).state).toBe("escalated");
    expect(await lastMove(p, id)).toMatchObject({ escalation: "budget" });
    expect((await p.events(id)).filter((e) => e.kind === "build.budget_reset")).toHaveLength(0);
    expect((await p.events(id)).find((e) => e.kind === "build.stronger_skipped")?.payload).toMatchObject({ why: expect.stringMatching(/no slice shows real attempts/) });
  });

  it("does not give it the stronger model after a run whose failures were the environment's, whatever the ledger says", async () => {
    const ran: number[] = [];
    const p = build(async () => choice("too_complex", 0.9), async () => (ran.push(1), { outcome: "fail" as const, events: spentLedger("red"), detail: { fault: "environment" } }));
    const id = await approvedCard(p);
    expect(ran).toHaveLength(1);
    expect((await p.events(id)).find((e) => e.kind === "build.stronger_skipped")?.payload).toMatchObject({ why: expect.stringMatching(/environment/) });
  });

  it("gives an escalation the machine made, the run cap, a reason too", async () => {
    let failures = 0;
    const p = build(null, async () => ({ outcome: "fail" as const, detail: { error: `a different failure ${failures++}` } }));
    const id = await approvedCard(p);
    expect((await p.get(id)).state).toBe("escalated");
    expect(await lastMove(p, id)).toMatchObject({ escalation: "other", reason: expect.stringMatching(/implementer used all|failed/) });
  });

  it("decides a service or container that never started by fact: env_broken, no model asked", async () => {
    const asked: unknown[] = [];
    const p = build(async (...a) => (asked.push(a), choice("flaky_tests", 0.9)), async () => ({ outcome: "fail" as const, detail: { error: "service db not ready", envBroken: true } }));
    const id = await approvedCard(p);
    expect(asked).toEqual([]);
    expect(await lastMove(p, id)).toMatchObject({ escalation: "env_broken" });
  });
});

describe("what a person does after an escalation", () => {
  const stop = { outcome: "escalated" as const, detail: { escalation: "other", reason: "stuck", summary: "stopped", error: "boom" } };
  const learned: Array<Record<string, unknown>> = [];
  const written: Array<{ corrected: string | null; commits: unknown }> = [];
  const sinces: string[] = [];
  const make = (decide: unknown = async () => tagged({ answer: { reason: { choice: "flaky_tests", confidence: 0.9 } }, recordId: "rec-9" })) =>
    new TestPipeline(db, (stage) => (stage === "implementing" ? async () => stop : stubs.runnerFor(stage)), {
      policies: previewOn,
      inline: true,
      hasConfig: () => true,
      escalationDecide: { decide: decide as never },
      truth: { learned: async (fact: Record<string, unknown>) => (learned.push(fact), true) } as never,
      escalationTruth: async (_task, _approval, commits, corrected) => (written.push({ corrected, commits }), "/gt/escalation.json"),
      headOf: async () => "d".repeat(40),
      commitsSince: async (_worktree, since) => (sinces.push(since), [{ sha: "a".repeat(40), files: [{ path: "src/a.ts", added: 2, removed: 1 }] }]),
    });
  const escalatedCard = async (p: Pipeline) => {
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    return task.id;
  };

  it("labels the decision record with the reason a person corrects it to, and does not move a card that already waits for a person", async () => {
    learned.length = 0;
    const p = make();
    const id = await escalatedCard(p);
    expect((await p.get(id)).state).toBe("escalated");
    const gate = (await p.approvals(id)).find((a) => a.kind === "escalated")!;
    expect(gate.requested).toMatchObject({ escalationDecision: { reason: "flaky_tests", recordId: "rec-9" } });
    const after = await p.correctEscalationReason(id, "env_broken");
    expect(after.state).toBe("escalated");
    expect(learned).toEqual([expect.objectContaining({ pack: "escalation_reason", recordId: "rec-9", label: { reason: { choice: "env_broken" } }, source: "escalation_correction", taskId: id })]);
    expect((await p.events(id)).filter((e) => e.kind === "escalation.corrected")).toEqual([expect.objectContaining({ payload: expect.objectContaining({ from: "flaky_tests", to: "env_broken" }) })]);
  });

  it("a card resumed with no correction confirms the reason the machine gave, as an outcome; a correction first leaves the person's word alone", async () => {
    learned.length = 0;
    const plain = make();
    const id = await escalatedCard(plain);
    await plain.decide(id, "approved");
    expect(learned).toEqual([expect.objectContaining({ pack: "escalation_reason", recordId: "rec-9", label: { reason: { choice: "flaky_tests" } }, source: "escalation_resumed", kind: "outcome", taskId: id })]);
    learned.length = 0;
    const corrected = make();
    const other = await escalatedCard(corrected);
    await corrected.correctEscalationReason(other, "env_broken");
    learned.length = 0;
    await corrected.decide(other, "approved");
    expect(learned).toEqual([]);
  });

  it("takes the enum only, and only at an escalated gate", async () => {
    const p = make();
    const id = await escalatedCard(p);
    await expect(p.correctEscalationReason(id, "head_moved")).rejects.toThrow(/reason/);
    await expect(p.correctEscalationReason(id, "because I said so")).rejects.toThrow(/reason/);
    const other = await p.createTask({ title: "Other" });
    await expect(p.correctEscalationReason(other.id, "env_broken")).rejects.toThrow(/escalat/i);
  });

  it("records, when a person resumes the card, the commits made since the escalation as ground truth (names and counts) beside the decision, with the corrected reason", async () => {
    written.length = 0;
    const p = make();
    const id = await escalatedCard(p);
    await new PgTaskStore(db).updateTask(id, { worktreePath: "/work/t" });
    await p.correctEscalationReason(id, "env_broken");
    await p.decide(id, "approved", "fixed it");
    // The escalated gate stored HEAD's sha when it opened; the record reads the commits after that sha, never after a date.
    expect(sinces).toEqual(["d".repeat(40)]);
    expect((await p.approvals(id)).find((a) => a.kind === "escalated")!.requested.headSha).toBe("d".repeat(40));
    expect(written).toEqual([{ corrected: "env_broken", commits: [{ sha: "a".repeat(40), files: [{ path: "src/a.ts", added: 2, removed: 1 }] }] }]);
    expect((await p.events(id)).some((e) => e.kind === "ground_truth.written" && e.payload.path === "/gt/escalation.json")).toBe(true);
  });
});

describe("the tests commit a later run of the card may trust", () => {
  it("hands a run the sha the machine itself recorded on an earlier finish row, and nothing for a sha that is not a sha", async () => {
    const seen: Array<string | undefined> = [];
    const results = [
      { outcome: "fail" as const, detail: { testsStep: { status: "committed", commit: "abc1234def" } } },
      { outcome: "fail" as const, detail: { testsStep: { status: "committed", commit: "not a sha; rm -rf" } } },
      { outcome: "fail" as const },
    ];
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async (context) => (seen.push(context.testsCommit), results[Math.min(seen.length - 1, results.length - 1)]!) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(seen[0]).toBeUndefined();
    expect(seen[1]).toBe("abc1234def");
    // The newest finish row with a sha wins; a malformed one is ignored.
    expect(seen[2]).toBe("abc1234def");
  });

  it("counts a file the machine settled in a conflict with the default branch as declared for later runs, and no other file", async () => {
    const seen: Array<string[] | undefined> = [];
    const p = new TestPipeline(
      db,
      (stage) =>
        stage === "implementing"
          ? async (context) => {
              seen.push(context.acceptedOutOfMap);
              if (seen.length === 1) await context.emit?.("card.conflicts_settled", { files: ["apps/client/src/main.tsx"] });
              return { outcome: "fail" as const, detail: { error: `different ${seen.length}` } };
            }
          : stubs.runnerFor(stage),
      { inline: true, policies: previewOn, hasConfig: () => true },
    );
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(seen[1]).toEqual(["apps/client/src/main.tsx"]);
    expect((await p.events(task.id)).find((e) => e.kind === "scope.conflict_files")?.payload).toMatchObject({ files: ["apps/client/src/main.tsx"] });
  });

  it("hands a run the tests commit and start its branch holds, over a stale record (DISCOVER-300: develop moved twice)", async () => {
    const seen: Array<[string | undefined, string | undefined]> = [];
    const [tests, start] = ["b".repeat(40), "c".repeat(40)];
    const git = { ...gitPort, cardAnchor: async (_path: string, id8: string, hint: string | null) => (id8.length === 8 && hint === "abc1234def" ? { testsCommit: tests, start } : null) };
    const p = new TestPipeline(
      db,
      (stage) =>
        stage === "implementing"
          ? async (context) => (seen.push([context.testsCommit, context.firstInputCommit]), { outcome: "fail" as const, detail: { testsStep: { status: "committed", commit: "abc1234def" } } })
          : stubs.runnerFor(stage),
      { inline: true, policies: previewOn, hasConfig: () => true, git },
    );
    const task = await p.createTask({ title: "Login" });
    await new PgTaskStore(db).updateTask(task.id, { worktreePath: "/wt/card", repoPath: "/repos/app" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(seen[1]).toEqual([tests, start]);
  });

  it("hands the next run the copy the machine's own rebase made of the tests commit, even when a later finish row still names the old sha (DISCOVER-301)", async () => {
    const seen: Array<string | undefined> = [];
    const p = new TestPipeline(
      db,
      (stage) =>
        stage === "implementing"
          ? async (context) => {
              seen.push(context.testsCommit);
              // The second run moves the card onto the latest default branch: its tests commit is replayed under a new sha.
              if (seen.length === 2) await context.emit?.("card.on_latest_default", { from: "f".repeat(40), to: "e".repeat(40), base: "d".repeat(40), testsFrom: "abc1234def", testsCommit: "c0ffee1234" });
              return { outcome: "fail" as const, detail: { testsStep: { status: "committed", commit: "abc1234def" } } };
            }
          : stubs.runnerFor(stage),
      { inline: true, policies: previewOn, hasConfig: () => true },
    );
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(seen[1]).toBe("abc1234def");
    expect(seen[2]).toBe("c0ffee1234");
  });
});

describe("the commit the card's first implementing run started from", () => {
  it("is read from the machine's own stage run rows and handed to every later run, whatever a later run started from", async () => {
    const seen: Array<string | undefined> = [];
    const started = ["a".repeat(40), "b".repeat(40), "c".repeat(40)];
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async (context) => (seen.push(context.firstInputCommit), await context.started?.({ container: "c", inputCommit: started[seen.length - 1]! }), { outcome: "fail" as const, detail: { error: `different ${seen.length}` } }) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(seen[0]).toBeUndefined();
    expect(seen[1]).toBe("a".repeat(40));
    expect(seen[2]).toBe("a".repeat(40));
  });

  it("is handed to Verify too, so its red checks are asked at the card's own start and not at the checkout's fork point (DISCOVER-301)", async () => {
    const atVerify: Array<string | undefined> = [];
    const p = new TestPipeline(
      db,
      (stage) =>
        stage === "implementing"
          ? async (context) => (await context.started?.({ container: "c", inputCommit: "a".repeat(40) }), { outcome: "pass" as const, detail: {} })
          : stage === "verifying"
            ? async (context) => (atVerify.push(context.firstInputCommit), stubs.runnerFor(stage)(context))
            : stubs.runnerFor(stage),
      { inline: true },
    );
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(atVerify[0]).toBe("a".repeat(40));
  });

  it("is handed to the browser stage too, so it picks the card's own files and not the default branch's", async () => {
    const atE2e: Array<string | undefined> = [];
    const p = new TestPipeline(
      db,
      (stage) =>
        stage === "implementing"
          ? async (context) => (await context.started?.({ container: "c", inputCommit: "a".repeat(40) }), { outcome: "pass" as const, detail: {} })
          : stage === "e2e"
            ? async (context) => (atE2e.push(context.firstInputCommit), stubs.runnerFor(stage)(context))
            : stubs.runnerFor(stage),
      { inline: true },
    );
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(atE2e[0]).toBe("a".repeat(40));
  });

  it("follows a card the machine moved to the latest default branch before it had commits of its own: the newest run base under the branch's base", async () => {
    const seen: Array<string | undefined> = [];
    const [old, moved] = ["a".repeat(40), "b".repeat(40)];
    // The branch's base is the moved-to commit; the old base is its ancestor.
    const git = { ...gitPort, branchBase: async () => moved, isAncestor: async (_path: string, ancestor: string, descendant: string) => ancestor === old && descendant === moved };
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async (context) => (seen.push(context.firstInputCommit), await context.started?.({ container: "c", inputCommit: seen.length === 1 ? old : moved }), { outcome: "fail" as const, detail: { error: `different ${seen.length}` } }) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true, git });
    const task = await p.createTask({ title: "Login" });
    await new PgTaskStore(db).updateTask(task.id, { worktreePath: "/wt/card", repoPath: "/repos/app" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(seen[1]).toBe(old);
    expect(seen[2]).toBe(moved);
  });

  it("follows a card the sweep rebased onto the latest default branch because its base was red too: the event's new base, while the branch holds it", async () => {
    const seen: Array<string | undefined> = [];
    const [old, rebased, head] = ["a".repeat(40), "c".repeat(40), "d".repeat(40)];
    // The card's commits sit on the new base after the rebase; the old run base is still an ancestor of it.
    const git = { ...gitPort, headCommit: async () => head, branchBase: async () => rebased, isAncestor: async (_path: string, ancestor: string, descendant: string) => (ancestor === rebased && descendant === head) || (ancestor === old && descendant === rebased) };
    const p = new TestPipeline(
      db,
      (stage) =>
        stage === "implementing"
          ? async (context) => {
              seen.push(context.firstInputCommit);
              await context.started?.({ container: "c", inputCommit: old });
              if (seen.length === 1) await context.emit?.("build.rebased_on_default", { from: "b".repeat(40), to: "d".repeat(40), base: rebased, why: "base red" });
              return { outcome: "fail" as const, detail: { error: `different ${seen.length}` } };
            }
          : stubs.runnerFor(stage),
      { inline: true, policies: previewOn, hasConfig: () => true, git },
    );
    const task = await p.createTask({ title: "Login" });
    await new PgTaskStore(db).updateTask(task.id, { worktreePath: "/wt/card", repoPath: "/repos/app" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(seen[1]).toBe(rebased);
  });

  it("follows the newest logged move that stuck, when a later logged move never reached the branch (DISCOVER-300: a run moved the card in its container, then stopped)", async () => {
    const seen: Array<string | undefined> = [];
    const [old, stuck, lost, head] = ["a".repeat(40), "c".repeat(40), "e".repeat(40), "d".repeat(40)];
    // The branch holds the first move's base; the second move's base is not under the branch's head.
    const git = { ...gitPort, headCommit: async () => head, branchBase: async () => old, isAncestor: async (_path: string, ancestor: string, descendant: string) => (ancestor === stuck && descendant === head) || (ancestor === old && descendant === stuck) };
    const p = new TestPipeline(
      db,
      (stage) =>
        stage === "implementing"
          ? async (context) => {
              seen.push(context.firstInputCommit);
              await context.started?.({ container: "c", inputCommit: old });
              if (seen.length === 1) {
                await context.emit?.("build.rebased_on_default", { from: "b".repeat(40), to: head, base: stuck, why: "base red" });
                await context.emit?.("card.on_latest_default", { from: head, to: "f".repeat(40), base: lost });
              }
              return { outcome: "fail" as const, detail: { error: `different ${seen.length}` } };
            }
          : stubs.runnerFor(stage),
      { inline: true, policies: previewOn, hasConfig: () => true, git },
    );
    const task = await p.createTask({ title: "Login" });
    await new PgTaskStore(db).updateTask(task.id, { worktreePath: "/wt/card", repoPath: "/repos/app" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(seen[1]).toBe(stuck);
  });
});

describe("the base commit of a run that starts several containers", () => {
  it("stays the first container's commit when the implementer then starts on the tests commit, for every later run", async () => {
    const seen: Array<string | undefined> = [];
    const base = "a".repeat(40);
    const testsCommit = "b".repeat(40);
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async (context) => (seen.push(context.firstInputCommit), await context.started?.({ container: "w", inputCommit: base }), await context.started?.({ container: "i", inputCommit: testsCommit }), { outcome: "fail" as const, detail: { error: `different ${seen.length}` } }) : stubs.runnerFor(stage)), { inline: true, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(seen[0]).toBeUndefined();
    expect(seen[1]).toBe(base);
    expect(seen[2]).toBe(base);
  });
});

describe("a scope problem gets one fix pass, then a person", () => {
  const red = { outcome: "fail" as const, detail: { scopeRed: true, error: "scope check failed" }, findings: [{ path: "x.ts", line: 0, start_line: null, severity: "scope", title: "file outside the plan, not declared", body: "revert it", suggestion_code: null, confidence: 1 }] };

  it("runs the implementer once more after the first scope red, with the issues as findings, and escalates the second with the reason undeclared_scope", async () => {
    const ran: Array<number> = [];
    const seenFindings: unknown[] = [];
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async (context) => (ran.push(1), seenFindings.push(context.priorFindings), red) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(ran).toHaveLength(2);
    expect(seenFindings[1]).toEqual([expect.objectContaining({ severity: "scope" })]);
    expect((await p.get(task.id)).state).toBe("escalated");
    const moved = (await p.events(task.id)).findLast((e) => e.kind === "transition" && e.payload.to === "escalated");
    expect(moved?.payload).toMatchObject({ escalation: "undeclared_scope" });
  });

  it.each(["merge_conflict", "design_budget"] as const)("keeps %s, a fact the machine set on the ui-designer's end, as the decided reason: the Build rewrite to `other` does not touch it, and no model is asked", async (fact) => {
    const asked: unknown[] = [];
    const escalated = { outcome: "escalated" as const, detail: { escalation: fact, escalationFact: fact, reason: `the machine says ${fact}`, options: [] } };
    const decide = async (...args: unknown[]) => (asked.push(args), { reason: { choice: "too_complex", confidence: 0.99 } });
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async () => escalated : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true, escalationDecide: { decide: decide as never } });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect((await p.get(task.id)).state).toBe("escalated");
    const moved = (await p.events(task.id)).findLast((e) => e.kind === "transition" && e.payload.to === "escalated");
    expect(moved?.payload).toMatchObject({ escalation: fact });
    expect(asked).toEqual([]);
  });

  it("counts scope reds afresh after a person approves the escalation: the next run gets its fix pass again (DISC-53: four false reds before a fix made the first real one escalate at once)", async () => {
    const ran: Array<number> = [];
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async () => (ran.push(1), red) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(ran).toHaveLength(2);
    expect((await p.get(task.id)).state).toBe("escalated");
    await p.decide(task.id, "approved");
    expect(ran).toHaveLength(4);
    expect((await p.get(task.id)).state).toBe("escalated");
  });

  it("does not count a red that is not a scope red (a failing run of any other kind) against the one fix pass", async () => {
    const ran: Array<number> = [];
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async () => (ran.push(1), ran.length === 1 ? red : { outcome: "fail" as const }) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(ran.length).toBeGreaterThan(2);
  });
});

describe("Build's budget", () => {
  const events = (n: number) => Array.from({ length: n }, (_, i) => ({ at: new Date(i).toISOString(), kind: i % 2 ? "slice.green" : "slice.red", payload: { id: 1 } }));

  it("lets a test change through to the re-plan when the budget is spent: the plan gate is a person's decision, and approving resets the budget (DISC-53)", async () => {
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async () => ({ outcome: "test_change" as const, events: events(16), detail: { request: "unlock apps/admin/src/x.test.ts", summary: "a locked test mocks a retired procedure", reason: "the implementer asks to change a locked test" } }) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    const moved = (await p.events(task.id)).find((e) => e.kind === "transition" && e.payload.from === "implementing" && e.payload.to === "test_design");
    expect(moved?.payload.outcome).toBe("test_change");
    expect((await p.events(task.id)).some((e) => e.kind === "transition" && e.payload.from === "implementing" && e.payload.to === "escalated")).toBe(false);
  });

  it("scales the budget with the approved plan's slices, so a big plan is not cut at 15 iterations", async () => {
    const ran: string[] = [];
    const slices = Array.from({ length: 13 }, (_, i) => ({ title: `slice ${i + 1}`, touchpoints: [`src/s${i}.ts`] }));
    stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["c1"], slices, risk: { level: "low", scores: {} } } });
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async () => (ran.push(stage), ran.length === 1 ? { outcome: "fail" as const, events: events(16) } : { outcome: "pass" as const }) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    // 16 iterations is under 13 slices x 3: the implementer runs again.
    expect(ran.length).toBeGreaterThan(1);
    expect((await p.events(task.id)).some((e) => e.kind === "build.budget")).toBe(false);
  });

  it("escalates a card whose iterations are spent instead of running the implementer again, with the numbers", async () => {
    const ran: string[] = [];
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async () => (ran.push(stage), { outcome: "fail" as const, events: events(16) }) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(ran).toHaveLength(1);
    const after = await p.get(task.id);
    expect(after.state).toBe("escalated");
    const gate = (await p.events(task.id)).findLast((e) => e.kind === "transition" && e.payload.to === "escalated");
    expect(gate?.payload.reason).toMatch(/budget is spent: 16 of 15 iterations/);
    expect((await p.events(task.id)).some((e) => e.kind === "build.budget")).toBe(true);
  });

  it("runs Build again with a fresh budget when a person approves the spent-budget escalation, once per approval", async () => {
    const ran: string[] = [];
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async () => (ran.push(stage), { outcome: "fail" as const, events: events(16) }) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(ran).toHaveLength(1);
    expect((await p.get(task.id)).state).toBe("escalated");
    // Approving the spent budget runs the implementer again, which it never did before (the same spent budget escalated at once).
    await p.decide(task.id, "approved");
    expect(ran).toHaveLength(2);
    expect((await p.events(task.id)).filter((e) => e.kind === "build.budget_reset")).toHaveLength(1);
  });

  it("starts Build with a fresh budget when a person approves a plan made after Build already ran, and logs the first approval of a plan with nothing to reset as no reset", async () => {
    const ran: string[] = [];
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async () => (ran.push(stage), { outcome: "fail" as const, events: events(16) }) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(ran).toHaveLength(1);
    expect((await p.events(task.id)).filter((e) => e.kind === "build.budget_reset")).toHaveLength(0);
    expect((await p.get(task.id)).state).toBe("escalated");
    // The person sends the card back to be planned again, then approves the new plan.
    await p.decide(task.id, "sent_back", "re-plan it");
    expect((await p.get(task.id)).state).toBe("awaiting_approval");
    await p.decide(task.id, "approved");
    // The new plan's Build runs on a budget of its own instead of escalating on the old one at once.
    expect(ran).toHaveLength(2);
    expect((await p.events(task.id)).filter((e) => e.kind === "build.budget_reset")).toHaveLength(1);
  });

  it("counts the runtime's tokens from the finish row, and a run that reports none leaves them uncounted", async () => {
    const ran: string[] = [];
    const usage = { turns: 1, costUsd: null, tokens: { input: 1_900_000, output: 100_001 } };
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async () => (ran.push(stage), { outcome: "fail" as const, usage }) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(ran).toHaveLength(1);
    const gate = (await p.events(task.id)).findLast((e) => e.kind === "transition" && e.payload.to === "escalated");
    expect(gate?.payload.reason).toMatch(/budget is spent: 2000001 of 2000000 tokens/);
    expect((await p.events(task.id)).find((e) => e.kind === "stage.finished" && e.payload.stage === "implementing")?.payload.tokens).toEqual({ input: 1_900_000, output: 100_001 });
  });

  it("puts the tokens, the iteration log and the limits on the Build Report of a card that passed", async () => {
    const usage = { turns: 1, costUsd: null, tokens: { input: 1000, output: 250 } };
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async () => ({ outcome: "pass" as const, usage, events: events(2) }) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    const report = (await p.reports(task.id)).build;
    expect(report).toMatchObject({ tokens: 1250, iterations: [{ kind: "red" }, { kind: "green" }], limits: { max_iterations: 15, max_tokens: 2_000_000, max_minutes: 180 } });
  });

  it("lets a card inside its budget run again as before", async () => {
    const ran: string[] = [];
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async () => (ran.push(stage), { outcome: "fail" as const, events: events(2) }) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(ran.length).toBeGreaterThan(1);
  });
});

describe("the verifying findings loop", () => {
  it("gives the next implementing run the findings of the latest verifying run", async () => {
    const finding = (title: string) => ({
      path: "a.ts", line: 1, start_line: null, severity: "bug", title, body: "", suggestion_code: null, confidence: 1,
    });
    const seen: Array<string[] | undefined> = [];
    const runner = (stage: TaskState): StageRunner => {
      if (stage === "implementing") {
        return async (context) => {
          seen.push(context.priorFindings?.map((f) => f.title));
          return { outcome: "pass" };
        };
      }
      return stubs.runnerFor(stage);
    };
    pipeline = new TestPipeline(db, runner, { inline: true, policies: previewOn, hasConfig: () => true });
    stubs.plan(
      "verifying",
      { outcome: "fail", detail: { findings: [finding("first")] } },
      { outcome: "fail", detail: { findings: [finding("second")] } },
    );
    const task = await newTask();
    await startAndApprove(task.id);
    expect(seen).toEqual([[], ["first"], ["second"]]);
  });

  it("hands the next round Verify's unmet cases too, as findings", async () => {
    const seen: Array<string[] | undefined> = [];
    const runner = (stage: TaskState): StageRunner =>
      stage === "implementing" ? async (context) => (seen.push(context.priorFindings?.map((f) => f.title)), { outcome: "pass" }) : stubs.runnerFor(stage);
    pipeline = new TestPipeline(db, runner, { inline: true, policies: previewOn, hasConfig: () => true });
    stubs.plan("verifying", { outcome: "fail", detail: { step: "review", findings: [], cases: [{ ok: false, title: "S2 returns no instance" }, { ok: true, title: "S1 holds" }] } });
    const task = await newTask();
    await startAndApprove(task.id);
    expect(seen[1]).toEqual(["Unmet case: S2 returns no instance"]);
  });

  it("sends a card back while each round fixes something, and asks a person only after two rounds that fixed nothing", async () => {
    const blocker = (title: string) => ({ path: "a.ts", line: 1, start_line: null, severity: "bug", title, body: "", suggestion_code: null, confidence: 1 });
    const runner = (stage: TaskState): StageRunner => (stage === "implementing" ? async () => ({ outcome: "pass" }) : stubs.runnerFor(stage));
    pipeline = new TestPipeline(db, runner, { inline: true, policies: previewOn, hasConfig: () => true });
    const fail = (...titles: string[]) => ({ outcome: "fail" as const, findings: titles.map(blocker), detail: { step: "review" } });
    stubs.plan("verifying", fail("A", "B"), fail("B"), fail("B"), fail("B"));
    const task = await newTask();
    const end = await startAndApprove(task.id);
    expect(end.state).toBe("escalated");
    expect(end.reason).toMatch(/^verify found the same problems again after 2 rounds of Build: finding:F/);
    const rounds = (await pipeline.events(task.id)).filter((e) => e.kind === "verify.round").map((e) => e.payload.progress);
    expect(rounds).toEqual([true, true, false, false]);
  });
});

describe("the ci_watch findings loop", () => {
  it("gives implementing the findings of a failed ci_watch run", async () => {
    const finding = (title: string) => ({
      path: "a.ts", line: 1, start_line: null, severity: "bug", title, body: "", suggestion_code: null, confidence: 1,
    });
    const seen: Array<string[] | undefined> = [];
    const runner = (stage: TaskState): StageRunner => {
      if (stage === "implementing") {
        return async (context) => {
          seen.push(context.priorFindings?.map((f) => f.title));
          return { outcome: "pass" };
        };
      }
      return stubs.runnerFor(stage);
    };
    pipeline = new TestPipeline(db, runner, { inline: true, policies: previewOn, hasConfig: () => true });
    stubs.plan("ci_watch", { outcome: "fail", detail: { findings: [finding("ci red")] } });
    const task = await newTask();
    await startAndApprove(task.id);
    expect(seen).toEqual([[], ["ci red"]]);
  });
});

describe("the delivering rebuild loop (DISCOVER-307: a stacked card's merge onto its parent needs code)", () => {
  it("sends a card whose Deliver kept an unfinished merge back to Build with Deliver's findings, then delivers again", async () => {
    const finding = (title: string) => ({ path: "", line: 0, start_line: null, severity: "bug", category: "correctness" as const, title, body: "", suggestion_code: null, confidence: 1 });
    const seen: Array<string[] | undefined> = [];
    const runner = (stage: TaskState): StageRunner =>
      stage === "implementing" ? async (context) => (seen.push(context.priorFindings?.map((f) => f.title)), { outcome: "pass" }) : stubs.runnerFor(stage);
    pipeline = new TestPipeline(db, runner, { inline: true, policies: previewOn, hasConfig: () => true });
    stubs.plan("delivering", { outcome: "fail", detail: { rebuild: true, error: "the merge needs code" }, findings: [finding("merging task/parent needs more code")] });
    const task = await newTask();
    const end = await startAndApprove(task.id);
    expect(seen).toEqual([[], ["merging task/parent needs more code"]]);
    expect(end.state).not.toBe("escalated");
    expect((await pipeline.get(task.id)).retries.ci).toBe(1);
  });
});

describe("the implementing findings loop", () => {
  it("carries findings a failed run reports at the top level, the way the pack runner does", async () => {
    const finding = (title: string) => ({
      path: "junk.txt", line: 0, start_line: null, severity: "risk", title, body: "", suggestion_code: null, confidence: 1,
    });
    const seen: Array<string[] | undefined> = [];
    let attempts = 0;
    const runner = (stage: TaskState): StageRunner => {
      if (stage === "implementing") {
        return async (context) => {
          seen.push(context.priorFindings?.map((f) => f.title));
          attempts += 1;
          if (attempts === 1) return { outcome: "fail", detail: { error: "left uncommitted changes" }, findings: [finding("left uncommitted")] };
          return { outcome: "pass" };
        };
      }
      return stubs.runnerFor(stage);
    };
    pipeline = new TestPipeline(db, runner, { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await newTask();
    await startAndApprove(task.id);
    expect(seen).toEqual([[], ["left uncommitted"]]);
  });

  it("gives Build the failed scenarios of a browser run that sent the card back, not the last Verify pass's findings", async () => {
    const finding = (title: string) => ({ path: "", line: 0, start_line: null, severity: "blocker", title, body: "", suggestion_code: null, confidence: 1 });
    const seen: Array<string[] | undefined> = [];
    let e2eRuns = 0;
    const runner = (stage: TaskState): StageRunner => {
      if (stage === "implementing") {
        return async (context) => {
          seen.push(context.priorFindings?.map((f) => f.title));
          return { outcome: "pass" };
        };
      }
      if (stage === "verifying") return async () => ({ outcome: "pass", findings: [finding("leftover verify nit")] });
      if (stage === "e2e") {
        return async () => (++e2eRuns === 1 ? { outcome: "fail", detail: {}, findings: [finding("scenario failed: login works")] } : { outcome: "pass" });
      }
      return stubs.runnerFor(stage);
    };
    pipeline = new TestPipeline(db, runner, { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await newTask();
    await startAndApprove(task.id);
    expect(seen[1]).toEqual(["scenario failed: login works"]);
  });

  it("feeds Deliver the open findings Verify left, from the rows of the stages before it", async () => {
    const soft = { path: "a.ts", line: 3, start_line: null, severity: "should_fix", title: "add a test", body: "b", suggestion_code: null, confidence: 0.9 };
    let seen: unknown;
    const runner = (stage: TaskState): StageRunner => {
      if (stage === "verifying") return async () => ({ outcome: "pass", detail: { findings: [soft] }, findings: [soft] });
      if (stage === "delivering") {
        return async (context) => {
          seen = context.prFacts?.findings.map((f) => f.title);
          return stubs.runnerFor(stage)(context);
        };
      }
      return stubs.runnerFor(stage);
    };
    pipeline = new TestPipeline(db, runner, { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await newTask();
    await startAndApprove(task.id);
    expect(seen).toEqual(["add a test"]);
  });

  it("gives the next implementing attempt the findings its own failed run left", async () => {
    const finding = (title: string) => ({
      path: "test/a.test.ts", line: 0, start_line: null, severity: "test", title, body: "", suggestion_code: null, confidence: 1,
    });
    const seen: Array<string[] | undefined> = [];
    let attempts = 0;
    const runner = (stage: TaskState): StageRunner => {
      if (stage === "implementing") {
        return async (context) => {
          seen.push(context.priorFindings?.map((f) => f.title));
          attempts += 1;
          // A locked test file was changed: the run fails and names it (agents.ts).
          if (attempts === 1) return { outcome: "fail", detail: { findings: [finding("locked test file changed")] } };
          return { outcome: "pass" };
        };
      }
      return stubs.runnerFor(stage);
    };
    pipeline = new TestPipeline(db, runner, { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await newTask();
    await startAndApprove(task.id);
    expect(seen).toEqual([[], ["locked test file changed"]]);
  });
});

describe("retries and escalation", () => {
  it("takes the browser run's cap from the repository's verify.e2e_rounds", async () => {
    stubs.plan("e2e", { outcome: "fail", detail: {} }, { outcome: "fail", detail: {} });
    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, hasConfig: () => true, policies: { for: async () => ({ ...DEFAULT_POLICY, factory: factoryConfigOf({ verify: { e2e_rounds: 2 } }) }) } });
    const task = await newTask();
    expect(await startAndApprove(task.id)).toMatchObject({ state: "escalated", reason: "e2e failed 2 times" });
  });

  it("asks a person when the same blocker comes back after two rounds of Build that fixed nothing (verify.stall_rounds is 2)", async () => {
    const blocked = { outcome: "fail" as const, detail: {}, findings: [{ path: "a.ts", line: 3, severity: "blocker", title: "off by one", body: "b", confidence: 0.9 }] };
    stubs.plan("verifying", blocked, blocked, blocked);
    const task = await newTask();
    const escalated = await startAndApprove(task.id);
    expect(escalated).toMatchObject({ state: "escalated", reason: expect.stringMatching(/^verify found the same problems again after 2 rounds of Build: finding:F/) });
    expect(escalated.retries).toMatchObject({ verify: 3, verifyStalls: 2 });
  });

  it("names each failure behind a verify cap, and does not call a mixed set 'could not answer'", async () => {
    const env = { outcome: "fail" as const, detail: { step: "env", summary: "the sandbox image does not match the repo" } };
    const review = { outcome: "fail" as const, detail: { step: "review", summary: "review found an unhandled error" } };
    const unanswered = { outcome: "fail" as const, detail: { runFailed: true, error: "MODEL_CALL_FAILED UND_ERR_SOCKET" } };
    const checks = { outcome: "fail" as const, detail: { step: "checks", summary: "2 checks failed" } };
    stubs.plan("verifying", env, review, unanswered, checks);
    const task = await newTask();
    const escalated = await startAndApprove(task.id);
    expect(escalated.state).toBe("escalated");
    expect(escalated.reason).toBe("verify failed 4 times: env (the sandbox image does not match the repo); review (review found an unhandled error); unanswered (MODEL_CALL_FAILED UND_ERR_SOCKET); checks (2 checks failed)");
    expect(escalated.retries).toMatchObject({ verify: 3, unanswered: 1 });
    const gate = (await pipeline.approvals(task.id)).find((a) => a.kind === "escalated" && a.decision === null)!;
    expect(gate.requested.failures).toEqual([{ kind: "env", line: expect.any(String) }, { kind: "review", line: expect.any(String) }, { kind: "unanswered", line: expect.any(String) }, { kind: "checks", line: expect.any(String) }]);
  });

  it("escalates after three verify failures, then resumes with your guidance", async () => {
    stubs.plan("verifying", fail, fail, fail);
    const task = await newTask();

    const escalated = await startAndApprove(task.id);
    expect(escalated).toMatchObject({ state: "escalated", reason: "verify failed 3 times" });
    expect(escalated.retries).toMatchObject({ verify: 3, total: 3 });
    const runs = await pipeline.stageRuns(task.id);
    expect(runs.filter((r) => r.stage === "verifying").map((r) => r.attempt)).toEqual([1, 2, 3]);
    expect(runs.filter((r) => r.stage === "verifying").every((r) => r.status === "failed")).toBe(
      true,
    );

    const resumed = await pipeline.decide(task.id, "approved", "Mock the clock in the test");
    expect(resumed.state).toBe("awaiting_ship");
    expect(resumed.reason).toBeNull();
  });

  it("escalates a check that is red on the base as env_broken at once: Build does not run again and nothing counts against the verify cap", async () => {
    const red = { outcome: "escalated" as const, detail: { escalation: "env_broken", envBroken: true, red_on_base: true, step: "checks", reason: "machine tests fails on the base commit abc1234 too, so this change did not cause it (src/clone.test.ts)" } };
    stubs.plan("verifying", red);
    const task = await newTask();
    const escalated = await startAndApprove(task.id);
    expect(escalated).toMatchObject({ state: "escalated", reason: expect.stringContaining("fails on the base commit abc1234 too") });
    expect(escalated.retries).toMatchObject({ verify: 0, total: 1 });
    expect((await pipeline.stageRuns(task.id)).filter((r) => r.stage === "implementing")).toHaveLength(1);
    expect((await pipeline.approvals(task.id)).find((a) => a.kind === "escalated")?.requested).toMatchObject({ escalation: "env_broken" });
  });

  it("escalates with the agent's own reason when it stops on purpose, without verifying", async () => {
    stubs.plan("implementing", { outcome: "escalated", detail: { reason: "the plan needs a new dependency" } });
    const task = await newTask();

    const escalated = await startAndApprove(task.id);
    expect(escalated).toMatchObject({ state: "escalated", reason: "the plan needs a new dependency", resumeTo: "implementing" });
    expect(await stagesRun(task.id)).not.toContain("verifying");
    const run = (await pipeline.stageRuns(task.id)).find((r) => r.stage === "implementing");
    expect(run).toMatchObject({ status: "failed", outcome: "escalated" });
  });

  it("runs implementing once more on a stronger engine after too_complex, and asks a person after a second", async () => {
    const engines: Array<EngineId | undefined> = [];
    // The ledger shows real attempts (two reds on a slice): that is what earns the stronger engine.
    const tooComplex: StageResult = { outcome: "escalated", events: [{ at: new Date(0).toISOString(), kind: "slice.red", payload: { id: 1 } }, { at: new Date(1).toISOString(), kind: "slice.red", payload: { id: 1 } }], detail: { reason: "spans six modules", escalation: "too_complex" } };
    const implementing = (results: StageResult[]): StageRunner => async ({ engine }) => {
      engines.push(engine);
      return results.shift() ?? { outcome: "pass" };
    };
    const once = implementing([tooComplex, { outcome: "pass" }]);
    pipeline = new TestPipeline(db, (stage) => (stage === "implementing" ? once : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const first = await startAndApprove((await newTask()).id);
    expect(first.state).not.toBe("escalated");
    expect(first.retries).not.toHaveProperty("strongerNext");
    expect(engines).toEqual([undefined, "claude:opus"]);
    expect((await pipeline.events(first.id)).find((e) => e.kind === "stage.engine")?.payload).toMatchObject({ stage: "implementing", engine: "claude:opus", reason: "one shot on a stronger engine after too_complex" });

    engines.length = 0;
    const twice = implementing([tooComplex, tooComplex]);
    pipeline = new TestPipeline(db, (stage) => (stage === "implementing" ? twice : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const second = await startAndApprove((await newTask()).id);
    expect(second).toMatchObject({ state: "escalated", reason: "spans six modules" });
    expect(engines).toEqual([undefined, "claude:opus"]);
  });

  it("treats a runner that throws as a failed run", async () => {
    const throwing: StageRunner = async () => {
      throw new Error("container exited with 137");
    };
    pipeline = new TestPipeline(db, (stage) => (stage === "triage" ? throwing : stubs.runnerFor(stage)), {
      policies: previewOn,
      inline: true, hasConfig: () => true,
    });
    const task = await newTask();

    const escalated = await pipeline.start(task.id);
    expect(escalated).toMatchObject({ state: "escalated", reason: "triage failed" });
    const finished = (await pipeline.events(task.id)).find((e) => e.kind === "stage.finished");
    expect(finished?.payload).toMatchObject({ status: "failed", error: "container exited with 137" });
  });
});

describe("a test change a person approves", () => {
  it("carries the request to the replan, and unlocks the test it names for the next Build once the plan is approved", async () => {
    const seen: Array<{ stage: string; ctx: StageContext }> = [];
    const runnerFor = (stage: TaskState): StageRunner => async (ctx) => (seen.push({ stage, ctx }), stubs.runnerFor(stage)(ctx));
    pipeline = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, revertCommit: async () => {} });
    const request = "In site/src/components/landing/static-sections.test.tsx, the Pricing test asserts the old suffix '+ your Claude'; change it to read the plan's suffix.";
    stubs.plan(
      "implementing",
      { outcome: "pass", workspace: { branch: "task/x", worktreePath: "/wt/x" } },
      { outcome: "test_change", detail: { request, summary: "a locked test pins the old suffix", reason: "the implementer asks to change a locked test: a locked test pins the old suffix" } },
    );
    stubs.plan("verifying", { outcome: "fail", run: { inputCommit: "aaa", outputCommit: "bbb" }, detail: { findings: [] } });
    const task = await newTask();
    expect((await startAndApprove(task.id)).state).toBe("awaiting_approval");
    // The replan read the request, word for word.
    const replanned = seen.filter((s) => s.stage === "test_design").at(-1)!.ctx;
    expect(replanned.replan?.reason).toContain("static-sections.test.tsx");
    const asked = (await pipeline.events(task.id)).find((e) => e.kind === "transition" && e.payload.outcome === "test_change");
    expect(asked?.payload.reason).toMatch(/asks to change a locked test/);
    // A person approves the new plan: the next Build may change exactly that test.
    await pipeline.decide(task.id, "approved");
    const next = seen.filter((s) => s.stage === "implementing").at(-1)!.ctx;
    expect(next.unlockedTests).toEqual(["site/src/components/landing/static-sections.test.tsx"]);
  });

  it("keeps the request as the replan's evidence when the replan escalates and a person retries it (DISC-53: a graph failure mid-replan lost it)", async () => {
    const seen: Array<{ stage: string; ctx: StageContext }> = [];
    const runnerFor = (stage: TaskState): StageRunner => async (ctx) => (seen.push({ stage, ctx }), stubs.runnerFor(stage)(ctx));
    pipeline = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, revertCommit: async () => {} });
    const request = "In web/cart.test.ts, S8 contradicts S15; change S8.";
    stubs.plan(
      "implementing",
      { outcome: "pass", workspace: { branch: "task/x", worktreePath: "/wt/x" } },
      { outcome: "test_change", detail: { request, summary: "two locked tests contradict", reason: "the implementer asks to change a locked test: two locked tests contradict" } },
    );
    stubs.plan("verifying", { outcome: "fail", run: { inputCommit: "aaa", outputCommit: "bbb" }, detail: { findings: [] } });
    const ok = { outcome: "pass", detail: { brief: "b", criteria: ["c1"], risk: { level: "low", scores: {} } } } as const;
    // The first plan passes, the replan fails as the graph build did, the retry passes.
    stubs.plan("test_design", ok, { outcome: "fail", detail: { reason: "the code graph could not be built" } }, ok);
    const task = await newTask();
    expect((await startAndApprove(task.id)).state).toBe("escalated");
    await pipeline.decide(task.id, "approved");
    const retried = seen.filter((s) => s.stage === "test_design").at(-1)!.ctx;
    expect(retried.replan?.reason).toContain("web/cart.test.ts");
  });

  it("unlocks the test files a person names when approving a stopped Build, and only test files given as plain paths", async () => {
    const seen: Array<{ stage: string; ctx: StageContext }> = [];
    const runnerFor = (stage: TaskState): StageRunner => async (ctx) => (seen.push({ stage, ctx }), stubs.runnerFor(stage)(ctx));
    pipeline = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, revertCommit: async () => {} });
    stubs.plan("implementing", { outcome: "escalated", workspace: { branch: "task/x", worktreePath: "/wt/x" }, detail: { reason: "the scope check failed twice on this card: scenario test changed after the tests commit" } }, { outcome: "pass" });
    const task = await newTask();
    expect((await startAndApprove(task.id)).state).toBe("escalated");
    await pipeline.decide(task.id, "approved", undefined, { unlockTests: ["src/cart.test.ts", "../etc/passwd.test.ts", "/abs/x.test.ts", "src/cart.ts"] });
    expect((await pipeline.events(task.id)).find((e) => e.kind === "tests.unlocked")?.payload).toEqual({ files: ["src/cart.test.ts"], by: "person" });
    expect(seen.filter((s) => s.stage === "implementing").at(-1)!.ctx.unlockedTests).toEqual(["src/cart.test.ts"]);
  });

  it("unlocks an existing test the approved plan names by its exact path, but never the tests step's own tests or a folder (DISC-53: four planned test edits failed the run)", async () => {
    const seen: Array<{ stage: string; ctx: StageContext }> = [];
    const runnerFor = (stage: TaskState): StageRunner => async (ctx) => (seen.push({ stage, ctx }), stubs.runnerFor(stage)(ctx));
    pipeline = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, revertCommit: async () => {} });
    const slices = [{ title: "Retire the procedures", touchpoints: ["apps/api/src/routers/viewer.ts", "apps/api/src/routers/__test__/viewer.test.ts", "apps/lambdas/evaluation/src/app.test.ts", "apps/admin/src/__tests__"] }];
    stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["c1"], slices, rollback: "r", risk: { level: "low", scores: {} } } });
    const testsStep = { status: "committed", commit: "t1", scenarioTests: [{ scenario: "S1", file: "apps/lambdas/evaluation/src/app.test.ts" }] };
    stubs.plan("implementing", { outcome: "fail", workspace: { branch: "task/x", worktreePath: "/wt/x" }, detail: { testsStep } }, { outcome: "pass" });
    const task = await newTask();
    await pipeline.start(task.id);
    expect((await pipeline.get(task.id)).state).toBe("awaiting_approval");
    await pipeline.decide(task.id, "approved");
    const second = seen.filter((s) => s.stage === "implementing")[1]?.ctx;
    expect(second?.unlockedTests ?? []).toEqual(["apps/api/src/routers/__test__/viewer.test.ts"]);
  });

  it("keeps every approved request's tests unlocked, not only the last one's (DISC-53: approving a second request locked the first one's file again)", async () => {
    const seen: Array<{ stage: string; ctx: StageContext }> = [];
    const runnerFor = (stage: TaskState): StageRunner => async (ctx) => (seen.push({ stage, ctx }), stubs.runnerFor(stage)(ctx));
    pipeline = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, revertCommit: async () => {} });
    const ask = (file: string) => ({ outcome: "test_change", detail: { request: `Unlock ${file}: it mocks a retired procedure.`, summary: "a locked test mocks a retired procedure", reason: "the implementer asks to change a locked test" } }) as const;
    stubs.plan("implementing", { outcome: "pass", workspace: { branch: "task/x", worktreePath: "/wt/x" } }, ask("apps/client/src/a/Page.test.tsx"), ask("apps/client/src/a/store.test.ts"));
    stubs.plan("verifying", { outcome: "fail", run: { inputCommit: "aaa", outputCommit: "bbb" }, detail: { findings: [] } });
    const task = await newTask();
    expect((await startAndApprove(task.id)).state).toBe("awaiting_approval");
    await pipeline.decide(task.id, "approved");
    // The second request's re-plan is at the gate now; approving it unlocks both files.
    expect((await pipeline.get(task.id)).state).toBe("awaiting_approval");
    await pipeline.decide(task.id, "approved");
    const next = seen.filter((s) => s.stage === "implementing").at(-1)!.ctx;
    expect([...(next.unlockedTests ?? [])].sort()).toEqual(["apps/client/src/a/Page.test.tsx", "apps/client/src/a/store.test.ts"]);
  });

  it("unlocks a test the request names without its folder, from the files the tests step recorded (DISC-53: approving the plan unlocked nothing)", async () => {
    const seen: Array<{ stage: string; ctx: StageContext }> = [];
    const runnerFor = (stage: TaskState): StageRunner => async (ctx) => (seen.push({ stage, ctx }), stubs.runnerFor(stage)(ctx));
    pipeline = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, revertCommit: async () => {} });
    const request = "S8 and S9 (app.test.ts) contradict S15 (behaviour.integration.test.ts): change S8 in app.test.ts.";
    const testsStep = { status: "committed", commit: "t1", scenarioTests: [{ scenario: "S8", file: "apps/lambdas/evaluation/src/app.test.ts" }, { scenario: "S15", file: "apps/lambdas/evaluation/src/behaviour.integration.test.ts" }] };
    stubs.plan(
      "implementing",
      { outcome: "pass", workspace: { branch: "task/x", worktreePath: "/wt/x" } },
      { outcome: "test_change", detail: { request, testsStep, summary: "two locked tests contradict", reason: "the implementer asks to change a locked test: two locked tests contradict" } },
    );
    stubs.plan("verifying", { outcome: "fail", run: { inputCommit: "aaa", outputCommit: "bbb" }, detail: { findings: [] } });
    const task = await newTask();
    expect((await startAndApprove(task.id)).state).toBe("awaiting_approval");
    await pipeline.decide(task.id, "approved");
    const next = seen.filter((s) => s.stage === "implementing").at(-1)!.ctx;
    expect([...(next.unlockedTests ?? [])].sort()).toEqual(["apps/lambdas/evaluation/src/app.test.ts", "apps/lambdas/evaluation/src/behaviour.integration.test.ts"]);
  });

  describe("a narrow request", () => {
    const cases = [
      { id: "S1", title: "adds", criterion: "c1", criterion_ref: "C1", type: "happy", given: "a cart", when: "an item is added", then: "the total grows", approach: "x", layer: "unit" },
      { id: "S2", title: "removes", criterion: "c1", criterion_ref: "C1", type: "edge", given: "a cart", when: "an item is removed", then: "the total shrinks", approach: "x", layer: "unit" },
    ];
    const testsStep = { status: "committed", commit: "t1", scenarioTests: [{ scenario: "S1", file: "web/add.test.ts" }, { scenario: "S2", file: "web/remove.test.ts" }] };
    const run = async (request: string) => {
      const seen: Array<{ stage: string; ctx: StageContext }> = [];
      const runnerFor = (stage: TaskState): StageRunner => async (ctx) => (seen.push({ stage, ctx }), stubs.runnerFor(stage)(ctx));
      pipeline = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, revertCommit: async () => {} });
      stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["c1"], slices: [{ title: "Cart", touchpoints: ["web/cart.ts"] }], cases, rollback: "r", risk: { level: "low", scores: {} } } });
      stubs.plan(
        "implementing",
        { outcome: "pass", workspace: { branch: "task/x", worktreePath: "/wt/x" } },
        { outcome: "test_change", detail: { request, testsStep, summary: "s", reason: "the implementer asks to change a locked test" } },
      );
      stubs.plan("verifying", { outcome: "fail", run: { inputCommit: "aaa", outputCommit: "bbb" }, detail: { findings: [] } });
      const task = await newTask();
      expect((await startAndApprove(task.id)).state).toBe("awaiting_approval");
      return { seen, task };
    };

    it("tells the re-plan which scenarios the named locked test holds, and that the rest is locked", async () => {
      const { seen } = await run("web/remove.test.ts asserts a removal the ticket retires; change it.");
      const only = seen.filter((s) => s.stage === "test_design").at(-1)!.ctx.replan?.only_tests;
      expect(only?.tests).toEqual(["web/remove.test.ts"]);
      expect(only?.scenarios.map((s) => s.id)).toEqual(["S2"]);
      expect(only?.reason).toContain("retires");
      expect(only?.locked).toMatch(/everything else is locked/i);
    });

    it("asks for the full re-plan when the request names no test, or one that is not locked", async () => {
      const none = await run("a locked test is wrong, somehow");
      expect(none.seen.filter((s) => s.stage === "test_design").at(-1)!.ctx.replan?.only_tests).toBeUndefined();
      expect(none.seen.filter((s) => s.stage === "test_design").at(-1)!.ctx.replan?.reason).toContain("somehow");
    });

    it("asks for the full re-plan when the request names a test file the tests commit does not hold, and says why", async () => {
      const { seen, task } = await run("web/other.test.ts is wrong");
      const replan = seen.filter((s) => s.stage === "test_design").at(-1)!.ctx.replan;
      expect(replan?.only_tests).toBeUndefined();
      expect(replan?.narrow_refused).toBe("the request names no scenario of the approved plan");
      const refused = (await pipeline.events(task.id)).filter((e) => e.kind === "plan.narrow_refused");
      expect(refused.map((e) => e.payload)).toEqual([{ why: "the request names no scenario of the approved plan" }]);
    });

    it("takes the narrow path for a request that names a locked scenario, an id the plan does not have and a file the tests commit does not hold", async () => {
      const { seen, task } = await run("web/add.test.ts: the S1 test asserted a cart that is retired. I replaced S1 with tests tagged S53 and S54. web/extra.test.ts: I only added cases.");
      const replan = seen.filter((s) => s.stage === "test_design").at(-1)!.ctx.replan;
      expect(replan?.only_tests?.scenarios.map((s) => s.id)).toEqual(["S1"]);
      expect(replan?.only_tests?.tests).toEqual(["web/add.test.ts", "web/extra.test.ts"]);
      expect(replan?.narrow_refused).toBeUndefined();
      expect((await pipeline.events(task.id)).filter((e) => e.kind === "plan.narrow_refused")).toEqual([]);
    });

    it("unlocks the test of a scenario the request names by id, once the plan is approved", async () => {
      const { seen, task } = await run("S1 cannot pass as written: it adds to a cart the ticket retires.");
      expect(seen.filter((s) => s.stage === "test_design").at(-1)!.ctx.replan?.only_tests?.scenarios.map((s) => s.id)).toEqual(["S1"]);
      await pipeline.decide(task.id, "approved");
      expect(seen.filter((s) => s.stage === "implementing").at(-1)!.ctx.unlockedTests).toEqual(["web/add.test.ts"]);
    });
  });

  it("keeps the plain relative test paths of a request and drops `../` and absolute ones (testPathsIn)", async () => {
    expect(testPathsIn("no test is named here")).toEqual([]);
    expect(testPathsIn("change web/cart.test.ts and docs/api.md; not ../x.test.ts or /abs/y.test.ts")).toEqual(["web/cart.test.ts"]);
  });

  it("resolves a test named without its folder against the locked test files, when exactly one has that name (DISC-53: approving the plan unlocked nothing)", () => {
    const locked = ["apps/lambdas/evaluation/src/app.test.ts", "apps/lambdas/evaluation/src/behaviour.integration.test.ts", "apps/api/src/app.test.ts", "apps/lambdas/evaluation/src/legacyContract.integration.test.ts"];
    const request = "S8 and S9 (app.test.ts) against S15 (behaviour.integration.test.ts); and legacyContract.integration.test.ts S5. Not other.test.ts.";
    // app.test.ts names two locked files: neither is guessed.
    expect(testPathsIn(request, locked).sort()).toEqual(["apps/lambdas/evaluation/src/behaviour.integration.test.ts", "apps/lambdas/evaluation/src/legacyContract.integration.test.ts"]);
    expect(testPathsIn("app.test.ts", ["apps/lambdas/evaluation/src/app.test.ts"])).toEqual(["apps/lambdas/evaluation/src/app.test.ts"]);
  });
});

describe("test_change undoes verifying's tests", () => {
  it("reverts the commit verifying's tests came in on before test_design re-plans, so the wrong test is not locked in", async () => {
    const reverted: Array<[string, string]> = [];
    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, revertCommit: async (worktree, sha) => void reverted.push([worktree, sha]) });
    stubs.plan(
      "implementing",
      { outcome: "pass", workspace: { branch: "task/x", worktreePath: "/wt/x" } },
      { outcome: "test_change", detail: { request: "the empty-cart test asserts the wrong text" } },
    );
    stubs.plan("verifying", { outcome: "fail", run: { inputCommit: "aaa", outputCommit: "bbb" }, detail: { findings: [] } });
    const task = await newTask();
    const after = await startAndApprove(task.id);
    // Inline, the loop went straight on into test_design, which the stub answered.
    expect(after.state).toBe("awaiting_approval");
    expect(reverted).toEqual([["/wt/x", "bbb"]]);
    expect((await pipeline.events(task.id)).map((e) => e.kind)).toContain("tests.reverted");
  });

  it("reverts verifying's tests once: a second test change after the re-plan does not revert them again, nor escalate on git's \"nothing to commit\"", async () => {
    const reverted: string[] = [];
    pipeline = new TestPipeline(db, stubs.runnerFor, {
      inline: true, policies: previewOn, hasConfig: () => true,
      revertCommit: async (_worktree, sha) => {
        if (reverted.includes(sha)) throw new Error("git revert failed: nothing to commit, working tree clean");
        reverted.push(sha);
      },
    });
    stubs.plan(
      "implementing",
      { outcome: "pass", workspace: { branch: "task/x", worktreePath: "/wt/x" } },
      { outcome: "test_change", detail: { request: "web/cart.test.ts asserts the old path" } },
      { outcome: "test_change", detail: { request: "web/cart.test.ts still asserts the old path" } },
    );
    stubs.plan("verifying", { outcome: "fail", run: { inputCommit: "aaa", outputCommit: "bbb" }, detail: { findings: [] } });
    const task = await newTask();
    expect((await startAndApprove(task.id)).state).toBe("awaiting_approval");
    const again = await pipeline.decide(task.id, "approved");
    expect(again.state).toBe("awaiting_approval");
    expect(reverted).toEqual(["bbb"]);
  });

  it("skips a commit of verifying's that is not on the card's branch: there is nothing to undo (DISCOVER-308 escalated on git's 'bad object')", async () => {
    const reverted: string[] = [];
    const git = { ...gitPort, headCommit: async () => "ccc", isAncestor: async (_wt: string, ancestor: string) => ancestor !== "bbb" };
    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, git, revertCommit: async (_wt, sha) => void reverted.push(sha) });
    stubs.plan(
      "implementing",
      { outcome: "pass", workspace: { branch: "task/x", worktreePath: "/wt/x" } },
      { outcome: "test_change", detail: { request: "wrong test" } },
    );
    stubs.plan("verifying", { outcome: "fail", run: { inputCommit: "aaa", outputCommit: "bbb" }, detail: { findings: [] } });
    const task = await newTask();
    const after = await startAndApprove(task.id);
    expect(after.state).toBe("awaiting_approval");
    expect(reverted).toEqual([]);
    expect((await pipeline.events(task.id)).find((e) => e.kind === "tests.revert_skipped")?.payload).toMatchObject({ commit: "bbb" });
  });

  it("escalates when the revert fails, instead of sending the task round a loop it cannot win", async () => {
    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, revertCommit: async () => { throw new Error("conflict in test/cart.test.js"); } });
    stubs.plan(
      "implementing",
      { outcome: "pass", workspace: { branch: "task/x", worktreePath: "/wt/x" } },
      { outcome: "test_change", detail: { request: "wrong test" } },
    );
    stubs.plan("verifying", { outcome: "fail", run: { inputCommit: "aaa", outputCommit: "bbb" }, detail: { findings: [] } });
    const task = await newTask();
    const after = await startAndApprove(task.id);
    expect(after.state).toBe("escalated");
    expect(after.reason).toMatch(/could not revert verifying's tests bbb/);
  });
});

describe("the stuck detector", () => {
  const same = { outcome: "fail" as const, detail: { error: "implementer left uncommitted changes: ?? .cache/x/slices.json" } };

  it("escalates a stage that fails the same way three times instead of spending the whole retry cap", async () => {
    stubs.plan("implementing", same, same, same);
    const task = await newTask();
    const escalated = await startAndApprove(task.id);
    expect(escalated).toMatchObject({ state: "escalated", resumeTo: "implementing" });
    expect(escalated.reason).toMatch(/stuck: implementing failed the same way 3 times/);
    expect(escalated.reason).toContain("slices.json");
    expect((await pipeline.stageRuns(task.id)).filter((r) => r.stage === "implementing")).toHaveLength(3);
  });

  it("keeps retrying while the failures differ", async () => {
    stubs.plan(
      "implementing",
      { outcome: "fail", detail: { error: "one" } },
      { outcome: "fail", detail: { error: "two" } },
      { outcome: "fail", detail: { error: "three" } },
    );
    const task = await newTask();
    const done = await startAndApprove(task.id);
    expect(done.state).not.toBe("escalated");
    expect((await pipeline.stageRuns(task.id)).filter((r) => r.stage === "implementing")).toHaveLength(4);
  });
});

describe("a run that cannot change the result", () => {
  const failed = (inputCommit: string, outputCommit: string, error = "scope check failed: file outside the plan, not declared (src/extra.ts)") =>
    ({ outcome: "fail" as const, workspace: { branch: "task/x", worktreePath: "/wt/x" }, run: { inputCommit, outputCommit }, detail: { error } });
  const build = (head: string) => new TestPipeline(db, stubs.runnerFor, { policies: previewOn, inline: true, hasConfig: () => true, headOf: async () => head });

  it("asks a person at once when a run fails as the one before and leaves the branch where it found it", async () => {
    pipeline = build("aaa1111");
    stubs.plan("implementing", failed("aaa1111", "aaa1111", "sweep failed after 41 s"), failed("aaa1111", "aaa1111", "sweep failed after 7 s"), failed("aaa1111", "aaa1111"));
    const task = await newTask();
    const escalated = await startAndApprove(task.id);
    expect(escalated).toMatchObject({ state: "escalated", resumeTo: "implementing" });
    expect(escalated.reason).toMatch(/stuck: implementing failed the same way twice and the branch did not change/);
    expect(escalated.reason).toContain("sweep failed");
    expect((await pipeline.stageRuns(task.id)).filter((r) => r.stage === "implementing")).toHaveLength(2);
  });

  it("goes on while the branch moves", async () => {
    pipeline = build("bbb2222");
    stubs.plan("implementing", failed("aaa1111", "aaa1111"), failed("aaa1111", "bbb2222"), failed("bbb2222", "bbb2222"));
    const task = await newTask();
    await startAndApprove(task.id);
    expect((await pipeline.stageRuns(task.id)).filter((r) => r.stage === "implementing").length).toBeGreaterThan(2);
  });

  it("runs again after a person's go-ahead, with the count started over", async () => {
    pipeline = build("aaa1111");
    stubs.plan("implementing", failed("aaa1111", "aaa1111"), failed("aaa1111", "aaa1111"), failed("aaa1111", "aaa1111"));
    const task = await newTask();
    const escalated = await startAndApprove(task.id);
    expect(escalated.state).toBe("escalated");
    await pipeline.decide(task.id, "approved");
    const runs = (await pipeline.stageRuns(task.id)).filter((r) => r.stage === "implementing");
    expect(runs.length).toBeGreaterThanOrEqual(3);
  });
});

describe("a big plan built a few slices a run", () => {
  it("runs Build again when a too_complex escalation committed slices, and asks a person when a run commits none (DISC-53: Opus built slices 2-3 of 13 and stopped)", async () => {
    const seen: TaskState[] = [];
    const runnerFor = (stage: TaskState): StageRunner => async (ctx) => (seen.push(stage), stubs.runnerFor(stage)(ctx));
    pipeline = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, revertCommit: async () => {} });
    const size = (done: number) => ({ outcome: "escalated", workspace: { branch: "task/x", worktreePath: "/wt/x" }, detail: { escalation: "too_complex", reason: "a size problem: the rest needs another session", slices: { done, total: 5 } } }) as const;
    // Two runs that each commit slices, then one that commits none.
    stubs.plan("implementing", size(2), size(4), size(4), size(4));
    const task = await newTask();
    const ended = await startAndApprove(task.id);
    const builds = seen.filter((s) => s === "implementing").length;
    // 2 slices, then 4: both went on; the third run committed none and the ledger shows no attempts, so no stronger engine is tried and a person is asked.
    expect(builds).toBe(3);
    expect(ended.state).toBe("escalated");
    expect((await pipeline.get(task.id)).retries).toMatchObject({ continued: 2 });
  });
});
