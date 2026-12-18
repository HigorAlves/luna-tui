import { TestPipeline } from "@hardness/testing/pipeline";
import { LOOP_STUCK, factoryConfigOf } from "@hardness/contracts";
import { type Economy, noEconomy } from "@application/economy/economy.ts";
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, realpathSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { previewOn } from "@hardness/testing/policies";

import { type TaskState } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { StubStages } from "../stages/stubs.ts";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { TransitionError } from "@hardness/domain/tasks";
import type { StageContext, StageRunner } from "@application/shared/ports.ts";
import { PgTaskStore } from "@hardness/testing/adapters/persistence";
import { freshTestDatabase } from "@hardness/testing/database";
import { FindingNotFoundError, NoQuestionsToPostError, Pipeline, QuestionsCarrySecretError, TaskMovedError, TaskNotFoundError, NotWatchingError, WorktreeUnpushedError } from "../pipeline.ts";
import { HeldSafetyError } from "@application/tickets/ticket-refusals.ts";
import { trustOf } from "@hardness/domain/shared";
import { NO_PROGRESS } from "@hardness/domain/build";
import { DEFAULT_POLICY } from "@hardness/domain/projects";
import { waiverHash } from "@hardness/domain/e2e";
import { ensureClone, gitPort } from "@hardness/testing/adapters/git";
import { commitAll, ensureWorktree, workspaceFor } from "@hardness/testing/adapters/git";
import { toStageRun } from "@hardness/testing/adapters/http";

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

describe("the card triad", () => {
  it("records tests passed/total from verifying's results and the diff of a writable pass on the task", async () => {
    const diffs: string[] = [];
    pipeline = new TestPipeline(db, stubs.runnerFor, {
      policies: previewOn,
      inline: true, hasConfig: () => true,
      diffStat: async (worktree, repoPath) => {
        diffs.push(`${worktree}@${repoPath}`);
        return { added: 142, removed: 18 };
      },
    });
    stubs.plan("implementing", { outcome: "pass", workspace: { branch: "task/x", worktreePath: "/wt/x" }, run: { inputCommit: "base1", outputCommit: "out1" } });
    const cases = [{ title: "a", ok: true }, { title: "b", ok: false }, { title: "c", ok: true }];
    stubs.plan("verifying", {
      outcome: "pass",
      detail: { step: "review", results: [{ title: "a", outcome: "pass" }, { title: "b", outcome: "fail" }, { title: "c", outcome: "pass" }], cases },
    });
    const task = await newTask();
    await startAndApprove(task.id);
    const row = await pipeline.get(task.id);
    expect(row).toMatchObject({ diffAdded: 142, diffRemoved: 18, testsPassed: 2, testsTotal: 3 });
    expect(diffs).toEqual(["/wt/x@null"]);
    const runs = await pipeline.stageRuns(task.id);
    expect(runs.find((r) => r.stage === "verifying")?.cases).toEqual(cases);
    expect(runs.find((r) => r.stage === "implementing")?.cases).toBeNull();
  });
});

describe("spend per task", () => {
  it("sums each task's stage runs, so a list can mark the expensive tickets", async () => {
    const a = await newTask();
    const b = await newTask();
    for (const [id, cost] of [[a.id, "0.40"], [a.id, "0.10"], [b.id, null]] as const) {
      await db.query(
        "insert into stage_runs (task_id, stage, attempt, status, started_at, cost_usd) values ($1, 'triage', 1, 'passed', now(), $2)",
        [id, cost],
      );
    }
    await db.query("update stage_runs set ended_at = started_at + interval '90 seconds' where task_id = $1", [a.id]);
    const usage = await pipeline.usageByTask();
    expect(usage.get(a.id)?.spentUsd).toBeCloseTo(0.5);
    expect(usage.get(a.id)?.workedMs).toBe(180_000);
    expect(usage.get(b.id)).toMatchObject({ spentUsd: 0 });
    expect((await pipeline.taskUsage(a.id)).spentUsd).toBeCloseTo(0.5);
  });
});

describe("the token economy around a stage", () => {
  const stuck = { outcome: "fail" as const, detail: { error: `${LOOP_STUCK}: the same test fails after each edit, the same failure 4 times over 31 calls`, runFailed: true } };
  const fake = (over: Partial<Economy> = {}) => {
    const folded: Parameters<Economy["afterRun"]>[0][] = [];
    const economy: Economy = { ...noEconomy(), afterRun: async (run) => void folded.push(run), ...over };
    return { folded, economy };
  };
  const build = (economy: Economy, implementing: StageRunner, decide: unknown = null) =>
    new TestPipeline(db, (stage) => (stage === "implementing" ? implementing : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true, economy, escalationDecide: { decide: decide as never } });
  const approvedCard = async (p: Pipeline) => {
    const task = await p.createTask({ title: "Login", repoPath: "/r/a" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    return task.id;
  };

  it("leaves folding to the pack runner: a stage run is not folded a second time under its stage", async () => {
    const { folded, economy } = fake();
    const p = build(economy, async () => ({ outcome: "pass" as const, usage: { turns: 3, costUsd: 0.1, tokens: { input: 10, output: 2, cached: 5 } } }));
    const id = await approvedCard(p);
    expect(folded).toEqual([]);
    expect((await p.stageRuns(id)).filter((r) => r.stage === "implementing")[0]).toMatchObject({ status: "passed" });
  });

  it("runs the same with no economy at all", async () => {
    const p = new TestPipeline(db, (stage) => (stage === "implementing" ? async () => ({ outcome: "pass" as const }) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const id = await approvedCard(p);
    expect((await p.stageRuns(id)).filter((r) => r.stage === "implementing")[0]).toMatchObject({ status: "passed" });
  });

  it("escalates a run the loop guard stopped, with no retry, and tells the decision what stopped it", async () => {
    const asked: Array<[string, Record<string, any>]> = [];
    const ran: number[] = [];
    const p = build(noEconomy(), async () => (ran.push(1), stuck), async (pack: string, check: Record<string, any>) => (asked.push([pack, check]), { reason: { choice: "flaky_tests", confidence: 0.9 } }));
    const id = await approvedCard(p);
    expect(ran).toHaveLength(1);
    expect((await p.get(id)).state).toBe("escalated");
    expect((await p.get(id)).reason).toContain(LOOP_STUCK);
    expect(asked[0]![0]).toBe("escalation_reason");
    expect(asked[0]![1].escalation.facts).toContain("the loop guard stopped the run: the same test fails after each edit after 31 calls");
  });

  it("hands the decision a spent budget the tests step or the parallel build flagged as the machine's fact, never as the agent's own words (MA-003)", async () => {
    const asked: Array<[string, Record<string, any>]> = [];
    const spent = { outcome: "escalated" as const, detail: { escalation: "other", reason: "Build's budget is spent: the card has no minutes left for the next run; a person decides", budgetSpent: true } };
    const p = build(noEconomy(), async () => spent, async (pack: string, check: Record<string, any>) => (asked.push([pack, check]), { reason: { choice: "other", confidence: 0.9 } }));
    const id = await approvedCard(p);
    expect((await p.get(id)).state).toBe("escalated");
    const escalation = asked.find(([pack]) => pack === "escalation_reason")![1].escalation;
    expect(escalation.agentReason ?? null).toBeNull();
    expect(escalation.agentWord ?? "").not.toContain("budget is spent");
    expect(escalation.facts).toContain("Build's budget is spent: the card has no minutes left for the next run");
  });

  it("escalates a run the watch ended for want of progress with no retry and no decision to ask, and the gate carries the contract's fields and the machine's suggestion", async () => {
    const stalled = { outcome: "fail" as const, detail: { error: `${NO_PROGRESS}: nothing turned red, green or committed in 45 minutes of work`, noProgress: true, options: ["run Build again, and take another way to it"], fault: "unknown", failing: "FAIL cart.test.ts", tried: ["12 tool calls and 3 edits, none of them new progress"] } };
    const asked: string[] = [];
    const ran: number[] = [];
    const p = build(noEconomy(), async () => (ran.push(1), stalled), async (pack: string) => (asked.push(pack), { reason: { choice: "too_complex", confidence: 0.9 } }));
    const id = await approvedCard(p);
    expect(ran).toHaveLength(1);
    expect(asked).toEqual([]);
    expect((await p.get(id)).state).toBe("escalated");
    expect((await p.get(id)).reason).toContain(NO_PROGRESS);
    const gate = (await p.approvals(id)).find((a) => a.kind === "escalated" && a.decision === null);
    expect(gate?.requested).toMatchObject({ options: ["run Build again, and take another way to it"], fault: "unknown", failing: "FAIL cart.test.ts", tried: ["12 tool calls and 3 edits, none of them new progress"], auto: { action: "suggestion" } });
  });

  it("hands a resumed run the newest ledger any Build run left, when the newest run left none", async () => {
    const ledger = { schema: 1 as const, slices: [{ id: 1, title: "Add export", status: "committed" as const, commit: "a".repeat(40) }] };
    const results = [{ outcome: "fail" as const, detail: { error: "boom one", ledger } }, { outcome: "escalated" as const, detail: { escalation: "other", reason: "stopped before it had a ledger" } }];
    const p = build(noEconomy(), async () => results.shift() ?? { outcome: "escalated" as const, detail: { escalation: "other", reason: "again" } });
    const id = await approvedCard(p);
    expect(await p.latestLedger(id)).toEqual(ledger);
    expect(await p.latestLedger((await p.createTask({ title: "Other" })).id)).toBeNull();
  });

  it("hands Build the commit its last passed run ended on, once there is one", async () => {
    const seen: unknown[] = [];
    const p = build(noEconomy(), async (ctx: StageContext) => (seen.push(ctx.passedBuildCommit), { outcome: "escalated" as const, detail: { escalation: "other", reason: "stop" } }));
    const id = await approvedCard(p);
    expect(seen).toEqual([undefined]);
    await db.query("update stage_runs set outcome = 'pass', output_commit = $2 where task_id = $1 and stage = 'implementing'", [id, "d".repeat(40)]);
    await p.decide(id, "approved");
    expect(seen).toEqual([undefined, "d".repeat(40)]);
  });

  it("folds what parallel writers landed into the ledger a run left before them, and keeps what they declared outside the plan", async () => {
    const ledger = { schema: 1 as const, slices: [{ id: 1, title: "Add export", status: "committed" as const, commit: "a".repeat(40) }, { id: 2, title: "Wire it", status: "red" as const, commit: null }] };
    const accepted: unknown[] = [];
    let runs = 0;
    const p = build(noEconomy(), async (ctx: StageContext) => {
      accepted.push(ctx.acceptedOutOfMap);
      runs += 1;
      if (runs === 1) return { outcome: "fail" as const, detail: { error: "boom one", ledger } };
      await ctx.emit?.("build.writer", { state: "dropped", steps: [1], rows: [{ id: 1, title: "Add export", commit: "c".repeat(40) }], outOfMap: ["no.ts"] });
      await ctx.emit?.("build.writer", { state: "landed", steps: [2], rows: [{ id: 2, title: "Wire it", commit: "b".repeat(40), actualLoc: 4 }], outOfMap: ["src/extra.ts"] });
      return { outcome: "escalated" as const, detail: { escalation: "other", reason: `stop ${runs}` } };
    });
    const id = await approvedCard(p);
    expect((await p.latestLedger(id))?.slices.map((s) => [s.id, s.status, s.commit])).toEqual([[1, "committed", "a".repeat(40)], [2, "committed", "b".repeat(40)]]);
    // The next run's context carries what the writers declared outside the plan.
    await p.decide(id, "approved");
    expect(accepted.at(-1)).toEqual(["src/extra.ts"]);
  });

  describe("the repeat stop", () => {
    const repeated = (tests: string[], over: Record<string, unknown> = {}) => ({
      outcome: "fail" as const,
      events: [{ at: new Date(0).toISOString(), kind: "economy.guard", payload: { action: "stop", calls: 40, cause: "repeat", failure: "aaaaaaaaaa", ...(tests.length ? { tests } : {}) } }],
      detail: { error: `${LOOP_STUCK}: repeat, the same failure 5 times over 40 calls`, testsStep: { scenarioTests: [{ scenario: "S1", file: "web/cart.test.ts" }] }, ...over },
    });

    it("raises a test change, with no model asked and no retry, when the repeated failure is in locked tests", async () => {
      const asked: unknown[] = [];
      const ran: number[] = [];
      const replans: Array<StageContext["replan"]> = [];
      const p = new TestPipeline(
        db,
        (stage) =>
          stage === "implementing"
            ? async () => (ran.push(1), repeated(["web/cart.test.ts"]))
            : stage === "test_design"
              ? async (ctx: StageContext) => (replans.push(ctx.replan), stubs.runnerFor(stage)(ctx))
              : stubs.runnerFor(stage),
        { inline: true, policies: previewOn, hasConfig: () => true, economy: noEconomy(), escalationDecide: { decide: (async (...a: unknown[]) => (asked.push(a), { reason: { choice: "flaky_tests", confidence: 0.9 } })) as never } },
      );
      const id = await approvedCard(p);
      expect(ran).toHaveLength(1);
      expect(asked).toEqual([]);
      const events = await p.events(id);
      expect(events.some((e) => e.kind === "transition" && e.payload.to === "test_design" && e.payload.outcome === "test_change")).toBe(true);
      expect(events.find((e) => e.kind === "build.test_change_request")?.payload).toMatchObject({ files: ["web/cart.test.ts"], request: expect.stringContaining("web/cart.test.ts") });
      // The planner reads that the loop guard raised it, not the implementer, and that the code can be the wrong part.
      const replan = replans.at(-1);
      expect(replan).toMatchObject({ raised_by: "loop guard (implementing)", reason: expect.stringContaining("The loop guard stopped the run") });
      expect(replan?.reason).toContain("The tests or the code can be wrong.");
      expect(replan?.reason).not.toContain("The implementer asks");
    });

    it("takes the too-complex path, as a fact with the evidence, when the repeated failure is not in locked tests", async () => {
      const asked: unknown[] = [];
      const p = build(noEconomy(), async () => repeated(["web/other.test.ts"]), async (...a: unknown[]) => (asked.push(a), { reason: { choice: "flaky_tests", confidence: 0.9 } }));
      const id = await approvedCard(p);
      expect(asked).toEqual([]);
      expect((await p.get(id)).state).toBe("escalated");
      const gate = (await p.approvals(id)).find((a) => a.kind === "escalated")!;
      expect(gate.requested).toMatchObject({ escalation: "too_complex", escalationDecision: { reason: "too_complex", source: "fact" } });
    });
  });

  it("tells the economy each card that closes, with its repository's config and the proposer; with no proposer it tells nothing", async () => {
    const closed: unknown[][] = [];
    const economy: Economy = { ...noEconomy(), cardClosed: async (...a) => void closed.push(a) };
    const propose = async () => null;
    const run = async (proposer?: { run: typeof propose | null }) => {
      const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, economy, ...(proposer ? { proposer } : {}) });
      const task = await p.createTask({ title: "Login page", criteria: ["x"], repoPath: "/r/a" });
      await p.start(task.id);
      for (let i = 0; i < 2; i++) await p.decide(task.id, "approved");
      expect((await p.get(task.id)).state).toBe("closed");
      return task.id;
    };
    const id = await run({ run: propose });
    expect(closed).toHaveLength(1);
    expect(closed[0]).toMatchObject(["/r/a", id, { facts: expect.any(String), propose_every: expect.any(Number) }, propose]);
    await run();
    await run({ run: null });
    expect(closed).toHaveLength(1);
  });

  it("does not wait for the proposer when a card closes: the next held card is released first, and the tick finishes on its own", async () => {
    let finish: () => void = () => {};
    const slow = new Promise<void>((resolve) => (finish = resolve));
    const started: string[] = [];
    const economy: Economy = { ...noEconomy(), cardClosed: async (_r, id) => (started.push(id), void (await slow)) };
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, economy, proposer: { run: async () => null } });
    const task = await p.createTask({ title: "Login page", criteria: ["x"], repoPath: "/r/a" });
    await p.start(task.id);
    for (let i = 0; i < 2; i++) await p.decide(task.id, "approved");
    expect((await p.get(task.id)).state).toBe("closed");
    expect(started).toEqual([task.id]);
    finish();
    await p.factTicksDone();
  });

  it("marks the facts the approved retro wrote as pending, not promoted, once the rules step wrote them, and not when the rules were skipped", async () => {
    const promoted: unknown[][] = [];
    const pending: unknown[][] = [];
    const economy: Economy = { ...noEconomy(), promoted: async (...a) => (promoted.push(a), a[1].length), pending: async (...a) => (pending.push(a), a[1].length) };
    const { mkdtemp } = await import("node:fs/promises");
    const { tmpdir } = await import("node:os");
    const run = async (applyRules: boolean) => {
      const worktree = await mkdtemp(join(tmpdir(), "promoted-"));
      const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, economy, closeDeps: { git: gitPort, exec: async (_c, args) => (args.includes("rev-parse") ? { code: 128, stdout: "", stderr: "" } : { code: 0, stdout: "", stderr: "" }), worktreeRemove: false } });
      stubs.plan("reviewing_memory", { outcome: "pass", detail: { rules: { markdown: "", factPromotions: [{ id: "aaaaaaaaaaaa", text: "Run the tests with `python -m pytest -q`.", section: "Commands" }] } } });
      const task = await p.createTask({ title: "Login page", criteria: ["x"], repoPath: "/r/a" });
      await p.start(task.id);
      for (let i = 0; i < 2; i++) await p.decide(task.id, "approved");
      await new PgTaskStore(db).updateTask(task.id, { worktreePath: worktree });
      await p.decide(task.id, "approved", undefined, { applyRules });
    };
    await run(false);
    expect(pending).toEqual([]);
    await run(true);
    expect(promoted).toEqual([]);
    expect(pending).toEqual([["/r/a", ["aaaaaaaaaaaa"], expect.any(String)]]);
  });

  it("escalates a stopped run on a stage that is not Build too", async () => {
    const p = new TestPipeline(db, (stage) => (stage === "verifying" ? async () => stuck : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const id = await approvedCard(p);
    expect((await p.get(id)).state).toBe("escalated");
    expect((await p.get(id)).reason).toContain(LOOP_STUCK);
  });
});

describe("a stage's notes", () => {
  it("logs a note a runner gives while it runs on the task's activity, against the run", async () => {
    pipeline = new TestPipeline(db, (stage) => (stage === "triage" ? async ({ note }) => {
      await note?.("waiting for the Codex login");
      return { outcome: "pass" };
    } : stubs.runnerFor(stage)), { inline: true, hasConfig: () => true });
    const task = await newTask();
    await pipeline.start(task.id);
    const [run] = await pipeline.stageRuns(task.id);
    const noted = (await pipeline.events(task.id)).find((e) => e.kind === "stage.note");
    expect(noted).toMatchObject({ stageRunId: run!.id, payload: { stage: "triage", note: "waiting for the Codex login" } });
  });
});

describe("the engine a stage run started on", () => {
  it("is recorded on the run as soon as the runner knows it, and shown with the run", async () => {
    const task = await newTask();
    const runnerFor = (stage: TaskState): StageRunner =>
      stage === "triage"
        ? async (context) => {
            await context.started?.({ container: "hardness-t1", inputCommit: null, engine: "claude:opus" });
            return stubs.runnerFor(stage)(context);
          }
        : stubs.runnerFor(stage);
    const p = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
    await p.start(task.id);
    const [run] = await p.stageRuns(task.id);
    expect(run).toMatchObject({ stage: "triage", containerId: "hardness-t1", engine: "claude:opus" });
    expect(toStageRun(run!).engine).toBe("claude:opus");
  });
});

describe("the run record a stage run ended with", () => {
  it("stores the runtime, the pinned model, the SDK version and the fingerprint, and shows them with the run", async () => {
    const task = await newTask();
    const info = { runtime: "eve", engine: "codex:sol", modelId: "gpt-5.6-terra", sdk: { name: "eve", version: "1.0.0" }, fingerprint: "f".repeat(64) };
    const runnerFor = (stage: TaskState): StageRunner =>
      stage === "triage" ? async (context) => ({ ...(await stubs.runnerFor(stage)(context)), run: { info } }) : stubs.runnerFor(stage);
    const p = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
    await p.start(task.id);
    const [run] = await p.stageRuns(task.id);
    expect(run).toMatchObject({ runtime: "eve", modelId: "gpt-5.6-terra", sdkVersion: "1.0.0", fingerprint: info.fingerprint });
    expect(toStageRun(run!)).toMatchObject({ runtime: "eve", modelId: "gpt-5.6-terra", sdkVersion: "1.0.0", fingerprint: info.fingerprint });
  });

  it("stores the effort and the tokens the run reported, and how long it took", async () => {
    const task = await newTask();
    const info = { runtime: "claude", engine: "claude:opus", modelId: "claude-opus-5-5", effort: "high" as const, sdk: { name: "sdk", version: "1" }, fingerprint: "a".repeat(64) };
    const runnerFor = (stage: TaskState): StageRunner =>
      stage === "triage" ? async (context) => ({ ...(await stubs.runnerFor(stage)(context)), usage: { turns: 2, costUsd: 0.5, tokens: { input: 1200, output: 340, cached: 900 } }, run: { info } }) : stubs.runnerFor(stage);
    const p = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
    await p.start(task.id);
    const [run] = await p.stageRuns(task.id);
    const shown = toStageRun(run!);
    expect(shown).toMatchObject({ effort: "high", tokens: { input: 1200, output: 340 }, error: null });
    expect(shown.durationMs).toBe(run!.endedAt!.getTime() - run!.startedAt.getTime());
  });

  it("keeps the error text of a run that threw, where the event window may no longer reach it", async () => {
    const task = await newTask();
    const runnerFor = (stage: TaskState): StageRunner => (stage === "triage" ? async () => Promise.reject(new Error("the container never started")) : stubs.runnerFor(stage));
    const p = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
    await p.start(task.id);
    const runs = (await p.stageRuns(task.id)).map(toStageRun);
    expect(runs[0]).toMatchObject({ status: "failed", error: "the container never started", effort: null, tokens: null });
  });

  it("keeps an error with a NUL byte and a megabyte of text as a capped line, so the run's finish can never fail on it", async () => {
    const task = await newTask();
    const huge = `boom\u0000${"x".repeat(1_000_000)}`;
    const runnerFor = (stage: TaskState): StageRunner => (stage === "triage" ? async () => Promise.reject(new Error(huge)) : stubs.runnerFor(stage));
    const p = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
    await p.start(task.id);
    const [run] = await p.stageRuns(task.id);
    expect(run).toMatchObject({ status: "failed" });
    expect(run!.error).toHaveLength(2000);
    expect(run!.error!.startsWith("boomxxx")).toBe(true);
    expect(run!.error).not.toContain("\u0000");
    const finished = (await p.events(task.id)).find((e) => e.kind === "stage.finished");
    expect(finished?.payload.error).toBe(run!.error);
  });

  it("keeps an error well formed when an emoji straddles the cap, and cleans the error a result carries in its detail too", async () => {
    const task = await newTask();
    const straddling = `${"x".repeat(1996)}😀tail`;
    const runnerFor = (stage: TaskState): StageRunner =>
      stage === "triage" ? async () => ({ outcome: "fail", detail: { error: `bad\u0000${straddling}` } }) : stubs.runnerFor(stage);
    const p = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
    await p.start(task.id);
    const [run] = await p.stageRuns(task.id);
    expect(run!.status).toBe("failed");
    expect(/[\ud800-\udfff]/.test(run!.error!.replace(/[\ud800-\udbff][\udc00-\udfff]/g, ""))).toBe(false);
    expect(run!.error!.length).toBeLessThanOrEqual(2000);
    expect(run!.error).not.toContain("\u0000");
    const finished = (await p.events(task.id)).find((e) => e.kind === "stage.finished")!;
    // The detail's copy is clean too, and whole: the replan reads the tail of it.
    expect((finished.payload.detail as { error: string }).error).toBe(`bad${straddling}`);
    // The cap falls inside the emoji: the pair goes whole, not half.
    expect(run!.error).toBe(`bad${"x".repeat(1996)}`);
  });

  it("is null on effort, tokens and error for a run that reported none, and has no duration while it runs", async () => {
    const task = await newTask();
    const [{ id }] = (await db.query("insert into stage_runs (task_id, stage, attempt, status, started_at) values ($1, 'triage', 1, 'running', now()) returning id", [task.id])) as [{ id: string }];
    const run = (await new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true }).stageRuns(task.id)).find((r) => r.id === id)!;
    expect(toStageRun(run)).toMatchObject({ effort: null, tokens: null, error: null, durationMs: null });
  });

  it("is null on a run whose result named none", async () => {
    const task = await newTask();
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
    await p.start(task.id);
    const [run] = await p.stageRuns(task.id);
    expect(toStageRun(run!)).toMatchObject({ runtime: null, modelId: null, sdkVersion: null, fingerprint: null });
  });
});

describe("deleting a task", () => {
  it("removes its worktree from disk too, so a deleted task leaves nothing behind", async () => {
    const root = realpathSync(mkdtempSync(join(tmpdir(), "delete-")));
    const repoPath = join(root, "repo");
    mkdirSync(repoPath);
    const git = (...args: string[]) =>
      execFileSync("git", ["-C", repoPath, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", ...args], { encoding: "utf8" });
    git("init", "-q", "-b", "main");
    writeFileSync(join(repoPath, "a.txt"), "a\n");
    git("add", "-A");
    git("commit", "-q", "-m", "init");
    const task = await pipeline.createTask({ title: "Login page", repoPath });
    const workspace = workspaceFor(task, repoPath, join(root, "wt"));
    await ensureWorktree(repoPath, workspace);
    await db.query("update tasks set branch = $2, worktree_path = $3 where id = $1", [task.id, workspace.branch, workspace.path]);

    await pipeline.delete(task.id);

    expect(existsSync(workspace.path)).toBe(false);
    await expect(pipeline.get(task.id)).rejects.toBeInstanceOf(TaskNotFoundError);
  });
});

describe("removing a card's clone", () => {
  it("removes a clone from disk, but says so instead of silently dropping commits no remote has", async () => {
    const root = realpathSync(mkdtempSync(join(tmpdir(), "rmclone-")));
    const repoPath = join(root, "repo");
    mkdirSync(repoPath);
    const git = (...args: string[]) =>
      execFileSync("git", ["-C", repoPath, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", ...args], { encoding: "utf8" });
    git("init", "-q", "-b", "main");
    writeFileSync(join(repoPath, "a.txt"), "a\n");
    git("add", "-A");
    git("commit", "-q", "-m", "init");
    const task = await pipeline.createTask({ title: "Login page", repoPath });
    const workspace = workspaceFor(task, repoPath, join(root, "wt"));
    await ensureClone(repoPath, workspace);
    await db.query("update tasks set branch = $2, worktree_path = $3 where id = $1", [task.id, workspace.branch, workspace.path]);
    writeFileSync(join(workspace.path, "b.txt"), "b\n");
    await commitAll(workspace.path, "feat: b");

    await expect(pipeline.removeWorktree(task.id)).rejects.toBeInstanceOf(WorktreeUnpushedError);
    expect(existsSync(workspace.path)).toBe(true);
    expect((await pipeline.removeWorktree(task.id, { discard: true })).worktreePath).toBeNull();
    expect(existsSync(workspace.path)).toBe(false);
  });
});

describe("a card that ends removes its workspace", () => {
  /** A repo and a card's clone of it, wired onto a PR card waiting at pr_watch. */
  const watchedClone = async (over: { path?: string } = {}) => {
    const root = realpathSync(mkdtempSync(join(tmpdir(), "endclone-")));
    const repoPath = join(root, "repo");
    mkdirSync(repoPath);
    const git = (...args: string[]) =>
      execFileSync("git", ["-C", repoPath, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", ...args], { encoding: "utf8" });
    git("init", "-q", "-b", "main");
    writeFileSync(join(repoPath, "a.txt"), "a\n");
    git("add", "-A");
    git("commit", "-q", "-m", "init");
    const task = await pipeline.createTask({ title: "PR #12", repoPath, route: "review", source: { kind: "github_pr", repo: "o/a", number: 12, url: "https://github.com/o/a/pull/12", headRef: "feat/x", baseRef: "main" } });
    const workspace = workspaceFor(task, repoPath, join(root, "wt"));
    await ensureClone(repoPath, workspace);
    const path = over.path ?? workspace.path;
    await db.query("update tasks set state = 'pr_watch', branch = $2, worktree_path = $3 where id = $1", [task.id, workspace.branch, path]);
    return { task, workspace, repoPath, root };
  };

  it("removes the clone when the PR merges, and clears the path and logs it", async () => {
    const { task, workspace } = await watchedClone();
    expect((await pipeline.prWatch(task.id, "merged")).state).toBe("closed");
    expect(existsSync(workspace.path)).toBe(false);
    expect((await pipeline.get(task.id)).worktreePath).toBeNull();
    expect((await pipeline.events(task.id)).some((e) => e.kind === "worktree.removed")).toBe(true);
  });

  it("removes the clone of an archived card too", async () => {
    const { task, workspace } = await watchedClone();
    expect((await pipeline.archive(task.id, "pr_closed")).state).toBe("archived");
    expect(existsSync(workspace.path)).toBe(false);
    expect((await pipeline.get(task.id)).worktreePath).toBeNull();
  });

  it("clears the path of every ended card that shared the folder", async () => {
    const { task, workspace, repoPath } = await watchedClone();
    const other = await pipeline.createTask({ title: "older review", repoPath });
    await db.query("update tasks set state = 'closed', worktree_path = $2 where id = $1", [other.id, workspace.path]);
    await pipeline.prWatch(task.id, "merged");
    expect(existsSync(workspace.path)).toBe(false);
    expect((await pipeline.get(other.id)).worktreePath).toBeNull();
  });

  it("keeps the folder while another open card uses it", async () => {
    const { task, workspace, repoPath } = await watchedClone();
    const holder = await pipeline.createTask({ title: "next review", repoPath });
    await db.query("update tasks set worktree_path = $2 where id = $1", [holder.id, workspace.path]);
    await pipeline.prWatch(task.id, "merged");
    expect(existsSync(workspace.path)).toBe(true);
    expect((await pipeline.get(holder.id)).worktreePath).toBe(workspace.path);
  });

  it("keeps a clone with unpushed commits and says why on the card", async () => {
    const { task, workspace } = await watchedClone();
    writeFileSync(join(workspace.path, "b.txt"), "b\n");
    await commitAll(workspace.path, "feat: b");
    expect((await pipeline.prWatch(task.id, "merged")).state).toBe("closed");
    expect(existsSync(workspace.path)).toBe(true);
    expect((await pipeline.get(task.id)).worktreePath).toBe(workspace.path);
    const kept = (await pipeline.events(task.id)).find((e) => e.kind === "worktree.kept");
    expect(kept?.payload).toMatchObject({ reason: expect.stringMatching(/unpushed/) });
  });

  it("never removes the repository's own checkout", async () => {
    const { task, repoPath } = await watchedClone();
    await db.query("update tasks set worktree_path = $2 where id = $1", [task.id, repoPath]);
    await pipeline.prWatch(task.id, "merged");
    expect(existsSync(join(repoPath, "a.txt"))).toBe(true);
  });

  it("a failed removal does not fail the close", async () => {
    const { task } = await watchedClone({ path: "/nonexistent/not-a-workspace" });
    expect((await pipeline.prWatch(task.id, "merged")).state).toBe("closed");
    expect((await pipeline.get(task.id)).worktreePath).toBe("/nonexistent/not-a-workspace");
  });
});

describe("invalid requests", () => {
  it("rejects an action that does not fit the state and changes nothing", async () => {
    const task = await newTask();

    await expect(pipeline.decide(task.id, "approved")).rejects.toBeInstanceOf(TransitionError);
    expect((await pipeline.get(task.id)).state).toBe("draft");
    expect((await pipeline.events(task.id)).map((e) => e.kind)).toEqual(["task.created"]);
    expect(await pipeline.approvals(task.id)).toEqual([]);
  });

  it("reports unknown tasks", async () => {
    await expect(pipeline.start("00000000-0000-0000-0000-000000000000")).rejects.toBeInstanceOf(
      TaskNotFoundError,
    );
  });
});

describe("events", () => {
  it("tells listeners about every logged event, in order", async () => {
    const seen: string[] = [];
    pipeline = new TestPipeline(db, stubs.runnerFor, {
      policies: previewOn,
      inline: true, hasConfig: () => true,
      onEvent: (event) => {
        seen.push(event.kind);
      },
    });
    const task = await newTask();
    await pipeline.start(task.id);

    expect(seen).toEqual([
      "task.created",
      "transition",
      "stage.started",
      "stage.finished",
      "transition",
      "stage.started",
      "stage.finished",
      "transition",
    ]);
    expect((await pipeline.events(task.id)).map((e) => e.kind)).toEqual(seen);
  });
});

describe("ingested stage output", () => {
  it("stores events, artifacts and usage the runner reports", async () => {
    const task = await newTask();
    stubs.plan("triage", {
      outcome: "pass",
      events: [{ at: "2026-01-01T00:00:00Z", kind: "tool", payload: { name: "Read" } }, { at: "t", kind: "stage.note", payload: {} }],
      artifacts: [{ kind: "report", path: "/tmp/r.md", label: "R", sha256: "abc" }],
      usage: { turns: 4, costUsd: 0.25 },
    });
    await pipeline.start(task.id);

    const kinds = (await pipeline.events(task.id)).map((e) => e.kind);
    expect(kinds).toContain("stage.tool");
    expect(kinds).toContain("stage.note");
    expect(kinds).not.toContain("stage.stage.note");
    const [run] = await pipeline.stageRuns(task.id);
    const tool = (await pipeline.events(task.id)).find((e) => e.kind === "stage.tool");
    expect(tool).toMatchObject({ stageRunId: run?.id, payload: { name: "Read", at: "2026-01-01T00:00:00Z" } });
    expect(await pipeline.artifacts(task.id)).toMatchObject([
      { kind: "report", path: "/tmp/r.md", label: "R", sha256: "abc", stageRunId: run?.id },
    ]);
    expect(run?.turns).toBe(4);
    expect(Number(run?.costUsd)).toBe(0.25);
  });

  it("shows needsInput and requested actions on the approval", async () => {
    const task = await newTask();
    const needsInput = [{ question: "Which db?", recommended: "pg" }];
    const requested = [{ kind: "tracker_write" as const, target: "o/r#1", payload: { body: "hi" } }];
    stubs.plan("triage", { outcome: "needs_input", needsInput, requested, detail: { summary: "s" } });
    const asking = await pipeline.start(task.id);

    expect(asking.state).toBe("awaiting_answers");
    const [approval] = await pipeline.approvals(task.id);
    expect(approval?.requested).toMatchObject({ summary: "s", questions: needsInput, actions: requested });
    // An agent's own questions are not posted by themselves: they wait for a tap.
    expect((await pipeline.events(task.id)).filter((e) => e.kind === "task.questions")).toEqual([]);
    const tapped = await pipeline.postQuestions(task.id);
    expect(tapped.posted).toBe(true);
    const asked = (await pipeline.events(task.id)).filter((e) => e.kind === "task.questions");
    expect(asked).toHaveLength(1);
    expect(asked[0]!.payload).toMatchObject({ body: expect.stringContaining("Which db?"), secret: false, by: "person" });
    expect(String(asked[0]!.payload.body)).toContain("pg");
    // The same questions are posted once, however many taps.
    expect((await pipeline.postQuestions(task.id)).posted).toBe(false);
    expect((await pipeline.events(task.id)).filter((e) => e.kind === "task.questions")).toHaveLength(1);
  });

  it("posts the questions the machine built from the signals by itself, once, and refuses one that carries a token", async () => {
    const built = [{ question: "Is this a bug or a feature? The triage signals read it as a bug, 0.62", recommended: "bug" }];
    stubs.plan("triage", { outcome: "needs_input", needsInput: built, detail: { summary: "s", questionsBy: "machine" } });
    const task = await newTask();
    await pipeline.start(task.id);
    const asked = (await pipeline.events(task.id)).filter((e) => e.kind === "task.questions");
    expect(asked).toHaveLength(1);
    expect(asked[0]!.payload).toMatchObject({ body: expect.stringContaining("Is this a bug or a feature?"), secret: false, by: "machine" });
    // A triage re-run after a crash asks the same questions: nothing new is posted.
    const again = await (pipeline as unknown as { postQuestionsOnce(id: string, q: typeof built, by: "machine"): Promise<boolean> }).postQuestionsOnce(task.id, built, "machine");
    expect(again).toBe(false);
    expect((await pipeline.events(task.id)).filter((e) => e.kind === "task.questions")).toHaveLength(1);

    const leaky = [{ question: `Is this ${["ghp", "a".repeat(36)].join("_")} a bug?`, recommended: null }];
    stubs.plan("triage", { outcome: "needs_input", needsInput: leaky, detail: { summary: "s" } });
    const other = await newTask();
    await pipeline.start(other.id);
    await expect(pipeline.postQuestions(other.id)).rejects.toBeInstanceOf(QuestionsCarrySecretError);
    stubs.plan("triage", { outcome: "needs_input", needsInput: leaky, detail: { summary: "s", questionsBy: "machine" } });
    const auto = await newTask();
    await pipeline.start(auto.id);
    expect((await pipeline.events(auto.id)).find((e) => e.kind === "task.questions")?.payload).toMatchObject({ secret: true });
  });

  it("answers the tap with no_questions away from the questions gate", async () => {
    const task = await newTask();
    await expect(pipeline.postQuestions(task.id)).rejects.toBeInstanceOf(NoQuestionsToPostError);
  });
});

describe("what a running stage may emit", () => {
  it("logs an allowlisted row and drops any other kind with a warning, never logging it", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    const emitting: StageRunner = async (context) => {
      await context.emit?.("ship.ready", {});
      await (context.emit as unknown as (kind: string, payload: object) => Promise<void>)("transition", { event: "approved", from: "awaiting_approval", to: "implementing" });
      await (context.emit as unknown as (kind: string, payload: object) => Promise<void>)("task.reply", { text: "hi" });
      return { outcome: "pass", detail: { outcome: "plan", record: { kind: "feature", goal: "g", size: "small", urgency: "normal", risk: "low", reason: "r" }, criteria: [] } };
    };
    pipeline = new TestPipeline(db, (stage) => (stage === "triage" ? emitting : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await newTask();
    await pipeline.start(task.id);
    const kinds = (await pipeline.events(task.id)).map((e) => e.kind);
    expect(kinds).toContain("ship.ready");
    expect(kinds.filter((k) => k === "task.reply")).toEqual([]);
    expect((await pipeline.events(task.id)).filter((e) => e.kind === "transition" && e.payload.event === "approved")).toEqual([]);
    expect(warn).toHaveBeenCalledTimes(2);
    warn.mockRestore();
  });
});

describe("a Slack thread attached to a card", () => {
  const thread = { channel: "C1", ts: "1700000000.000100", permalink: "https://x.slack.com/archives/C1/p1700000000000100", authorId: "U2" };
  it("goes into the card's links and its author into the followers, never into the sources, and is logged with ids only", async () => {
    const task = await pipeline.createTask({ title: "Login page", source: { kind: "jira", key: "PAY-1", url: "https://x/PAY-1", issueType: "Task" } });
    const out = await pipeline.attachThread(task.id, thread);
    const card = (await pipeline.get(task.id)).card!;
    expect(card.links).toMatchObject({ "slack:C1:1700000000.000100": thread.permalink });
    expect(card.followers).toContain("U2");
    expect(card.sources).toHaveLength(1);
    expect(out).toEqual({ priority: null });
    const event = (await pipeline.events(task.id)).find((e) => e.kind === "conversation.attached");
    expect(event?.payload).toEqual({ channel: "C1", ts: "1700000000.000100" });
    await pipeline.attachThread(task.id, thread);
    expect((await pipeline.get(task.id)).card!.followers.filter((f) => f === "U2")).toHaveLength(1);
  });
  it("answers the card's priority when it has one", async () => {
    const task = await pipeline.createTask({ title: "Login page" });
    await db.query("update tasks set record = $1 where id = $2", [JSON.stringify({ urgencyDetail: { priority: "P1", subScores: {} } }), task.id]);
    expect(await pipeline.attachThread(task.id, thread)).toEqual({ priority: "P1" });
  });
});

describe("a PR review's links", () => {
  const pr = { url: "https://github.com/acme/app/pull/12", number: 12, repo: "acme/app" };
  it("are kept on the review's card, and each linked card logs the review with ids only", async () => {
    const review = await pipeline.createTask({ title: "Review PR 12", route: "review" });
    const work = await pipeline.createTask({ title: "Export CSV" });
    const links = { at: "2026-11-12T10:00:00.000Z", jira: [{ key: "DISC-1", url: "https://x/DISC-1", summary: "Export", how: "key" as const }], cards: [{ id: work.id, title: "Export CSV", how: "fact" as const, fact: "branch" }] };
    await pipeline.recordReview(review.id, links, pr);
    expect((await pipeline.get(review.id)).card?.reviewLinks).toEqual(links);
    expect((await pipeline.get(review.id)).card?.sources).toHaveLength(0);
    const event = (await pipeline.events(work.id)).find((e) => e.kind === "card.pr_reviewed");
    expect(event?.payload).toEqual({ prUrl: pr.url, number: 12, taskId: review.id });
    // The review's own activity does not log it: it carries the links in its stage detail.
    expect((await pipeline.events(review.id)).some((e) => e.kind === "card.pr_reviewed")).toBe(false);
  });

  it("a linked card that is gone does not fail the record", async () => {
    const review = await pipeline.createTask({ title: "Review PR 12", route: "review" });
    const links = { at: "t", jira: [], cards: [{ id: "00000000-0000-4000-8000-000000000000", title: "Gone", how: "decision" as const }] };
    await expect(pipeline.recordReview(review.id, links, pr)).resolves.toBeUndefined();
    expect((await pipeline.get(review.id)).card?.reviewLinks).toEqual(links);
  });
});

describe("a PR card at pr_watch", () => {
  const watching = async (route: "review" | "ci_fix" | "address") => {
    const task = await pipeline.createTask({ title: "PR #12", route, source: { kind: "github_pr", repo: "o/a", number: 12, url: "https://github.com/o/a/pull/12", headRef: "feat/x", baseRef: "main" } });
    await db.query("update tasks set state = 'pr_watch' where id = $1", [task.id]);
    return task.id;
  };

  it("is listed as watching, and a merge or a close ends it as closed", async () => {
    const merged = await watching("review");
    const closed = await watching("ci_fix");
    expect((await pipeline.watching()).map((t) => t.id).sort()).toEqual([merged, closed].sort());
    expect((await pipeline.prWatch(merged, "merged")).state).toBe("closed");
    expect((await pipeline.prWatch(closed, "closed")).state).toBe("closed");
    expect(await pipeline.watching()).toEqual([]);
  });

  it("responded runs the route's first stage again and keeps the key; a card that moved on refuses the word", async () => {
    const quiet = new TestPipeline(db, () => async () => ({ outcome: "pass" as const }), { inline: false, hasConfig: () => true });
    const id = await watching("address");
    const looped = await quiet.prWatch(id, "responded", "sha1:t");
    expect(looped.state).toBe("addressing");
    expect(looped.retries.watchKey).toBe("sha1:t");
    await quiet.shutdown();
    await expect(pipeline.prWatch(id, "merged")).rejects.toThrow(TaskMovedError);
  });

  it("loops back at a person's word on the card itself (the board's r), on the PR's head as it is now; a card that is not watching refuses, and a head that cannot be moved keeps it watching", async () => {
    const synced: string[][] = [];
    let refuse: Error | null = null;
    const quiet = new TestPipeline(db, () => async () => ({ outcome: "pass" as const }), { inline: false, hasConfig: () => true, syncPrHead: async (...a: string[]) => { if (refuse) throw refuse; synced.push(a); } });
    const id = await watching("review");
    await db.query("update tasks set repo_path = '/r/a', worktree_path = '/wt/a/pr-12' where id = $1", [id]);
    refuse = new Error("the workspace has 1 commit(s) not pushed");
    await expect(quiet.rewatchNow(id)).rejects.toThrow(/not pushed/);
    expect((await quiet.get(id)).state).toBe("pr_watch");
    refuse = null;
    expect((await quiet.rewatchNow(id)).state).toBe("reviewing");
    expect(synced).toEqual([["/r/a", "feat/x", "/wt/a/pr-12"]]);
    await expect(quiet.rewatchNow(id)).rejects.toThrow(NotWatchingError);
    await quiet.shutdown();
  });

  it("is found with the route's other cards by findOpenBySource, never once ended", async () => {
    const id = await watching("review");
    expect((await pipeline.findOpenBySource("o/a", 12, "github_pr")).map((t) => t.id)).toEqual([id]);
    await pipeline.prWatch(id, "merged");
    expect(await pipeline.findOpenBySource("o/a", 12, "github_pr")).toEqual([]);
  });
});

describe("the address of a card's PR", () => {
  it("is known as soon as the PR exists (the stage that opened it finished), not only after a merge", async () => {
    const task = await pipeline.createTask({ title: "Login page" });
    expect(await pipeline.prLinkOf(task.id)).toBeNull();
    await pipeline.record(task.id, "stage.finished", { detail: { prUrl: "https://github.com/acme/app/pull/4", prNumber: 4 } });
    expect(await pipeline.prLinkOf(task.id)).toBe("https://github.com/acme/app/pull/4");
    await pipeline.record(task.id, "stage.finished", { detail: { prUrl: "javascript:alert(1)" } });
    expect(await pipeline.prLinkOf(task.id)).toBe("https://github.com/acme/app/pull/4");
  });
});

describe("the design budget", () => {
  const spentBudget = { tokens: 1_200_000, tokensCounted: true, minutes: 20, spent: "tokens", limits: { max_tokens: 1_000_000, max_minutes: 45 } };
  /** The plan stage (a stand-in for any stage that runs a designer pack) escalates once with the spent design budget, then runs as the stub does. */
  const escalating = (ran: string[]): ((stage: TaskState) => StageRunner) => (stage) =>
    stage === "test_design"
      ? async (context) => (ran.push(stage), ran.length === 1 ? { outcome: "escalated" as const, detail: { escalation: "design_budget", reason: "the design budget is spent: a person decides", designBudget: spentBudget } } : stubs.runnerFor(stage)(context))
      : stubs.runnerFor(stage);

  it("reads the card's design runs against the repo's design.budget", async () => {
    const p = new TestPipeline(db, (stage) => stubs.runnerFor(stage), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    expect(await p.designBudgetState(task.id)).toMatchObject({ tokens: null, minutes: 0, spent: null, limits: { max_tokens: 1_000_000, max_minutes: 45 } });
    await p.record(task.id, "design.run", { pack: "design_spec", tokens: 1_000_001, minutes: 2, outcome: "pass" });
    expect((await p.designBudgetState(task.id)).spent).toBe("tokens");
  });

  it("lists the shas the machine picked for the ui-designer, from its own rows", async () => {
    const p = new TestPipeline(db, (stage) => stubs.runnerFor(stage), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    expect(await p.helperPicked(task.id)).toEqual([]);
    await p.record(task.id, "build.helper_picked", { slice: 2, base: "a", helperTip: "b", onto: "a", picked: ["c1", "c2"], tip: "c2" });
    await p.record(task.id, "build.helper_picked", { slice: 3, base: "c2", helperTip: "d", onto: "c2", picked: ["c3", 7], tip: "c3" });
    expect(await p.helperPicked(task.id)).toEqual(["c1", "c2", "c3"]);
  });

  it("gives the card a fresh design budget when a person approves a design_budget escalation", async () => {
    const ran: string[] = [];
    const p = new TestPipeline(db, escalating(ran), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    expect((await p.get(task.id)).state).toBe("escalated");
    await p.decide(task.id, "approved");
    const kinds = (await p.events(task.id)).map((e) => e.kind);
    expect(kinds.filter((k) => k === "design.budget_reset")).toHaveLength(1);
    expect(kinds).not.toContain("design.card_off");
    expect(await p.designCardOff(task.id)).toBe(false);
  });

  it("also turns design off for the card when the approval says so", async () => {
    const ran: string[] = [];
    const p = new TestPipeline(db, escalating(ran), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved", undefined, { design: "off" });
    const kinds = (await p.events(task.id)).map((e) => e.kind);
    expect(kinds).toContain("design.budget_reset");
    expect(kinds).toContain("design.card_off");
    expect(await p.designCardOff(task.id)).toBe(true);
  });

  it("writes the design rows only once the decision has gone through: a decision that throws leaves the card undecided and design on", async () => {
    const ran: string[] = [];
    const p = new TestPipeline(db, escalating(ran), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    const spy = vi.spyOn(p as unknown as { apply: () => Promise<unknown> }, "apply").mockRejectedValueOnce(new Error("boom"));
    await expect(p.decide(task.id, "approved", undefined, { design: "off" })).rejects.toThrow("boom");
    spy.mockRestore();
    expect((await p.get(task.id)).state).toBe("escalated");
    expect((await p.events(task.id)).filter((e) => e.kind === "design.budget_reset" || e.kind === "design.card_off")).toEqual([]);
    expect(await p.designCardOff(task.id)).toBe(false);
  });

  it("does not store or learn a `design: off` given at any gate but a design_budget escalation", async () => {
    const p = new TestPipeline(db, (stage) => (stage === "test_design" ? async () => ({ outcome: "escalated" as const, detail: { escalation: "plan_wrong", reason: "x" } }) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved", undefined, { design: "off" });
    const gate = (await p.approvals(task.id)).find((a) => a.kind === "escalated")!;
    expect(gate.response ?? {}).not.toHaveProperty("design");
    expect(await p.designCardOff(task.id)).toBe(false);
  });

  it("keeps `design: off` on the approval of a design_budget escalation, where it is the person's answer", async () => {
    const p = new TestPipeline(db, escalating([]), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await p.decide(task.id, "approved", undefined, { design: "off" });
    expect((await p.approvals(task.id)).find((a) => a.kind === "escalated")!.response).toMatchObject({ design: "off" });
  });

  it("leaves a Build-budget escalation without a design reset", async () => {
    const p = new TestPipeline(db, (stage) => (stage === "test_design" ? async () => ({ outcome: "escalated" as const, detail: { escalation: "plan_wrong", reason: "x" } }) : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    expect((await p.get(task.id)).state).toBe("escalated");
    await p.decide(task.id, "approved");
    expect((await p.events(task.id)).some((e) => e.kind === "design.budget_reset")).toBe(false);
  });
});

describe("the design sign-off gate (RFC 0013 phase 3)", () => {
  it("opens the design gate with the e2e report as what it asks, and delivers on approval", async () => {
    stubs.plan("e2e", { outcome: "pass", detail: { step: "e2e", verdict: "pass", design: { wcag: "AA", a11y: null, parity: null, findings: [], gate: { fires: true, why: ["low_confidence"] } } } });
    const task = await newTask();
    expect(await startAndApprove(task.id)).toMatchObject({ state: "awaiting_design" });
    const gate = (await pipeline.approvals(task.id)).find((a) => a.decision === null)!;
    expect(gate).toMatchObject({ kind: "awaiting_design", requested: { design: { gate: { fires: true } } } });
    expect((await pipeline.decide(task.id, "approved")).state).not.toBe("awaiting_design");
    expect(await stagesRun(task.id)).toContain("delivering");
  });
  it("goes on to delivering with no gate when the review leaves nothing for a person", async () => {
    stubs.plan("e2e", { outcome: "pass", detail: { design: { gate: { fires: false, why: [] } } } });
    const task = await newTask();
    await startAndApprove(task.id);
    expect(await stagesRun(task.id)).toContain("delivering");
    expect((await pipeline.approvals(task.id)).map((a) => a.kind)).not.toContain("awaiting_design");
  });
  const designBlocked = { outcome: "fail" as const, detail: { step: "design", design: { wcag: null, a11y: null, parity: null, findings: [], gate: { fires: true, why: ["open_findings"] } } }, findings: [{ id: "Dabcd1234", path: "figma:12:34/12:35", line: 0, severity: "blocker", title: "Pay colour", body: "b", confidence: 0.9, category: "design" as const }] };
  it("sends the design blockers back to Build, and the same set again to a person at the sign-off (verify.build_rounds is 1)", async () => {
    stubs.plan("e2e", designBlocked, designBlocked);
    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, hasConfig: () => true, policies: { for: async () => ({ ...DEFAULT_POLICY, factory: factoryConfigOf({ verify: { build_rounds: 1 } }) }) } });
    const task = await newTask();
    expect(await startAndApprove(task.id)).toMatchObject({ state: "awaiting_design" });
    expect((await stagesRun(task.id)).filter((s) => s === "e2e")).toHaveLength(2);
    expect((await stagesRun(task.id)).filter((s) => s === "implementing").length).toBeGreaterThanOrEqual(2);
  });
  it("does not count an e2e failure that is not a design blocker set against the design rounds", async () => {
    const plain = { outcome: "fail" as const, detail: { step: "e2e" }, findings: designBlocked.findings };
    stubs.plan("e2e", plain, plain);
    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, hasConfig: () => true, policies: { for: async () => ({ ...DEFAULT_POLICY, factory: factoryConfigOf({ verify: { build_rounds: 1 } }) }) } });
    const task = await newTask();
    expect((await startAndApprove(task.id)).state).not.toBe("awaiting_design");
  });
});

describe("the design sign-off's answers (RFC 0013 phase 3)", () => {
  const learned: Array<Record<string, unknown>> = [];
  const truths: Array<{ name: string; body: Record<string, unknown> }> = [];
  const finding = (id: string, severity = "should_fix") => ({ id, path: "figma:F1/12:34", line: 0, severity, title: "Pay colour", body: "b", confidence: 0.9, category: "design" as const, design: { source: "parity" as const, frame: "F1", node: "12:34", element: "button.pay", kind: "token" } });
  const row = (state: string, status: "compared" | "not_compared") => ({ frame: "F1", name: "Checkout", node: "12:34", scenario: "S1", viewport: "1440x900", state, status, capture: "/s/c.png", render: "/s/r.png", diff: null, pair: "/s/p.png", diffRatio: 0.1 });
  const design = { wcag: "AA", a11y: null, parity: { ran: true, runId: "r1-parity", confidence: 0.9, bar: 0.75, designInput: "complete", frames: [row("default", "compared"), row("hover", "not_compared")], counts: { blocker: 0, should_fix: 2, nit: 0, waived: 0 }, summary: "" }, findings: [finding("D1"), finding("D2")], classified: [{ id: "D1", recordId: "rec-1" }], gate: { fires: true, why: ["open_findings"] } };
  const made: Pipeline[] = [];
  const make = (opts: { kept?: boolean; seen?: Array<Array<{ title: string }>> } = {}) => {
    const runner = (stage: TaskState): StageRunner => {
      const inner = stubs.runnerFor(stage);
      return stage === "implementing" && opts.seen ? async (ctx) => (opts.seen!.push((ctx.priorFindings ?? []) as Array<{ title: string }>), inner(ctx)) : inner;
    };
    const p = new TestPipeline(db, runner, { inline: true, policies: previewOn, hasConfig: () => true, truth: { learned: async (f: Record<string, unknown>) => (learned.push(f), true) } as never, designTruth: async (_task, name, body) => (truths.push({ name, body: body as Record<string, unknown> }), `/gt/${name}`), truthKept: async () => opts.kept ?? true });
    made.push(p);
    return p;
  };
  const atGate = async (p: Pipeline) => {
    stubs.plan("e2e", { outcome: "pass", detail: { step: "e2e", verdict: "pass", design } });
    const task = await p.createTask({ title: "Checkout", criteria: ["pay works"] });
    await p.start(task.id);
    expect(await p.decide(task.id, "approved")).toMatchObject({ state: "awaiting_design" });
    return task.id;
  };
  const openFindings = async (p: Pipeline, id: string) => (((await p.approvals(id)).find((a) => a.decision === null)!.requested.design as { findings: Array<{ id: string; resolution?: unknown }> }).findings);
  beforeEach(async () => {
    learned.length = 0;
    truths.length = 0;
    await Promise.all(made.splice(0).map((p) => p.shutdown()));
  });

  it("waives one finding with a reason: marked on the gate, logged by id and kind, kept as truth, and its classification labelled nit", async () => {
    const p = make();
    const id = await atGate(p);
    await p.waiveDesignFinding(id, "D1", { kind: "not_a_difference", reason: "anti-aliasing, same token" });
    expect((await openFindings(p, id)).map((f) => [f.id, f.resolution ?? null])).toEqual([["D1", { status: "waived", by: "person" }], ["D2", null]]);
    const gate = (await p.approvals(id)).find((a) => a.decision === null)!;
    expect((gate.requested.design as { parity: { counts: unknown } }).parity.counts).toEqual({ blocker: 0, should_fix: 1, nit: 0, waived: 1 });
    expect((await p.events(id)).filter((e) => e.kind === "design.waived").map((e) => e.payload)).toEqual([{ id: "D1", kind: "not_a_difference", hash: expect.stringMatching(/^[0-9a-f]{8}$/) }]);
    expect(truths).toEqual([{ name: expect.stringMatching(new RegExp(`^${id}-D1\\.json$`)), body: expect.objectContaining({ taskId: id, kind: "not_a_difference", reason: "anti-aliasing, same token", parityRunId: "r1-parity", finding: expect.objectContaining({ id: "D1" }), frame: expect.objectContaining({ frame: "F1", status: "compared", capture: "/s/c.png", render: "/s/r.png", pair: "/s/p.png" }) }) }]);
    expect(learned).toEqual([expect.objectContaining({ pack: "finding_classify", recordId: "rec-1", label: { severity: { choice: "nit" } }, kind: "person", source: "design_waived", taskId: id })]);
  });

  it("a second waiver of the same finding changes nothing: no second row, truth file or label", async () => {
    const p = make();
    const id = await atGate(p);
    await p.waiveDesignFinding(id, "D1", { kind: "not_a_difference", reason: "anti-aliasing, same token" });
    await p.waiveDesignFinding(id, "D1", { kind: "accepted", reason: "changed my mind" });
    expect((await p.events(id)).filter((e) => e.kind === "design.waived")).toHaveLength(1);
    expect(truths).toHaveLength(1);
    expect(learned).toHaveLength(1);
    expect((((await p.approvals(id)).find((a) => a.decision === null)!.requested.design) as { parity: { counts: unknown } }).parity.counts).toEqual({ blocker: 0, should_fix: 1, nit: 0, waived: 1 });
  });

  it("waiving an accessibility finding moves the accessibility counts, by the severity's level, and leaves the parity counts alone", async () => {
    const p = make();
    stubs.plan("e2e", { outcome: "pass", detail: { step: "e2e", verdict: "pass", design: { ...design, a11y: { mode: "gate", counts: { blocker: 1, should_fix: 0, nit: 0, waived: 0 } }, findings: [finding("D1", "warning"), { id: "A1", path: "/checkout", line: 0, severity: "error", title: "WCAG 2.1.2", body: "b", confidence: 0.9, category: "accessibility" }] } } });
    const task = await p.createTask({ title: "Checkout", criteria: ["pay works"] });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    await p.waiveDesignFinding(task.id, "A1", { kind: "accepted", reason: "known" });
    const counts = (await p.approvals(task.id)).find((a) => a.decision === null)!.requested.design as { a11y: { counts: unknown }; parity: { counts: unknown } };
    expect(counts.a11y.counts).toEqual({ blocker: 0, should_fix: 0, nit: 0, waived: 1 });
    expect(counts.parity.counts).toEqual({ blocker: 0, should_fix: 2, nit: 0, waived: 0 });
    await p.waiveDesignFinding(task.id, "D1", { kind: "accepted", reason: "known" });
    expect((await p.approvals(task.id)).find((a) => a.decision === null)!.requested.design).toMatchObject({ parity: { counts: { blocker: 0, should_fix: 1, nit: 0, waived: 1 } }, a11y: { counts: { waived: 1 } } });
  });

  it("remembers a waiver for the card's next round: the ids a person waived come back from the machine's own rows", async () => {
    const p = make();
    const id = await atGate(p);
    expect(await p.designWaived(id)).toEqual([]);
    await p.waiveDesignFinding(id, "D1", { kind: "accepted", reason: "brand allows it" });
    await p.waiveDesignFinding(id, "D2", { kind: "not_a_difference", reason: "same token" });
    expect(await p.designWaived(id)).toEqual([{ id: "D1", hash: expect.stringMatching(/^[0-9a-f]{8}$/) }, { id: "D2", hash: expect.stringMatching(/^[0-9a-f]{8}$/) }]);
  });

  it("records a hash of the waived finding's expected and actual, normalised, so a changed difference is not covered", async () => {
    const p = make();
    const withValues = (actual: string) => ({ ...design, findings: [{ ...finding("D1"), design: { ...finding("D1").design, expected: "#1A73E8", actual } }, finding("D2")] });
    stubs.plan("e2e", { outcome: "pass", detail: { step: "e2e", verdict: "pass", design: withValues("#1B74E9") } });
    const task = await p.createTask({ title: "Checkout", criteria: ["pay works"] });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    await p.waiveDesignFinding(task.id, "D1", { kind: "accepted", reason: "ok" });
    const [row] = await p.designWaived(task.id);
    const same = waiverHash({ design: { expected: " #1a73e8", actual: "#1B74E9  " } });
    const worse = waiverHash({ design: { expected: "#1A73E8", actual: "#FF0000" } });
    expect(row).toEqual({ id: "D1", hash: same });
    expect(row!.hash).not.toBe(worse);
  });

  it("passes a waiver's reason through safe() and keeps it out of the event stream", async () => {
    const p = make();
    const id = await atGate(p);
    await p.waiveDesignFinding(id, "D2", { kind: "accepted", reason: "ask @ana about #12 <b>now</b>" });
    expect(truths[0]!.body.reason).toBe("ask @\u200bana about #\u200b12 &lt;b&gt;now&lt;/b&gt;");
    expect(JSON.stringify(await p.events(id))).not.toContain("ask @");
    expect(learned).toEqual([]);
  });

  it("writes no truth file when the repo's learning section keeps none, and still marks the waiver", async () => {
    const p = make({ kept: false });
    const id = await atGate(p);
    await p.waiveDesignFinding(id, "D1", { kind: "accepted", reason: "brand allows it" });
    expect(truths).toEqual([]);
    expect((await openFindings(p, id))[0]).toMatchObject({ id: "D1", resolution: { status: "waived" } });
  });

  it("refuses a waiver for a finding the gate does not have, and anywhere but the gate", async () => {
    const p = make();
    const id = await atGate(p);
    await expect(p.waiveDesignFinding(id, "F-nope", { kind: "accepted", reason: "fine" })).rejects.toBeInstanceOf(FindingNotFoundError);
    await new PgTaskStore(db).updateTask(id, { state: "awaiting_ship" });
    await expect(p.waiveDesignFinding(id, "D1", { kind: "accepted", reason: "fine" })).rejects.toBeInstanceOf(TransitionError);
    expect(truths).toEqual([]);
  });

  it("writes the sign-off as truth on approval: what was kept open, what was waived, what was not compared", async () => {
    const p = make();
    const id = await atGate(p);
    await p.waiveDesignFinding(id, "D1", { kind: "accepted", reason: "brand allows it" });
    truths.length = 0;
    await p.decide(id, "approved");
    expect(truths).toEqual([{ name: expect.stringMatching(new RegExp(`^${id}-[A-Za-z0-9_.-]+\\.json$`)), body: expect.objectContaining({ taskId: id, decision: "approved", note: null, kept: ["D2"], waived: ["D1"], notCompared: ["F1 1440x900-hover"], confidence: 0.9, bar: 0.75 }) }]);
  });

  it("writes no sign-off truth when the repo keeps none", async () => {
    const p = make({ kept: false });
    const id = await atGate(p);
    await p.decide(id, "approved");
    expect(truths).toEqual([]);
  });

  it("hands Build the open design findings and the note after a send-back, and writes the note as truth", async () => {
    const seen: Array<Array<{ title: string }>> = [];
    const p = make({ seen });
    const id = await atGate(p);
    await p.waiveDesignFinding(id, "D1", { kind: "accepted", reason: "brand allows it" });
    truths.length = 0;
    await p.decide(id, "sent_back", "the hover state is missing entirely");
    expect(seen.at(-1)!.map((f) => f.title)).toEqual(["Pay colour", "Design sign-off: the hover state is missing entirely"]);
    expect(truths[0]).toEqual({ name: expect.stringMatching(/\.json$/), body: expect.objectContaining({ decision: "sent_back", note: "the hover state is missing entirely", kept: ["D2"], waived: ["D1"] }) });
  });

  it("does not hand a later Build run the sign-off's note once something newer has run", async () => {
    const p = make();
    const id = await atGate(p);
    await p.decide(id, "sent_back", "the hover state is missing entirely");
    const prior = await (p as unknown as { latestVerifyingFindings(id: string): Promise<Array<{ title: string }>> }).latestVerifyingFindings(id);
    expect(prior.map((f) => f.title)).not.toContain("Design sign-off: the hover state is missing entirely");
  });
});

describe("a released source (the auto intakes make cards from released tickets)", () => {
  const gh = { kind: "github" as const, repo: "o/r", number: 7, url: "https://github.com/o/r/issues/7", authorAssociation: "OWNER" };
  const jira = { kind: "jira" as const, key: "PAY-1", url: "https://x/PAY-1", issueType: null };

  it("createTask and createTaskOnce store safetyReleased on the source and the card runs untrusted, even an owner's or a Jira one", async () => {
    const asked: unknown[] = [];
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, sourceReleased: async (s) => (asked.push(s), true) });
    const a = await p.createTask({ title: "gh", source: gh });
    const b = await p.createTask({ title: "jira", source: jira });
    const c = (await p.createTaskOnce({ title: "gh once", source: { ...gh, number: 8 } }, "k-gh")).task;
    const d = (await p.createTaskOnce({ title: "jira once", source: { ...jira, key: "PAY-2" } }, "k-jira")).task;
    for (const task of [a, b, c, d]) {
      expect((task.source as { safetyReleased?: boolean }).safetyReleased).toBe(true);
      expect(trustOf(task)).toBe("untrusted");
    }
    // The stored order is the one asked for: a retry of the same body answers the same task.
    const again = await p.createTaskOnce({ title: "gh once", source: { ...gh, number: 8 } }, "k-gh");
    expect(again).toMatchObject({ created: false, task: { id: c.id } });
    await p.shutdown();
  });

  it("a source that was not released stays as it was", async () => {
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, sourceReleased: async () => false });
    const a = await p.createTask({ title: "gh", source: gh });
    expect((a.source as { safetyReleased?: boolean }).safetyReleased).toBeUndefined();
    expect(trustOf(a)).toBe("trusted");
    expect(trustOf(await p.createTask({ title: "jira", source: jira }))).toBe("trusted");
    await p.shutdown();
  });
});

describe("a held source (the second line of the ticket safety screen)", () => {
  it("createTask and createTaskOnce refuse a source the held check names, and create nothing", async () => {
    const source = { kind: "github" as const, repo: "o/r", number: 7, url: "https://github.com/o/r/issues/7" };
    const asked: Array<unknown> = [];
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, sourceHeld: async (s) => (asked.push(s), s?.kind === "github") });
    await expect(p.createTask({ title: "Refund", source })).rejects.toBeInstanceOf(HeldSafetyError);
    await expect(p.createTaskOnce({ title: "Refund", source }, "k-1")).rejects.toBeInstanceOf(HeldSafetyError);
    expect(await db.query("select count(*)::int as n from tasks")).toEqual([{ n: 0 }]);
    expect(asked).toEqual([source, source]);
    // A card with no source, or one that the check lets through, is made as before.
    expect((await p.createTask({ title: "Plain" })).title).toBe("Plain");
    expect((await p.createTask({ title: "Jira", source: { kind: "jira", key: "PAY-1", url: "https://x", issueType: null } })).title).toBe("Jira");
    await p.shutdown();
  });
});
