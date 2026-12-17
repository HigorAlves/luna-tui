import { TestPipeline } from "@hardness/testing/pipeline";
import { previewOn } from "@hardness/testing/policies";

import { type EngineId, type TaskState } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { StubStages } from "../stages/stubs.ts";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { TransitionError } from "@hardness/domain/tasks";
import type { StageContext, StageResult, StageRunner } from "@application/shared/ports.ts";
import { PgTaskStore } from "@hardness/testing/adapters/persistence";
import { freshTestDatabase } from "@hardness/testing/database";
import { Pipeline, type BudgetAlert, TaskMovedError } from "../pipeline.ts";
import { DEFAULT_POLICY } from "@hardness/domain/projects";
import { gitPort } from "@hardness/testing/adapters/git";
import { WIND_DOWN_TIMEOUT_MS, claudeOnly, holding, until } from "./pipeline-fixture.ts";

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

const claudeOnlyPipeline = () => new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, credentials: claudeOnly });

/** A ticket in Intake (draft), ready for `pipeline.start()` to run triage. */
const newTask = () => pipeline.createTask({ title: "Login page", criteria: ["Bad password shows an error"] });

/** Starts a task and approves the one plan gate (after triage and the plan stage), which reaches the implementer. */
async function startAndApprove(id: string) {
  await pipeline.start(id);
  return pipeline.decide(id, "approved");
}

const stagesRun = async (id: string): Promise<TaskState[]> =>
  (await pipeline.stageRuns(id)).map((run) => run.stage);

describe("restart recovery", () => {
  it("re-arms the resume timer of a task paused on a usage limit", async () => {
    pipeline = claudeOnlyPipeline();
    vi.useFakeTimers();
    try {
      const inOneHour = Math.floor(Date.now() / 1000) + 3600;
      stubs.plan("implementing", { outcome: "pass", rateLimited: true, detail: { resetsAt: String(inOneHour) } });
      const task = await newTask();
      expect((await startAndApprove(task.id)).state).toBe("paused_rate_limit");

      // A new machine over the same database: no timers survive in memory.
      const restarted = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, credentials: claudeOnly });
      expect(restarted.hasResumeTimer(task.id)).toBe(false);
      await restarted.recover();
      expect(restarted.hasResumeTimer(task.id)).toBe(true);
    } finally {
      vi.useRealTimers();
    }
  });

  it("resumes at once a paused task whose window already reset while the machine was down", async () => {
    pipeline = claudeOnlyPipeline();
    const past = Math.floor(Date.now() / 1000) - 60;
    stubs.plan("implementing", { outcome: "pass", rateLimited: true, detail: { resetsAt: past } });
    const task = await newTask();
    expect((await startAndApprove(task.id)).state).toBe("paused_rate_limit");

    const restarted = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, credentials: claudeOnly });
    await restarted.recover();
    // inline: the resumed implementing run (now a plain pass) drives on to the ship gate.
    expect((await restarted.get(task.id)).state).toBe("awaiting_ship");
  });

  it("escalates a task whose stage loop crashed, with the error as the reason, instead of leaving it running", async () => {
    const task = await newTask();
    // Fail the stage_done transition inside the loop (not the start dispatch): the shape of
    // a DB hiccup while a stage was running.
    const target = pipeline as unknown as { apply: (...a: unknown[]) => Promise<unknown> };
    const original = target.apply.bind(pipeline);
    let tripped = false;
    vi.spyOn(target, "apply").mockImplementation(async (...args: unknown[]) => {
      if (!tripped && (args[1] as { type: string }).type === "stage_done") {
        tripped = true;
        throw new Error("db down");
      }
      return original(...args);
    });
    await pipeline.start(task.id);
    const after = await pipeline.get(task.id);
    expect(after).toMatchObject({ state: "escalated", reason: "stage loop crashed: db down", resumeTo: "triage" });
  });
});

describe("the supervisor tick", () => {
  /** What a lost wakeup leaves behind: a task queued for a slot while no loop is finishing. */
  const parkQueued = (id: string, state: TaskState) =>
    db.query("update tasks set state = $2, queued = true, updated_at = now() - interval '5 minutes' where id = $1", [id, state]);

  it("fills a free slot the queue was waiting on", async () => {
    const task = await pipeline.createTask({ title: "Login page" });
    await parkQueued(task.id, "triage");
    await pipeline.tick();
    expect(await pipeline.get(task.id)).toMatchObject({ state: "awaiting_approval", queued: false });
  });

  it("escalates a running task no loop is driving, once it has sat there past the grace period", async () => {
    const task = await pipeline.createTask({ title: "Login page" });
    await db.query("update tasks set state = 'implementing', queued = false, updated_at = now() - interval '5 minutes' where id = $1", [task.id]);
    const fresh = await pipeline.createTask({ title: "Just transitioned" });
    await db.query("update tasks set state = 'implementing', queued = false where id = $1", [fresh.id]);

    await pipeline.tick();

    // The machine's own fault: escalated with the reason, and answered at once by the machine (one retry), not after the gate's wait.
    const events = await pipeline.events(task.id);
    expect(events.some((e) => e.kind === "transition" && e.payload.to === "escalated" && e.payload.reason === "stage loop crashed: no stage loop was driving it")).toBe(true);
    const gate = (await pipeline.approvals(task.id)).find((a) => a.kind === "escalated");
    expect(gate?.requested).toMatchObject({ fault: "harness", auto: { attempt: 1 } });
    expect(Math.abs(Date.parse(String((gate?.requested.auto as { at?: unknown }).at)) - gate!.createdAt.getTime())).toBeLessThan(1000);
    // Inside the grace period it may be a task between its transition and its slot: left alone.
    expect((await pipeline.get(fresh.id)).state).toBe("implementing");
  });

  it("leaves a task whose loop is alive untouched", async () => {
    let finish: (() => void) | undefined;
    const blocking: StageRunner = () => new Promise<StageResult>((resolve) => (finish = () => resolve({ outcome: "pass" })));
    pipeline = new TestPipeline(db, (stage) => (stage === "triage" ? blocking : stubs.runnerFor(stage)));
    const task = await newTask();
    await pipeline.start(task.id);
    await until(async () => finish !== undefined, "the stage to start");
    await db.query("update tasks set updated_at = now() - interval '5 minutes' where id = $1", [task.id]);

    await pipeline.tick();
    expect((await pipeline.get(task.id)).state).toBe("triage");

    finish?.();
    await until(async () => (await pipeline.get(task.id)).state !== "triage", "the stage to end");
  });

  it("re-arms the resume timer of a paused task that lost it", async () => {
    pipeline = claudeOnlyPipeline();
    vi.useFakeTimers();
    try {
      const inOneHour = Math.floor(Date.now() / 1000) + 3600;
      stubs.plan("implementing", { outcome: "pass", rateLimited: true, detail: { resetsAt: String(inOneHour) } });
      const task = await newTask();
      expect((await startAndApprove(task.id)).state).toBe("paused_rate_limit");

      const restarted = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, credentials: claudeOnly });
      await restarted.tick();
      expect(restarted.hasResumeTimer(task.id)).toBe(true);
    } finally {
      vi.useRealTimers();
    }
  });

  it("claims nothing while a usage window is latched, then drains the queue once it resets", async () => {
    pipeline = claudeOnlyPipeline();
    vi.useFakeTimers();
    try {
      const inOneHour = Math.floor(Date.now() / 1000) + 3600;
      stubs.plan("implementing", { outcome: "pass", rateLimited: true, detail: { resetsAt: String(inOneHour) } });
      const paused = await newTask();
      expect((await startAndApprove(paused.id)).state).toBe("paused_rate_limit");
      expect(pipeline.latchedUntil).not.toBeNull();

      // Another task asking for a slot during the window queues instead of hitting the same wall.
      const waiting = await pipeline.createTask({ title: "Second" });
      expect(await pipeline.start(waiting.id)).toMatchObject({ state: "triage", queued: true });
      await pipeline.tick();
      expect(await pipeline.get(waiting.id)).toMatchObject({ state: "triage", queued: true });

      vi.setSystemTime(Date.now() + 3600 * 1000 + 60_000);
      await pipeline.tick();
      expect(await pipeline.get(waiting.id)).toMatchObject({ state: "awaiting_approval", queued: false });
    } finally {
      vi.useRealTimers();
    }
  });
});

describe("one usage window per credential", () => {
  const everyCredential = { check: async () => ({ available: true as const }) };
  const inOneHour = () => Math.floor(Date.now() / 1000) + 3600;
  /** Triage hits the usage window of the engine named for the task, once, and of any engine it
   *  falls back to; any other run passes. */
  const limitedTriage = (limited: Map<string, EngineId>) => (stage: TaskState): StageRunner =>
    stage !== "triage"
      ? stubs.runnerFor(stage)
      : async ({ task, engine: fallback, started }) => {
          const engine = fallback ?? limited.get(task.id);
          if (!engine) return { outcome: "pass" };
          limited.delete(task.id);
          await started?.({ container: `c-${task.id.slice(0, 8)}`, inputCommit: null, engine });
          return { outcome: "fail", rateLimited: true, detail: { resetsAt: inOneHour() } };
        };
  /** Every credential but the one triage would fall back to from Codex: the latch is all there is. */
  const noClaudeFallback = { check: async (engine: EngineId) => (engine.startsWith("claude") ? { available: false as const, reason: "unset" } : { available: true as const }) };
  const until = async (check: () => Promise<boolean>) => {
    for (let i = 0; i < 400 && !(await check()); i++) await new Promise((resolve) => setTimeout(resolve, 5));
  };

  it("a Codex window holds only the tasks whose next stage runs on Codex; Claude work keeps claiming", async () => {
    const limited = new Map<string, EngineId>();
    pipeline = new TestPipeline(db, limitedTriage(limited), { inline: true, policies: previewOn, hasConfig: () => true, credentials: noClaudeFallback });
    const onCodex = await pipeline.createTask({ title: "on codex", stages: { triage: "codex:sol" } });
    limited.set(onCodex.id, "codex:sol");
    expect((await pipeline.start(onCodex.id)).state).toBe("paused_rate_limit");
    expect(pipeline.slots.latched).toEqual([{ owner: "codex", until: expect.any(String) }]);
    expect((await pipeline.events(onCodex.id)).find((e) => e.kind === "usage.latched")?.payload).toMatchObject({ owner: "codex", engine: "codex:sol" });

    // A Claude task starts at once; another Codex one waits in the queue.
    const claude = await newTask();
    expect((await pipeline.start(claude.id)).state).toBe("awaiting_approval");
    const codex = await pipeline.createTask({ title: "also codex", stages: { triage: "codex:sol" } });
    expect(await pipeline.start(codex.id)).toMatchObject({ state: "triage", queued: true });

    // The claim skips the held task and takes the Claude one queued behind it.
    pipeline.drain();
    const queuedClaude = await newTask();
    expect(await pipeline.start(queuedClaude.id)).toMatchObject({ state: "triage", queued: true });
    pipeline.resumeClaims();
    await until(async () => (await pipeline.get(queuedClaude.id)).state === "awaiting_approval");
    expect(await pipeline.get(queuedClaude.id)).toMatchObject({ state: "awaiting_approval", queued: false });
    await pipeline.tick();
    expect(await pipeline.get(codex.id)).toMatchObject({ state: "triage", queued: true });

    // Resuming the Codex task opens Codex's window again, and the queue drains.
    expect((await pipeline.windowReset(onCodex.id)).state).toBe("awaiting_approval");
    expect(pipeline.slots.latched).toEqual([]);
    await pipeline.tick();
    expect(await pipeline.get(codex.id)).toMatchObject({ state: "awaiting_approval", queued: false });
  });

  it("a Claude window does not hold a task whose next stage runs on codex:sol", async () => {
    const limited = new Map<string, EngineId>();
    // No Codex login while the Claude task runs, so it pauses rather than falling back; then there is one.
    let codexLogin = false;
    const credentials = { check: async (engine: EngineId) => (engine.startsWith("codex") && !codexLogin ? { available: false as const, reason: "unset" } : { available: true as const }) };
    // A run handed an engine by the machine (a stand-in) passes; only the first Claude run hits the window.
    const runner = (stage: TaskState): StageRunner => (stage !== "triage" ? stubs.runnerFor(stage) : async (ctx) => (ctx.engine || !limited.has(ctx.task.id) ? { outcome: "pass" } : limitedTriage(limited)(stage)(ctx)));
    pipeline = new TestPipeline(db, runner, { inline: true, policies: previewOn, hasConfig: () => true, credentials });
    const claude = await newTask();
    limited.set(claude.id, "claude:opus");
    expect((await pipeline.start(claude.id)).state).toBe("paused_rate_limit");
    expect(pipeline.slots.latched).toEqual([{ owner: "claude", until: expect.any(String) }]);
    // With no Codex login nothing can take the work over, so a Claude task waits.
    const waits = await newTask();
    expect(await pipeline.start(waits.id)).toMatchObject({ state: "triage", queued: true });
    codexLogin = true;

    const codex = await pipeline.createTask({ title: "on codex", stages: { triage: "codex:sol" } });
    expect((await pipeline.start(codex.id)).state).toBe("awaiting_approval");
    // With the login there, Codex takes a Claude task's stage over while Claude's window is held.
    const other = await newTask();
    expect(await pipeline.start(other.id)).toMatchObject({ state: "awaiting_approval", queued: false });
  });

  it("a restart keeps each credential's window, and a pick that falls back to Claude waits with Claude", async () => {
    const limited = new Map<string, EngineId>();
    pipeline = new TestPipeline(db, limitedTriage(limited), { inline: true, policies: previewOn, hasConfig: () => true, credentials: everyCredential });
    const claude = await newTask();
    limited.set(claude.id, "claude:opus");
    const codex = await pipeline.createTask({ title: "on codex", stages: { triage: "codex:sol" } });
    limited.set(codex.id, "codex:sol");
    // The Claude task hits Claude's window, falls back to Codex and hits that one too; the Codex task then waits.
    expect((await pipeline.start(claude.id)).state).toBe("paused_rate_limit");
    expect(await pipeline.start(codex.id)).toMatchObject({ state: "triage", queued: true });
    await pipeline.shutdown();

    // This machine has no Codex login: a task asking for codex:sol runs triage on claude:opus.
    const noCodex = { check: async (engine: EngineId) => (engine.startsWith("codex") ? { available: false as const, reason: "no Codex login" } : { available: true as const }) };
    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, credentials: noCodex });
    await pipeline.recover();
    expect(pipeline.slots.latched.map((latch) => latch.owner).sort()).toEqual(["claude", "codex"]);
    const fallsBack = await pipeline.createTask({ title: "asks for codex", stages: { triage: "codex:sol" } });
    expect(await pipeline.start(fallsBack.id)).toMatchObject({ state: "triage", queued: true });
    await pipeline.tick();
    expect(await pipeline.get(fallsBack.id)).toMatchObject({ state: "triage", queued: true });
  });
});

describe("fallback across engines", () => {
  const everyCredential = { check: async () => ({ available: true as const }) };
  const inOneHour = () => Math.floor(Date.now() / 1000) + 3600;
  /** Triage on the engines in `limited` hits their usage window; on any other it passes. The engine
   *  is the fallback the machine hands it, else the task's own pick, else the pack's default. */
  const triageLimitedOn = (limited: Set<EngineId>, ran: EngineId[] = []) => (stage: TaskState): StageRunner =>
    stage !== "triage"
      ? stubs.runnerFor(stage)
      : async ({ task, engine: fallback, started }) => {
          const engine = fallback ?? task.stages?.triage ?? "claude:opus";
          ran.push(engine);
          await started?.({ container: `c-${task.id.slice(0, 8)}`, inputCommit: null, engine });
          return limited.has(engine) ? { outcome: "fail", rateLimited: true, detail: { resetsAt: inOneHour() } } : { outcome: "pass", detail: { brief: "ok" } };
        };

  it("runs triage again on claude:opus when Codex hits its usage limit, and says which engine answered", async () => {
    const ran: EngineId[] = [];
    pipeline = new TestPipeline(db, triageLimitedOn(new Set(["codex:sol"]), ran), { inline: true, policies: previewOn, hasConfig: () => true, credentials: everyCredential });
    const task = await pipeline.createTask({ title: "on codex", stages: { triage: "codex:sol" } });
    expect((await pipeline.start(task.id)).state).toBe("awaiting_approval");
    expect(ran).toEqual(["codex:sol", "claude:opus"]);

    const runs = await pipeline.stageRuns(task.id);
    expect(runs.slice(0, 2).map((r) => [r.stage, r.engine, r.status, r.outcome])).toEqual([
      ["triage", "codex:sol", "paused", "rate_limited"],
      ["triage", "claude:opus", "passed", "pass"],
    ]);
    const events = await pipeline.events(task.id);
    expect(events.find((e) => e.kind === "stage.engine")).toMatchObject({ stageRunId: runs[1]!.id, payload: { stage: "triage", engine: "claude:opus", reason: "pinned codex:sol is at its usage limit; ran on claude:opus" } });
    expect(events.find((e) => e.kind === "usage.latched")?.payload).toMatchObject({ owner: "codex", engine: "codex:sol" });
    expect(events.some((e) => e.kind === "transition" && e.payload.to === "paused_rate_limit")).toBe(false);
    // Codex's window is still held for the rest of the queue.
    expect(pipeline.slots.latched).toEqual([{ owner: "codex", until: expect.any(String) }]);
  });

  it("pauses once every fallback has hit its limit too", async () => {
    const ran: EngineId[] = [];
    pipeline = new TestPipeline(db, triageLimitedOn(new Set(["codex:sol", "claude:opus"]), ran), { inline: true, policies: previewOn, hasConfig: () => true, credentials: everyCredential });
    const task = await pipeline.createTask({ title: "on codex", stages: { triage: "codex:sol" } });
    expect((await pipeline.start(task.id)).state).toBe("paused_rate_limit");
    expect(ran).toEqual(["codex:sol", "claude:opus"]);
    expect(pipeline.slots.latched.map((latch) => latch.owner).sort()).toEqual(["claude", "codex"]);
  });

  it("does not fall back to an engine whose window is already held", async () => {
    const ran: EngineId[] = [];
    // No Codex login while a Claude task hits Claude's limit, so it pauses and holds Claude's window.
    let codexLogin = false;
    const credentials = { check: async (engine: EngineId) => (engine.startsWith("codex") && !codexLogin ? { available: false as const, reason: "unset" } : { available: true as const }) };
    pipeline = new TestPipeline(db, triageLimitedOn(new Set(["claude:opus", "codex:sol"]), ran), { inline: true, policies: previewOn, hasConfig: () => true, credentials });
    const first = await newTask();
    expect((await pipeline.start(first.id)).state).toBe("paused_rate_limit");
    expect(pipeline.slots.latched.map((latch) => latch.owner)).toEqual(["claude"]);

    // A Codex task hits Codex's limit: Claude's window is held, so it pauses with no run on claude:opus.
    codexLogin = true;
    ran.length = 0;
    const second = await pipeline.createTask({ title: "on codex", stages: { triage: "codex:sol" } });
    expect((await pipeline.start(second.id)).state).toBe("paused_rate_limit");
    expect(ran).toEqual(["codex:sol"]);
  });

  it("skips a fallback whose credential this machine lacks, and pauses", async () => {
    const ran: EngineId[] = [];
    const noClaude = { check: async (engine: EngineId) => (engine.startsWith("claude") ? { available: false as const, reason: "no Claude credential" } : { available: true as const }) };
    pipeline = new TestPipeline(db, triageLimitedOn(new Set(["codex:sol"]), ran), { inline: true, policies: previewOn, hasConfig: () => true, credentials: noClaude });
    const task = await pipeline.createTask({ title: "on codex", stages: { triage: "codex:sol" } });
    expect((await pipeline.start(task.id)).state).toBe("paused_rate_limit");
    expect(ran).toEqual(["codex:sol"]);
    expect((await pipeline.events(task.id)).some((e) => e.kind === "stage.engine")).toBe(false);
  });

  it("asks about each fallback for the task's repo, so a monthly cap there holds it back and the task pauses", async () => {
    const ran: EngineId[] = [];
    const asked: Array<[EngineId, string | null | undefined]> = [];
    const capped = {
      check: async (engine: EngineId, scope?: { repo?: string | null }) => {
        asked.push([engine, scope?.repo]);
        return engine === "codex:sol" ? { available: false as const, code: "budget" as const, reason: "over its monthly budget ($5.00 of $5.00 on codex in a)" } : { available: true as const };
      },
    };
    pipeline = new TestPipeline(db, triageLimitedOn(new Set(["claude:opus"]), ran), { inline: true, policies: previewOn, hasConfig: () => true, credentials: capped });
    const task = await pipeline.createTask({ title: "a", repoPath: "/r/a" });
    expect((await pipeline.start(task.id)).state).toBe("paused_rate_limit");
    expect(ran).toEqual(["claude:opus"]);
    expect(asked).toContainEqual(["codex:sol", "/r/a"]);
  });

  it("runs a Claude-only writer again on its Codex stand-in at a Claude limit, and parks once Codex is at its limit too", async () => {
    const ran: EngineId[] = [];
    const runner = (stage: TaskState): StageRunner =>
      stage !== "implementing"
        ? stubs.runnerFor(stage)
        : async ({ task, engine: fallback, started }) => {
            const engine = fallback ?? "claude:sonnet";
            ran.push(engine);
            await started?.({ container: `c-${task.id.slice(0, 8)}`, inputCommit: null, engine });
            return { outcome: "fail", rateLimited: true, detail: { resetsAt: inOneHour() } };
          };
    pipeline = new TestPipeline(db, runner, { inline: true, policies: previewOn, hasConfig: () => true, credentials: everyCredential });
    const task = await newTask();
    expect((await startAndApprove(task.id)).state).toBe("paused_rate_limit");
    expect(ran).toEqual(["claude:sonnet", "codex:luna"]);
    expect((await pipeline.events(task.id)).find((e) => e.kind === "stage.engine")?.payload).toMatchObject({ engine: "codex:luna", reason: "fallback after claude:sonnet rate limit" });
  });

  it("does not run a stage on the other family when only its credential is missing, never at a limit", async () => {
    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, credentials: { check: async (engine: EngineId) => (engine.startsWith("codex") ? { available: false as const, reason: "no Codex login" } : { available: true as const }) } });
    stubs.plan("implementing", { outcome: "pass", rateLimited: true, detail: { resetsAt: String(inOneHour()) } });
    const task = await newTask();
    expect((await startAndApprove(task.id)).state).toBe("paused_rate_limit");
    expect((await stagesRun(task.id)).filter((stage) => stage === "implementing")).toHaveLength(1);
  });
});

describe("a latched usage window moves new runs to the other family", () => {
  const everyCredential = { check: async () => ({ available: true as const }) };
  const inOneHour = () => Math.floor(Date.now() / 1000) + 3600;
  /** Records the engine each stage run is handed (null: the runner's own pick). Triage on the first run hits Claude's window. */
  const recording = (ran: Array<[string, string, EngineId | null]>, limitFirstTriage = true) => {
    let limited = !limitFirstTriage;
    return (stage: TaskState): StageRunner => {
      const base = stubs.runnerFor(stage);
      return async (ctx) => {
        ran.push([ctx.task.title, stage, ctx.engine ?? null]);
        if (stage === "triage" && !ctx.engine && !limited) {
          limited = true;
          await ctx.started?.({ container: "c", inputCommit: null, engine: "claude:opus" });
          return { outcome: "fail", rateLimited: true, detail: { resetsAt: inOneHour() } };
        }
        return base(ctx);
      };
    };
  };
  const make = (ran: Array<[string, string, EngineId | null]>, credentials: { check: (engine: EngineId) => Promise<{ available: true } | { available: false; reason: string }> } = everyCredential) =>
    new TestPipeline(db, recording(ran), { inline: true, policies: previewOn, hasConfig: () => true, credentials });

  it("starts the next stage of the same card on the stand-in while the window is held", async () => {
    const ran: Array<[string, string, EngineId | null]> = [];
    pipeline = make(ran);
    const task = await pipeline.createTask({ title: "one" });
    await pipeline.start(task.id);
    expect(pipeline.slots.latched.map((l) => l.owner)).toEqual(["claude"]);
    const later = ran.filter(([, stage]) => stage !== "triage");
    expect(later.length).toBeGreaterThan(0);
    for (const [, , engine] of later) expect(engine?.startsWith("codex")).toBe(true);
    const events = await pipeline.events(task.id);
    expect(events.filter((e) => e.kind === "stage.engine").map((e) => e.payload.reason)).toContain("claude:sonnet is at its usage limit; ran on codex:luna");
  });

  it("starts another card's stage on the stand-in too, and queues nothing", async () => {
    const ran: Array<[string, string, EngineId | null]> = [];
    pipeline = make(ran);
    await pipeline.start((await pipeline.createTask({ title: "one" })).id);
    ran.length = 0;
    const other = await pipeline.createTask({ title: "two" });
    expect(await pipeline.start(other.id)).toMatchObject({ queued: false });
    expect(ran[0]).toEqual(["two", "triage", "codex:sol"]);
  });

  it("holds the queue when both families are at their limit, as before", async () => {
    const ran: Array<[string, string, EngineId | null]> = [];
    // Claude's window is latched by the first triage; the Codex stand-in that takes over hits its own limit too.
    const claudeLimitedFirst = recording(ran);
    pipeline = new TestPipeline(
      db,
      (stage) => {
        const inner = claudeLimitedFirst(stage);
        return async (ctx) => {
          if (!ctx.engine?.startsWith("codex")) return inner(ctx);
          await ctx.started?.({ container: "c", inputCommit: null, engine: ctx.engine });
          return { outcome: "fail", rateLimited: true, detail: { resetsAt: inOneHour() } };
        };
      },
      { inline: true, policies: previewOn, hasConfig: () => true, credentials: everyCredential },
    );
    await pipeline.start((await pipeline.createTask({ title: "one" })).id);
    expect(pipeline.slots.latched.map((latch) => latch.owner).sort()).toEqual(["claude", "codex"]);
    ran.length = 0;
    const other = await pipeline.createTask({ title: "two" });
    expect(await pipeline.start(other.id)).toMatchObject({ state: "triage", queued: true });
    expect(ran).toEqual([]);
  });

  it("holds the queue when the stand-in has no credential", async () => {
    const ran: Array<[string, string, EngineId | null]> = [];
    pipeline = make(ran, claudeOnly);
    await pipeline.start((await pipeline.createTask({ title: "one" })).id);
    ran.length = 0;
    expect(await pipeline.start((await pipeline.createTask({ title: "two" })).id)).toMatchObject({ queued: true });
  });

  it("runs the normal engine again once the window has reset", async () => {
    const ran: Array<[string, string, EngineId | null]> = [];
    pipeline = make(ran);
    const first = await pipeline.createTask({ title: "one" });
    await pipeline.start(first.id);
    (pipeline as unknown as { unlatch: (id: string) => void }).unlatch(first.id);
    expect(pipeline.slots.latched).toEqual([]);
    ran.length = 0;
    await pipeline.start((await pipeline.createTask({ title: "two" })).id);
    expect(ran[0]).toEqual(["two", "triage", null]);
  });
});

describe("budgets", () => {
  const costly = (costUsd: number): StageResult => ({ outcome: "pass", usage: { turns: 1, costUsd } });
  const backdateRuns = (taskId: string) =>
    db.query("update stage_runs set started_at = now() - interval '25 hours' where task_id = $1", [taskId]);

  it("tells the engine caps about a run with a cost, naming the engine it ran on, the task and its repo", async () => {
    const runs: Array<[EngineId, { taskId: string | null; repo: string | null }]> = [];
    const engineBudgets = { afterRun: async (engine: EngineId, run: { taskId: string | null; repo: string | null }) => void runs.push([engine, run]) };
    pipeline = new TestPipeline(db, (stage) => (stage === "triage" ? async ({ started }) => {
      await started?.({ container: "c", inputCommit: null, engine: "codex:sol" });
      return costly(0.5);
    } : stubs.runnerFor(stage)), { inline: true, hasConfig: () => true, engineBudgets });
    const task = await pipeline.createTask({ title: "a", repoPath: "/r/a", stages: { triage: "codex:sol" } });
    await pipeline.start(task.id);
    expect(runs).toEqual([["codex:sol", { taskId: task.id, repo: "/r/a" }]]);
  });

  it("escalates a task that spent past its own ceiling before its next stage runs", async () => {
    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, budget: { taskUsd: 2 } });
    stubs.plan("triage", costly(3));
    const task = await newTask();

    const held = await pipeline.start(task.id);
    expect(held).toMatchObject({ state: "escalated", reason: "budget: task spent $3.00 of $2.00", resumeTo: "test_design" });
    expect(await stagesRun(task.id)).toEqual(["triage"]);
  });

  describe("the card's ceiling: an approve grants one more, a request sets or lifts it (RFC 0014)", () => {
    const openBudgetGate = async (id: string) => (await pipeline.approvals(id)).find((a) => a.kind === "escalated" && a.decision === null);

    it("is never answered by the machine: the gate has no automatic answer", async () => {
      pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, budget: { taskUsd: 2 } });
      stubs.plan("triage", costly(3));
      const task = await newTask();
      await pipeline.start(task.id);
      const gate = await openBudgetGate(task.id);
      expect(gate?.requested.auto).toBeNull();
      expect(gate?.requested.autoOff).toMatch(/budget/);
    });

    it("grants one more ceiling's worth on an approve, records it on the card, and asks again when that is spent too", async () => {
      pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, budget: { taskUsd: 2 } });
      stubs.plan("triage", costly(3));
      stubs.plan("test_design", costly(0.5));
      const task = await newTask();
      expect(await pipeline.start(task.id)).toMatchObject({ state: "escalated", reason: "budget: task spent $3.00 of $2.00" });

      const moved = await pipeline.decide(task.id, "approved");
      // The stage that was held runs: spent $3.50 is under the $4.00 the grant makes the ceiling.
      expect(await stagesRun(task.id)).toContain("test_design");
      expect(moved.card?.ceiling?.grants).toEqual([{ at: expect.any(String), usd: 2, spentUsd: 3, by: "person" }]);
      expect((await pipeline.events(task.id)).find((e) => e.kind === "budget.granted")?.payload).toMatchObject({ usd: 2, ceilingUsd: 4, spentUsd: 3 });

    });

    it("is not unlimited: once the spend passes the raised ceiling the card asks again, with the new number", async () => {
      pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, budget: { taskUsd: 2 } });
      stubs.plan("triage", costly(3));
      stubs.plan("test_design", costly(5));
      const task = await newTask();
      await pipeline.start(task.id);
      await pipeline.decide(task.id, "approved");
      let now = await pipeline.get(task.id);
      // A gate between the stages is answered like any: the next stage is the one held.
      if (now.state !== "escalated") now = await pipeline.decide(task.id, "approved");
      expect(now).toMatchObject({ state: "escalated", reason: "budget: task spent $8.00 of $4.00" });
    });

    it("lets a card be exempt, or have a ceiling of its own, by a request", async () => {
      pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, budget: { taskUsd: 2 } });
      stubs.plan("triage", costly(3));
      const exempt = await newTask();
      await pipeline.setBudget(exempt.id, { exempt: true });
      expect(await pipeline.start(exempt.id)).toMatchObject({ state: "awaiting_approval" });
      expect((await pipeline.events(exempt.id)).find((e) => e.kind === "budget.set")?.payload).toMatchObject({ exempt: true });

      const own = await newTask();
      await pipeline.setBudget(own.id, { ceilingUsd: 1 });
      stubs.plan("triage", costly(1.5));
      expect(await pipeline.start(own.id)).toMatchObject({ state: "escalated", reason: "budget: task spent $1.50 of $1.00" });
      expect((await pipeline.get(own.id)).card?.ceiling).toEqual({ ceilingUsd: 1 });
      expect(pipeline.budgetOf(await pipeline.get(own.id))).toEqual({ ceilingUsd: 1, exempt: false, grantedUsd: 0 });
    });
  });

  it("holds the queue while the day's spend is over the ceiling, and drains it once it is not", async () => {
    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, budget: { dailyUsd: 2 } });
    stubs.plan("triage", costly(3));
    const a = await newTask();
    // a's triage spent the day's ceiling, so its plan stage is parked before it runs.
    expect(await pipeline.start(a.id)).toMatchObject({ state: "test_design", queued: true });

    const b = await newTask();
    expect(await pipeline.start(b.id)).toMatchObject({ state: "triage", queued: true });
    await pipeline.tick();
    expect(await pipeline.get(b.id)).toMatchObject({ state: "triage", queued: true });
    expect(await stagesRun(b.id)).toEqual([]);

    await backdateRuns(a.id);
    await pipeline.tick();
    expect(await pipeline.get(b.id)).toMatchObject({ state: "awaiting_approval", queued: false });
  });

  it("parks a running task between stages once the day's ceiling is reached, instead of escalating it", async () => {
    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, budget: { dailyUsd: 2 } });
    stubs.plan("triage", costly(3));
    const task = await newTask();

    expect(await pipeline.start(task.id)).toMatchObject({ state: "test_design", queued: true });
    expect(await stagesRun(task.id)).toEqual(["triage"]);
    expect((await pipeline.events(task.id)).map((e) => e.kind)).toContain("budget.held");

    await backdateRuns(task.id);
    await pipeline.tick();
    expect(await pipeline.get(task.id)).toMatchObject({ state: "awaiting_approval", queued: false });
  });
});

describe("a repo's monthly budget and the alerts", () => {
  const costly = (costUsd: number): StageResult => ({ outcome: "pass", usage: { turns: 1, costUsd } });
  const policies = (monthly: Record<string, number | null>) => ({
    for: async (repoPath: string | null) => ({ ...DEFAULT_POLICY, monthlyBudgetUsd: repoPath ? (monthly[repoPath] ?? null) : null }),
  });

  it("parks a task between stages once its repo spent its month, and the queue skips that repo", async () => {
    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, hasConfig: () => true, policies: policies({ "/r/a": 2 }) });
    stubs.plan("triage", costly(3));
    const a = await pipeline.createTask({ title: "a", repoPath: "/r/a" });
    expect(await pipeline.start(a.id)).toMatchObject({ state: "test_design", queued: true });
    const held = (await pipeline.events(a.id)).find((e) => e.kind === "budget.held");
    expect(held?.payload.reason).toBe("budget: /r/a spent $3.00 of $2.00 this month");

    // Another task of the same repo waits in the queue; one of another repo goes.
    const a2 = await pipeline.createTask({ title: "a2", repoPath: "/r/a" });
    expect(await pipeline.start(a2.id)).toMatchObject({ state: "triage", queued: true });
    const b = await pipeline.createTask({ title: "b", repoPath: "/r/b" });
    expect((await pipeline.start(b.id)).state).toBe("awaiting_approval");
    await pipeline.tick();
    expect(await pipeline.get(a.id)).toMatchObject({ state: "test_design", queued: true });
    expect(await pipeline.get(a2.id)).toMatchObject({ state: "triage", queued: true });

    // Last month's spend does not count. The month is the machine's own (its local clock, as `monthStart` reads it), not the database's:
    // in the hours when the two disagree, a date the database calls last month is still this month to the machine.
    const lastMonth = new Date(new Date().getFullYear(), new Date().getMonth(), 0, 12);
    await db.query("update stage_runs set started_at = $1", [lastMonth]);
    await pipeline.tick();
    expect(await pipeline.get(a.id)).toMatchObject({ state: "awaiting_approval", queued: false });
    expect(await pipeline.get(a2.id)).toMatchObject({ state: "awaiting_approval", queued: false });
  });

  it("raises each threshold once per scope: task, repo-month and day", async () => {
    const alerts: BudgetAlert[] = [];
    pipeline = new TestPipeline(db, stubs.runnerFor, {
      inline: true, hasConfig: () => true,
      budget: { taskUsd: 10, dailyUsd: 100 },
      policies: policies({ "/r/a": 10 }),
      onAlert: (alert) => alerts.push(alert),
    });
    stubs.plan("triage", costly(8.5), costly(8.5));
    stubs.plan("test_design", costly(0.6));
    const a = await pipeline.createTask({ title: "a", repoPath: "/r/a" });
    // Triage spends 8.5 (80% of both ceilings), then the plan stage 0.6 (90%): one start, both lines.
    await pipeline.start(a.id);
    expect(alerts).toEqual([
      { scope: "task", taskId: a.id, repo: "/r/a", pct: 80, spentUsd: 8.5, limitUsd: 10 },
      { scope: "repo", taskId: a.id, repo: "/r/a", pct: 80, spentUsd: 8.5, limitUsd: 10 },
      { scope: "task", taskId: a.id, repo: "/r/a", pct: 90, spentUsd: 9.1, limitUsd: 10 },
      { scope: "repo", taskId: a.id, repo: "/r/a", pct: 90, spentUsd: 9.1, limitUsd: 10 },
    ]);
    const a2 = await pipeline.createTask({ title: "a2", repoPath: "/r/a" });
    expect(alerts).toHaveLength(4);
    await pipeline.start(a2.id);
    expect(alerts.slice(4)).toEqual([
      { scope: "task", taskId: a2.id, repo: "/r/a", pct: 80, spentUsd: 8.5, limitUsd: 10 },
      { scope: "repo", taskId: a2.id, repo: "/r/a", pct: 100, spentUsd: 17.6, limitUsd: 10 },
    ]);
    // The day's ceiling, far away, never fires; a repeat run past a line already raised stays quiet.
    expect(alerts.some((a) => a.scope === "day")).toBe(false);
  });
});

describe("aborting a running stage", () => {
  it("returns once the stage loop has wound down, so a retry or a delete never races the dying container", async () => {
    // A stage that, told to stop, takes a moment to die and clean up, the way a container does.
    let released = false;
    const slowToDie: StageRunner = ({ signal }) =>
      new Promise<StageResult>((resolve) =>
        signal.addEventListener(
          "abort",
          () =>
            setTimeout(() => {
              released = true;
              resolve({ outcome: "fail" });
            }, 30),
          { once: true },
        ),
      );
    let reached = 0;
    const runnerFor = (stage: TaskState) =>
      stage === "triage"
        ? (context: Parameters<StageRunner>[0]) => {
            reached++;
            return slowToDie(context);
          }
        : stubs.runnerFor(stage);
    pipeline = new TestPipeline(db, runnerFor);
    const a = await newTask();
    await pipeline.start(a.id);
    await until(async () => reached >= 1, "the stage to start");

    const aborted = await pipeline.abort(a.id);

    expect(aborted).toMatchObject({ state: "escalated", reason: "aborted" });
    expect(released).toBe(true);
    expect((await pipeline.stageRuns(a.id)).at(-1)).toMatchObject({ stage: "triage", status: "aborted" });
  });
});

describe("archiving a running stage", () => {
  it("stops the stage and waits for its container to let go before the close step removes the worktree", async () => {
    let released = false;
    const slowToDie: StageRunner = ({ signal }) =>
      new Promise<StageResult>((resolve) =>
        signal.addEventListener(
          "abort",
          () =>
            setTimeout(() => {
              released = true;
              resolve({ outcome: "fail" });
            }, 30),
          { once: true },
        ),
      );
    let reached = 0;
    const runnerFor = (stage: TaskState) =>
      stage === "triage"
        ? (context: Parameters<StageRunner>[0]) => {
            reached++;
            return slowToDie(context);
          }
        : stubs.runnerFor(stage);
    /** Whether the container had let go each time the close step removed a worktree. */
    const removals: boolean[] = [];
    const exec = async (command: string, args: string[]) => {
      if (command === "git" && args.includes("worktree")) removals.push(released);
      return { code: 0, stdout: "", stderr: "" };
    };
    pipeline = new TestPipeline(db, runnerFor, { closeDeps: { git: gitPort, exec, worktreeRemove: true } });
    const a = await newTask();
    await pipeline.start(a.id);
    await until(async () => reached >= 1, "the stage to start");
    await db.query('update tasks set repo_path = $1, worktree_path = $2 where id = $3', ["/r/a", "/r/a/.orc/wt", a.id]);

    const archived = await pipeline.archive(a.id, "rejected");

    expect(archived).toMatchObject({ state: "archived", archiveReason: "rejected", worktreePath: null });
    expect(released).toBe(true);
    expect(removals).toEqual([true]);
    expect((await pipeline.stageRuns(a.id)).at(-1)).toMatchObject({ stage: "triage", status: "aborted" });
  });

  it("archives only from the states the caller names, checked under the row lock", async () => {
    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
    const a = await newTask();
    await expect(pipeline.archive(a.id, "sla_expired", { onlyFrom: new Set<TaskState>(["awaiting_answers"]) })).rejects.toThrow(TaskMovedError);
    expect((await pipeline.get(a.id)).state).toBe("draft");
    const archived = await pipeline.archive(a.id, "sla_expired", { onlyFrom: new Set<TaskState>(["draft"]) });
    expect(archived).toMatchObject({ state: "archived", archiveReason: "sla_expired" });
  });
});

describe("fair claims", () => {
  const runnerFor = (stage: TaskState) => (stage === "triage" ? holding : stubs.runnerFor(stage));
  /** A ticket in Intake, one `start` away from running. */
  const create = (repoPath: string) => pipeline.createTask({ title: `t ${repoPath}`, criteria: ["c"], repoPath });

  it("claims in the order tasks joined the queue, even when a queued ticket was edited meanwhile", async () => {
    pipeline = new TestPipeline(db, runnerFor, { hasConfig: () => true, policies: previewOn, maxConcurrentTasks: 1 });
    const a = await create("/r/a");
    await pipeline.start(a.id);
    const b = await create("/r/a");
    const c = await create("/r/a");
    expect((await pipeline.start(b.id)).queued).toBe(true);
    expect((await pipeline.start(c.id)).queued).toBe(true);
    // Editing b touches updated_at, which used to send it to the back of the queue.
    await pipeline.update(b.id, { description: "clarified" });

    await pipeline.abort(a.id);
    await until(async () => !(await pipeline.get(b.id)).queued, "b to be claimed");
    // b holds the one slot, so c stays queued.
    expect((await pipeline.get(c.id)).queued).toBe(true);
  });

  it("gives a free slot to the repo with the fewest running tasks, not the oldest ticket", async () => {
    pipeline = new TestPipeline(db, runnerFor, { hasConfig: () => true, policies: previewOn, maxConcurrentTasks: 2 });
    const a1 = await create("/r/a");
    const b0 = await create("/r/b");
    await pipeline.start(a1.id);
    await pipeline.start(b0.id);
    const a2 = await create("/r/a");
    const b1 = await create("/r/b");
    expect((await pipeline.start(a2.id)).queued).toBe(true);
    expect((await pipeline.start(b1.id)).queued).toBe(true);

    await pipeline.abort(b0.id);
    // a1 still runs for repo a, so repo b's b1 goes first although a2 queued earlier.
    await until(async () => !(await pipeline.get(b1.id)).queued, "b1 to be claimed");
    expect((await pipeline.get(a2.id)).queued).toBe(true);
  });

  it("holds a repo at its cap in the queue while slots stay free for the others", async () => {
    pipeline = new TestPipeline(db, runnerFor, { hasConfig: () => true, policies: previewOn, maxConcurrentTasks: 3, maxPerRepo: 1 });
    const a1 = await create("/r/a");
    await pipeline.start(a1.id);
    const a2 = await create("/r/a");
    expect((await pipeline.start(a2.id)).queued).toBe(true);
    const b1 = await create("/r/b");
    expect((await pipeline.start(b1.id)).queued).toBe(false);
    // A fill pass, finished, with a slot free: a2 still waits for its repo.
    await pipeline.tick();
    expect((await pipeline.get(a2.id)).queued).toBe(true);
  });
});

describe("per-stage caps", () => {
  it("holds a stage at its cap in the queue while another stage still takes the free slots", async () => {
    const runnerFor = (stage: TaskState) => (stage === "triage" || stage === "implementing" ? holding : stubs.runnerFor(stage));
    pipeline = new TestPipeline(db, runnerFor, { hasConfig: () => true, policies: previewOn, maxConcurrentTasks: 4, maxPerStage: { triage: 1 } });
    const a = await newTask();
    await pipeline.start(a.id);
    const b = await newTask();
    expect(await pipeline.start(b.id)).toMatchObject({ state: "triage", queued: true });
    await pipeline.tick();
    expect(await pipeline.get(b.id)).toMatchObject({ state: "triage", queued: true });

    // Another stage is not held by triage's cap: c reaches implementing (and holds there) with its own slot.
    await db.query("update tasks set state = 'implementing', queued = true, queued_at = now() where id = $1", [(await newTask()).id]);
    await pipeline.tick();
    expect((await pipeline.list()).filter((t) => t.state === "implementing" && !t.queued)).toHaveLength(1);
    expect(await pipeline.get(b.id)).toMatchObject({ state: "triage", queued: true });

    // Triage's slot frees: b goes.
    await pipeline.abort(a.id);
    await until(async () => !(await pipeline.get(b.id)).queued, "b to be claimed");
    expect(await pipeline.get(b.id)).toMatchObject({ state: "triage", queued: false });
    await pipeline.shutdown();
  }, WIND_DOWN_TIMEOUT_MS);

  it("parks a task between stages when its next stage is at cap, and the supervisor picks it up later", async () => {
    // The first test_design holds its slot until aborted; later ones pass.
    let held = 0;
    const holdOnce: StageRunner = (context) => (held++ === 0 ? holding(context) : Promise.resolve({ outcome: "pass" }));
    const runnerFor = (stage: TaskState) => (stage === "test_design" ? holdOnce : stubs.runnerFor(stage));
    pipeline = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, maxConcurrentTasks: 4, maxPerStage: { test_design: 1 } });
    const b = await newTask();
    // a is parked at test_design, and takes its one slot (and holds).
    const a = await newTask();
    await db.query("update tasks set state = 'test_design', queued = true, queued_at = now() where id = $1", [a.id]);
    const ticked = pipeline.tick();
    await until(async () => held === 1, "a to hold test_design");
    // b's triage passes; its plan stage is parked before test_design, whose slot is a's.
    expect(await pipeline.start(b.id)).toMatchObject({ state: "test_design", queued: true });
    expect((await pipeline.events(b.id)).map((e) => e.kind)).toContain("stage.held");
    await pipeline.abort(a.id);
    await ticked;
    await pipeline.tick();
    expect(await pipeline.get(b.id)).toMatchObject({ state: "awaiting_approval", queued: false });
  }, WIND_DOWN_TIMEOUT_MS);

  it("lets a repo's PIPELINE.md cap its own concurrency below the machine's", async () => {
    const runnerFor = (stage: TaskState) => (stage === "triage" ? holding : stubs.runnerFor(stage));
    const policies = { for: async (repoPath: string | null) => ({ ...DEFAULT_POLICY, maxConcurrent: repoPath === "/r/a" ? 1 : null }) };
    pipeline = new TestPipeline(db, runnerFor, { hasConfig: () => true, maxConcurrentTasks: 4, policies });
    const a1 = await pipeline.createTask({ title: "a1", repoPath: "/r/a" });
    await pipeline.start(a1.id);
    const a2 = await pipeline.createTask({ title: "a2", repoPath: "/r/a" });
    expect((await pipeline.start(a2.id)).queued).toBe(true);
    const b1 = await pipeline.createTask({ title: "b1", repoPath: "/r/b" });
    expect((await pipeline.start(b1.id)).queued).toBe(false);
    await pipeline.tick();
    expect((await pipeline.get(a2.id)).queued).toBe(true);
    await pipeline.shutdown();
  });
});

describe("ci_watch outside the pool", () => {
  /** A ci_watch that polls until told the checks are green. */
  let green: (() => void) | undefined;
  const polling: StageRunner = () => new Promise<StageResult>((resolve) => { green = () => resolve({ outcome: "pass" }); });
  beforeEach(() => {
    green = undefined;
  });

  it("gives the slot back while polling, and takes one again (or queues) for the stage after", async () => {
    const runnerFor = (stage: TaskState) => (stage === "ci_watch" ? polling : stage === "triage" ? holding : stubs.runnerFor(stage));
    pipeline = new TestPipeline(db, runnerFor, { hasConfig: () => true, policies: previewOn, maxConcurrentTasks: 1 });
    const a = await newTask();
    await db.query("update tasks set state = 'ci_watch', queued = true, queued_at = now() where id = $1", [a.id]);
    await pipeline.tick();
    await until(async () => green !== undefined, "a to be polling");
    expect(await pipeline.get(a.id)).toMatchObject({ state: "ci_watch", queued: false });
    expect(pipeline.slots).toMatchObject({ max: 1, active: 0 });

    // The one slot is free for b while a polls.
    const b = await newTask();
    expect(await pipeline.start(b.id)).toMatchObject({ state: "triage", queued: false });
    expect(pipeline.slots.active).toBe(1);

    // CI goes green: a's next stage needs a slot, b holds it, so a waits in the queue.
    green!();
    await until(async () => (await pipeline.events(a.id)).some((e) => e.kind === "slot.waited"), "a to wait for a slot");
    expect(await pipeline.get(a.id)).toMatchObject({ state: "evidence", queued: true });
    await pipeline.abort(b.id);
    await until(async () => (await pipeline.get(a.id)).state === "awaiting_ship", "a to reach the ship gate");
    expect(await pipeline.get(a.id)).toMatchObject({ state: "awaiting_ship", queued: false });
    await pipeline.shutdown();
  }, WIND_DOWN_TIMEOUT_MS);
});

describe("shipping outside the pool", () => {
  it("gives the slot back while the monitor waits for a merge, so another task can start", async () => {
    let merged: (() => void) | undefined;
    const waiting: StageRunner = () => new Promise<StageResult>((resolve) => { merged = () => resolve({ outcome: "pass" }); });
    const runnerFor = (stage: TaskState) => (stage === "shipping" ? waiting : stage === "triage" ? holding : stubs.runnerFor(stage));
    pipeline = new TestPipeline(db, runnerFor, { hasConfig: () => true, policies: previewOn, maxConcurrentTasks: 1 });
    const a = await newTask();
    await db.query("update tasks set state = 'shipping', queued = true, queued_at = now() where id = $1", [a.id]);
    await pipeline.tick();
    await until(async () => merged !== undefined, "a to be waiting on the merge");
    expect(pipeline.slots).toMatchObject({ max: 1, active: 0 });
    const b = await newTask();
    expect(await pipeline.start(b.id)).toMatchObject({ state: "triage", queued: false });
    merged!();
    await until(async () => (await pipeline.get(a.id)).state === "reviewing_memory", "a to reach the retro gate");
    await pipeline.abort(b.id);
    await pipeline.shutdown();
  }, WIND_DOWN_TIMEOUT_MS);

  it("runs a shipping stage again after a restart instead of escalating it, and likewise ci_watch", async () => {
    for (const stage of ["shipping", "ci_watch"] as const) {
      const task = await newTask();
      await db.query("update tasks set state = $2, queued = false, updated_at = now() - interval '5 minutes' where id = $1", [task.id, stage]);
      await db.query(`insert into stage_runs (task_id, stage, attempt, status, started_at) values ($1, $2, 1, 'running', now() - interval '5 minutes')`, [task.id, stage]);
      const restarted = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
      expect(await restarted.recover()).toBe(0);
      const runs = (await restarted.stageRuns(task.id)).filter((r) => r.stage === stage);
      expect(runs).toMatchObject([{ attempt: 1, status: "aborted" }, { attempt: 2, status: "passed" }]);
      expect((await restarted.get(task.id)).state).not.toBe("escalated");
      expect((await restarted.events(task.id)).map((e) => e.kind)).toContain("stage.restarted");
    }
  });
});

describe("re-attaching to a container after a restart", () => {
  const running = (id: string, container: string) =>
    db
      .query("update tasks set state = 'implementing', queued = false, updated_at = now() - interval '5 minutes' where id = $1", [id])
      .then(() =>
        db.query(
          `insert into stage_runs (task_id, stage, attempt, status, container_id, input_commit, engine, started_at)
           values ($1, 'implementing', 1, 'running', $2, 'abc123', 'claude:sonnet', now() - interval '5 minutes')`,
          [id, container],
        ),
      );

  it("waits for a stage container still running at boot instead of killing it, and carries on from its result", async () => {
    const task = await newTask();
    await running(task.id, "hardness-c1");
    let resumed: StageContext["resume"];
    const runnerFor = (stage: TaskState): StageRunner =>
      stage === "implementing"
        ? async (context) => {
            resumed = context.resume;
            return { outcome: "pass", run: { containerId: context.resume?.container } };
          }
        : stubs.runnerFor(stage);
    const restarted = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, containerRunning: async (name) => name === "hardness-c1" });
    expect(await restarted.recover()).toBe(0);
    // The engine it started on comes along, so the stage carries on with the same one.
    expect(resumed).toEqual({ container: "hardness-c1", inputCommit: "abc123", engine: "claude:sonnet" });
    expect((await restarted.get(task.id)).state).toBe("awaiting_ship");
    const runs = await restarted.stageRuns(task.id);
    expect(runs.filter((r) => r.stage === "implementing")).toMatchObject([{ attempt: 1, status: "passed", containerId: "hardness-c1" }]);
    expect((await restarted.events(task.id)).map((e) => e.kind)).toContain("stage.reattached");
  });

  it("sweeps the leftover run secrets before it re-attaches, keeping the run whose container is still running", async () => {
    const live = await newTask();
    const gone = await newTask();
    await running(live.id, "hardness-c1");
    await running(gone.id, "hardness-c2");
    const events: string[] = [];
    let kept: ReadonlySet<string> | undefined;
    const runnerFor = (stage: TaskState): StageRunner =>
      stage === "implementing"
        ? async (context) => {
            events.push("run");
            return { outcome: "pass", run: { containerId: context.resume?.container } };
          }
        : stubs.runnerFor(stage);
    const restarted = new TestPipeline(db, runnerFor, {
      inline: true,
      policies: previewOn,
      hasConfig: () => true,
      containerRunning: async (name) => name === "hardness-c1",
      removeContainer: async () => {},
      sweepRunSecrets: async (keep) => {
        events.push("sweep");
        kept = keep;
      },
    });
    await restarted.recover();
    const liveRun = (await restarted.stageRuns(live.id)).find((r) => r.containerId === "hardness-c1")!;
    const goneRun = (await restarted.stageRuns(gone.id)).find((r) => r.containerId === "hardness-c2")!;
    expect(events[0]).toBe("sweep");
    expect(events.filter((e) => e === "sweep")).toHaveLength(1);
    expect([...kept!]).toEqual([liveRun.id]);
    expect(kept!.has(goneRun.id)).toBe(false);
  });

  it("goes on with recovery when the sweep throws", async () => {
    const task = await newTask();
    await running(task.id, "hardness-c1");
    const restarted = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, containerRunning: async () => false, removeContainer: async () => {}, sweepRunSecrets: async () => { throw new Error("EACCES"); } });
    for (const attempt of [1, 2]) await restarted.record(task.id, "stage.retry", { stage: "implementing", attempt, of: 2 });
    expect(await restarted.recover()).toBe(1);
  });

  it("records a council sub-run's container as an event of its stage run", async () => {
    const task = await newTask();
    const runnerFor = (stage: TaskState): StageRunner =>
      stage === "triage"
        ? async (context) => {
            await context.subStarted?.({ container: "hardness-abcd1234-council-security-1" });
            return { outcome: "pass" };
          }
        : stubs.runnerFor(stage);
    pipeline = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
    await pipeline.start(task.id);
    const [run] = await pipeline.stageRuns(task.id);
    const row = (await pipeline.events(task.id)).find((e) => e.kind === "stage.sub_container");
    expect(row).toMatchObject({ stageRunId: run!.id, payload: { container: "hardness-abcd1234-council-security-1" } });
  });

  const subContainer = (taskId: string, container: string) =>
    db.query(`insert into events (task_id, stage_run_id, kind, payload) select $1, id, 'stage.sub_container', $2::jsonb from stage_runs where task_id = $1 and status = 'running'`, [taskId, JSON.stringify({ container })]);

  it("removes the council containers and proxies a stage left running, whether it re-attaches to the stage or escalates it", async () => {
    const live = await newTask();
    const gone = await newTask();
    await running(live.id, "hardness-c1");
    await running(gone.id, "hardness-c2");
    await subContainer(live.id, "hardness-sub-live");
    await subContainer(gone.id, "hardness-sub-gone");
    const removed: string[] = [];
    const networks: string[] = [];
    const restarted = new TestPipeline(db, stubs.runnerFor, {
      inline: true,
      policies: previewOn,
      hasConfig: () => true,
      containerRunning: async (name) => name === "hardness-c1",
      removeContainer: async (name) => void removed.push(name),
      removeRunNetwork: async (name) => void networks.push(name),
    });
    await restarted.recover();
    // The re-attached stage's own container stays; the dead one's goes with its proxy, and both stages' sub-runs.
    expect(removed.sort()).toEqual(["hardness-c2", "hardness-sub-gone", "hardness-sub-live"]);
    expect(networks.sort()).toEqual(["hardness-c2", "hardness-sub-gone", "hardness-sub-live"]);
  });

  it("removes only names the machine itself gave a container, never one a stage container wrote into its events", async () => {
    const task = await newTask();
    await running(task.id, "hardness-c1");
    await subContainer(task.id, "postgres-prod");
    await subContainer(task.id, "hardness-ok");
    const removed: string[] = [];
    const restarted = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, containerRunning: async () => false, removeContainer: async (name) => void removed.push(name), removeRunNetwork: async () => {} });
    await restarted.recover();
    expect(removed.sort()).toEqual(["hardness-c1", "hardness-ok"]);
  });

  it("still escalates when the container is gone and the stage was already run again twice after restarts", async () => {
    const task = await newTask();
    await running(task.id, "hardness-c1");
    const restarted = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, containerRunning: async () => false, removeContainer: async () => {} });
    for (const attempt of [1, 2]) await restarted.record(task.id, "stage.retry", { stage: "implementing", attempt, of: 2, line: "ran the stage again after the machine restarted" });
    expect(await restarted.recover()).toBe(1);
    expect(await restarted.get(task.id)).toMatchObject({ state: "escalated", resumeTo: "implementing" });
    expect((await restarted.stageRuns(task.id))[0]).toMatchObject({ status: "aborted" });
  });

  it("records the container and the input commit when a stage starts, so a restart can find them", async () => {
    const task = await newTask();
    const runnerFor = (stage: TaskState): StageRunner =>
      stage === "triage"
        ? async (context) => {
            await context.started?.({ container: "hardness-t1", inputCommit: "def456" });
            return { outcome: "pass" };
          }
        : stubs.runnerFor(stage);
    pipeline = new TestPipeline(db, runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
    await pipeline.start(task.id);
    expect((await pipeline.stageRuns(task.id))[0]).toMatchObject({ containerId: "hardness-t1", inputCommit: "def456", status: "passed" });
  });
});

describe("restart policy", () => {
  let reached = 0;
  const counting: StageRunner = (context) => {
    reached++;
    return holding(context);
  };
  const runnerFor = (stage: TaskState) => (stage === "triage" ? counting : stubs.runnerFor(stage));

  it("parks running tasks in the queue on shutdown, so a restart resumes them with no approval", async () => {
    reached = 0;
    pipeline = new TestPipeline(db, runnerFor, { hasConfig: () => true, policies: previewOn, maxConcurrentTasks: 1 });
    const a = await newTask();
    const b = await newTask();
    await pipeline.start(a.id);
    await until(async () => reached >= 1, "the stage to start");
    expect(await pipeline.start(b.id)).toMatchObject({ state: "triage", queued: true });

    await pipeline.shutdown();

    expect(await pipeline.get(a.id)).toMatchObject({ state: "triage", queued: true, reason: null });
    expect((await pipeline.stageRuns(a.id)).at(-1)).toMatchObject({ stage: "triage", status: "aborted" });
    expect((await pipeline.events(a.id)).map((e) => e.kind)).toContain("task.parked");
    // The slot a freed must not be filled while shutting down.
    expect(await pipeline.get(b.id)).toMatchObject({ state: "triage", queued: true });
    expect(await stagesRun(b.id)).toEqual([]);

    const restarted = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
    expect(await restarted.recover()).toBe(0);
    expect((await restarted.get(a.id)).state).toBe("awaiting_approval");
    expect((await restarted.get(b.id)).state).toBe("awaiting_approval");
  }, WIND_DOWN_TIMEOUT_MS);

  it("starts nothing from a fill pass already under way when shutdown begins", async () => {
    reached = 0;
    // The pass stops on its repo-policy lookup until let go, so shutdown begins while it is in flight.
    let inFlight = 0;
    let letGo = () => {};
    const gate = new Promise<void>((resolve) => (letGo = resolve));
    const policies = { for: async () => (inFlight++, await gate, DEFAULT_POLICY) };
    pipeline = new TestPipeline(db, runnerFor, { hasConfig: () => true, maxConcurrentTasks: 1, policies });
    const a = await newTask();
    await pipeline.start(a.id);
    await until(async () => reached >= 1, "the stage to start");
    const b = await pipeline.createTask({ title: "b", repoPath: "/r/b" });
    expect(await pipeline.start(b.id)).toMatchObject({ state: "triage", queued: true });
    pipeline.setSlots(2);
    await until(async () => inFlight >= 1, "the fill pass to start");

    const stopped = pipeline.shutdown();
    letGo();
    await stopped;

    // The pass's claim lands after shutdown parked a: neither a nor b may start a stage.
    expect(pipeline.slots.active).toBe(0);
    expect(await pipeline.get(a.id)).toMatchObject({ state: "triage", queued: true });
    expect(await pipeline.get(b.id)).toMatchObject({ state: "triage", queued: true });
    expect(await stagesRun(b.id)).toEqual([]);
    expect(reached).toBe(1);
  });

  it("drives each parked Ship watch once after a restart: a watch's fill pass never claims a card recover() already started", async () => {
    const started = new Map<string, number>();
    const watching: StageRunner = (context) => {
      started.set(context.task.id, (started.get(context.task.id) ?? 0) + 1);
      return holding(context);
    };
    pipeline = new TestPipeline(db, (stage) => (stage === "awaiting_ship" ? watching : stubs.runnerFor(stage)), { hasConfig: () => true, policies: previewOn });
    const store = new PgTaskStore(db);
    const ids: string[] = [];
    for (let i = 0; i < 4; i++) {
      const task = await newTask();
      await store.updateTask(task.id, { state: "awaiting_ship", queued: true, queuedAt: new Date() });
      ids.push(task.id);
    }

    await pipeline.recover();
    await until(async () => started.size >= ids.length, "every parked watch to start");
    await new Promise((resolve) => setTimeout(resolve, 50));

    expect(ids.map((id) => started.get(id))).toEqual([1, 1, 1, 1]);
    await pipeline.shutdown();
  }, WIND_DOWN_TIMEOUT_MS);

  it("escalates them instead under the escalate policy, as before", async () => {
    reached = 0;
    pipeline = new TestPipeline(db, runnerFor, { hasConfig: () => true, policies: previewOn, restartPolicy: "escalate" });
    const a = await newTask();
    await pipeline.start(a.id);
    await until(async () => reached >= 1, "the stage to start");

    await pipeline.shutdown();
    expect(await pipeline.get(a.id)).toMatchObject({ state: "escalated", reason: "aborted", resumeTo: "triage", queued: false });
  });
});

describe("a card's kept sandbox", () => {
  it("is released when the card's next stage starts, so the extra folders of an escalation do not outlive the resume", async () => {
    const released: string[] = [];
    pipeline = new TestPipeline(db, stubs.runnerFor, { hasConfig: () => true, policies: previewOn, releaseKept: async (id: string) => void released.push(id) });
    const card = await newTask();
    await pipeline.start(card.id);
    await until(async () => released.length > 0, "the release");
    expect(released[0]).toBe(card.id);
  });
});

describe("drain and slots", () => {
  let reached = 0;
  const runnerFor = (stage: TaskState) =>
    stage === "triage"
      ? (context: Parameters<StageRunner>[0]) => {
          reached++;
          return holding(context);
        }
      : stubs.runnerFor(stage);

  it("draining takes no new work while running stages finish; resume picks the queue back up", async () => {
    reached = 0;
    pipeline = new TestPipeline(db, runnerFor, { hasConfig: () => true, policies: previewOn, maxConcurrentTasks: 2 });
    const a = await newTask();
    await pipeline.start(a.id);
    await until(async () => reached >= 1, "the stage to start");

    expect(pipeline.drain()).toMatchObject({ max: 2, active: 1, draining: true });
    const b = await newTask();
    expect(await pipeline.start(b.id)).toMatchObject({ state: "triage", queued: true });
    expect((await pipeline.get(a.id)).state).toBe("triage");
    await pipeline.tick();
    expect((await pipeline.get(b.id)).queued).toBe(true);

    expect(pipeline.resumeClaims()).toMatchObject({ draining: false });
    await until(async () => reached === 2, "b to be claimed and running");
    expect((await pipeline.get(b.id)).queued).toBe(false);
  });

  it("slots can be resized at run time; a smaller pool queues new work, a larger one fills", async () => {
    reached = 0;
    pipeline = new TestPipeline(db, runnerFor, { hasConfig: () => true, policies: previewOn, maxConcurrentTasks: 1 });
    const a = await newTask();
    await pipeline.start(a.id);
    await until(async () => reached >= 1, "the stage to start");
    const b = await newTask();
    expect((await pipeline.start(b.id)).queued).toBe(true);
    expect(pipeline.setSlots(2)).toMatchObject({ max: 2 });
    await until(async () => reached === 2, "b to be claimed and running");
    expect((await pipeline.get(b.id)).queued).toBe(false);
    expect(() => pipeline.setSlots(0)).toThrow(/at least 1/);
    expect(pipeline.slots).toMatchObject({ max: 2, active: 2, draining: false });
  });
});

describe("rate limits", () => {
  it("pauses on a usage limit and re-runs the same stage when the window resets", async () => {
    pipeline = claudeOnlyPipeline();
    stubs.plan("implementing", { outcome: "pass", rateLimited: true });
    const task = await newTask();

    const paused = await startAndApprove(task.id);
    expect(paused).toMatchObject({ state: "paused_rate_limit", resumeTo: "implementing" });
    expect((await pipeline.stageRuns(task.id)).at(-1)).toMatchObject({
      stage: "implementing",
      status: "paused",
    });

    const resumed = await pipeline.windowReset(task.id);
    expect(resumed.state).toBe("awaiting_ship");
  });

  it("schedules the resume from a string resetsAt, the shape older runners wrote", async () => {
    pipeline = claudeOnlyPipeline();
    vi.useFakeTimers();
    try {
      const inOneHour = Math.floor(Date.now() / 1000) + 3600;
      stubs.plan("implementing", { outcome: "pass", rateLimited: true, detail: { resetsAt: String(inOneHour) } });
      const task = await newTask();
      const paused = await startAndApprove(task.id);
      expect(paused.state).toBe("paused_rate_limit");
      expect(pipeline.hasResumeTimer(task.id)).toBe(true);
    } finally {
      vi.useRealTimers();
    }
  });

  it("can abort a paused task, which then waits for you", async () => {
    pipeline = claudeOnlyPipeline();
    stubs.plan("e2e", { outcome: "pass", rateLimited: true });
    const task = await newTask();
    await startAndApprove(task.id);

    const aborted = await pipeline.abort(task.id);
    expect(aborted).toMatchObject({ state: "escalated", resumeTo: "e2e", reason: "aborted" });
  });
});

describe("concurrency", () => {
  it("queues a task past the limit and runs it once a slot frees", async () => {
    let finishFirst: (() => void) | undefined;
    // Ends on an abort too: b still runs when the test ends, and the next beforeEach's shutdown stops it.
    const blocking: StageRunner = (context) =>
      new Promise<StageResult>((resolve) => {
        finishFirst = () => resolve({ outcome: "pass" });
        void holding(context).then(resolve);
      });
    pipeline = new TestPipeline(db, (stage) => (stage === "triage" ? blocking : stubs.runnerFor(stage)), {
      policies: previewOn,
      maxConcurrentTasks: 1,
    });

    const a = await newTask();
    const b = await newTask();

    const startedA = await pipeline.start(a.id);
    expect(startedA).toMatchObject({ state: "triage", queued: false });
    // a's stage loop runs in the background; wait until it actually reaches the stub
    // before relying on `finishFirst`, rather than assuming it is set by now.
    await until(async () => finishFirst !== undefined, "the first stage to start");

    const startedB = await pipeline.start(b.id);
    expect(startedB).toMatchObject({ state: "triage", queued: true });

    finishFirst?.();
    await until(async () => (await pipeline.get(a.id)).state === "awaiting_approval", "the first card to reach its gate");

    expect((await pipeline.get(a.id)).state).toBe("awaiting_approval");
    // b is claimed after a's loop returns, which is after a's last transition is stored,
    // so there is a short window where a is done and b is still queued: wait it out.
    await until(async () => !(await pipeline.get(b.id)).queued, "the second card to leave the queue");
    expect(await pipeline.get(b.id)).toMatchObject({ state: "triage", queued: false });
  });

  it("never lets two simultaneous starts both claim the last slot", async () => {
    // Unlike the test above (A started and confirmed running before B starts), this fires
    // both starts at once — the actual race: two schedule() calls contending for one slot,
    // not one already settled before the other begins.
    const resolvers: Array<() => void> = [];
    const blocking: StageRunner = () =>
      new Promise<StageResult>((resolve) => resolvers.push(() => resolve({ outcome: "pass" })));
    pipeline = new TestPipeline(db, (stage) => (stage === "triage" ? blocking : stubs.runnerFor(stage)), {
      policies: previewOn,
      maxConcurrentTasks: 1,
    });

    const a = await newTask();
    const b = await newTask();

    const [startedA, startedB] = await Promise.all([pipeline.start(a.id), pipeline.start(b.id)]);

    expect([startedA.queued, startedB.queued].filter(Boolean)).toHaveLength(1);
    // dispatch() returns as soon as a slot is reserved, before the stage loop actually
    // reaches the runner — wait for that so `resolvers` reflects who's really running.
    await until(async () => resolvers.length >= 1, "the first stage to start");
    expect(resolvers).toHaveLength(1);

    resolvers[0]?.();
    await until(async () => resolvers.length >= 2, "the second stage to start");
    resolvers[1]?.();

    await until(async () => (await pipeline.get(a.id)).state === "awaiting_approval" && (await pipeline.get(b.id)).state === "awaiting_approval", "both cards to reach their gate");

    expect((await pipeline.get(a.id)).state).toBe("awaiting_approval");
    expect((await pipeline.get(b.id)).state).toBe("awaiting_approval");
  });
});

describe("concurrent transitions on the same task", () => {
  it("never lets two concurrent decide() calls on the same task both succeed", async () => {
    const task = await newTask();
    await pipeline.start(task.id);
    expect((await pipeline.get(task.id)).state).toBe("awaiting_approval");

    const [a, b] = await Promise.allSettled([
      pipeline.decide(task.id, "approved"),
      pipeline.decide(task.id, "approved"),
    ]);
    const fulfilled = [a, b].filter((r) => r.status === "fulfilled");
    const rejected = [a, b].filter((r) => r.status === "rejected");
    // The row lock serializes the two transactions: whichever runs second sees the task
    // already past awaiting_approval and its transition is rejected, not silently duplicated.
    expect(fulfilled).toHaveLength(1);
    expect(rejected).toHaveLength(1);
    expect((rejected[0] as PromiseRejectedResult).reason).toBeInstanceOf(TransitionError);
  });
});
