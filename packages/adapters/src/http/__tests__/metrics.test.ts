import { TestPipeline } from "@hardness/testing/pipeline";
import type { EconomyConfig, EconomyStatus, EngineId, Metrics, TaskState } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { previewOn } from "@hardness/testing/policies";

import { type Economy, noEconomy } from "@hardness/application/economy";
import { Pipeline } from "@hardness/application/pipeline";
import type { StageResult } from "@hardness/application/shared";
import { StubStages } from "@hardness/application/pipeline";
import { freshTestDatabase } from "@hardness/testing/database";
import { createApp } from "../app.ts";
import { Bus } from "../bus.ts";
import { percentile } from "../metrics.ts";
import { EventEntity, StageRunEntity } from "@adapters/persistence/schemas.ts";
import type { StageRunRow } from "@hardness/domain/tasks";

let db: DataSource;
const stubs = new StubStages();
let pipeline: Pipeline;

const fail: StageResult = { outcome: "fail" };

beforeAll(async () => {
  db = await freshTestDatabase();
});

afterAll(async () => {
  await db.destroy();
});

beforeEach(async () => {
  await db.query("truncate tasks cascade");
  stubs.reset();
  pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, maxConcurrentTasks: 2 });
});

const app = () => createApp({ db, pipeline, bus: new Bus() });

async function getMetrics(query = ""): Promise<Metrics> {
  const response = await app().request(`/metrics${query}`);
  expect(response.status).toBe(200);
  return (await response.json()) as Metrics;
}

/** A closed task, an escalated one (verify fails 3 times), and one still in backlog. */
async function seed() {
  const closed = await pipeline.createTask({ title: "closed" });
  await pipeline.start(closed.id);
  for (let i = 0; i < 2; i++) await pipeline.decide(closed.id, "approved");

  stubs.plan("verifying", fail, fail, fail);
  const escalated = await pipeline.createTask({ title: "escalated" });
  await pipeline.start(escalated.id);
  await pipeline.decide(escalated.id, "approved");

  const backlog = await pipeline.createTask({ title: "backlog" });
  return { closed, escalated, backlog };
}

describe("percentile", () => {
  it("interpolates like percentile_cont", () => {
    expect(percentile([1, 2, 3, 4], 0.5)).toBe(2.5);
    expect(percentile([10, 20, 30, 40, 50], 0.9)).toBe(46);
    expect(percentile([7], 0.9)).toBe(7);
  });

  it("is null without data, never NaN", () => {
    expect(percentile([], 0.5)).toBeNull();
  });
});

describe("GET /metrics for a card at a state that holds a stage or a gate", () => {
  it("counts a watched card (awaiting_ship, no open approval) as running, and one with an open approval as waiting on you", async () => {
    const watched = await pipeline.createTask({ title: "watched", repoPath: "/r/a" });
    await db.query("update tasks set state = 'awaiting_ship' where id = $1", [watched.id]);
    const m = await getMetrics();
    expect(m.tasks).toMatchObject({ open: 1, waitingOnYou: 0, running: 1 });
    await db.query("insert into approvals (task_id, kind, requested) values ($1, 'awaiting_ship', '{}'::jsonb)", [watched.id]);
    const gated = await getMetrics();
    expect(gated.tasks).toMatchObject({ open: 1, waitingOnYou: 1, running: 0 });
  });
});

describe("GET /metrics", () => {
  it("is all zeros and nulls on an empty database", async () => {
    const m = await getMetrics();
    expect(m.tasks).toEqual({ created: 0, closed: 0, open: 0, waitingOnYou: 0, running: 0, queued: 0, inSession: 0 });
    expect(m.cycleTimeMs.task).toEqual({ median: null, p90: null });
    expect(m.firstPassRate).toEqual({ verifying: null, ci_watch: null, implementing: null });
    expect(m.escalations).toEqual({ rate: null, topReasons: [] });
    expect(m.cost.totalUsd).toBe(0);
    expect(m.gates).toEqual({ withinSla: null, answered: 0, waitMs: {} });
    expect(m.queue).toEqual({ depth: 0, slots: { max: 2, active: 0, draining: false, latched: [] }, utilisation: 0 });
  });

  it("carries the flow numbers from the named events: null on an empty database, a plan cycle and a build run for a task that went through", async () => {
    expect((await getMetrics()).flow).toMatchObject({ planCycleMs: { median: null, n: 0 }, buildRuns: { value: null, n: 0 }, mergesPerWeek: { n: 0 }, changeFailureRate: { value: null }, timeToRestoreMs: { value: null } });
    const task = await pipeline.createTask({ title: "flows" });
    await pipeline.start(task.id);
    for (let i = 0; i < 2; i++) await pipeline.decide(task.id, "approved");
    const { flow } = await getMetrics();
    expect(flow?.planCycleMs.n).toBe(1);
    expect(flow?.planCycleMs.median).toBeGreaterThanOrEqual(0);
    expect(flow?.buildRuns).toEqual({ value: 1, n: 1 });
  });

  it("counts the gates answered in the window, the share inside the gate SLA and the median wait per gate", async () => {
    const { closed, escalated } = await seed();
    const m = await getMetrics();
    // The closed task passed three gates (plan, ship: the retro had nothing to propose and closed it); the escalated one answered one and still waits at escalated.
    expect(m.gates.answered).toBe(3);
    expect(m.gates.withinSla).toBe(1);
    expect(Object.keys(m.gates.waitMs).sort()).toEqual(["awaiting_approval", "awaiting_ship"]);
    expect(m.gates.waitMs.awaiting_approval!.median).toBeGreaterThanOrEqual(0);
    // An answer older than the SLA counts against it: push the closed task's plan approval back in time.
    await db.query("update events set at = at - interval '3 hours' where task_id = $1 and payload->>'to' = 'awaiting_approval'", [closed.id]);
    const late = await getMetrics();
    expect(late.gates.answered).toBe(3);
    expect(late.gates.withinSla).toBeCloseTo(2 / 3);
    expect(late.gates.waitMs.awaiting_approval!.p90).toBeGreaterThan(2.5 * 3600 * 1000);
    expect(escalated.id).toBeTruthy();
  });

  it("counts tasks, cycle time, first pass, escalations and retries from a seeded pipeline", async () => {
    const { closed } = await seed();
    const m = await getMetrics();

    expect(new Date(m.until).getTime()).toBeGreaterThan(new Date(m.since).getTime());
    expect(m.tasks).toMatchObject({ created: 3, closed: 1, open: 2, waitingOnYou: 1, running: 0, queued: 0 });
    expect(m.cycleTimeMs.task.median).toBeGreaterThan(0);
    // Four verifying runs: one for the closed task, three failures for the escalated one.
    expect(m.cycleTimeMs.perStage.verifying?.runs).toBe(4);
    expect(m.cycleTimeMs.perStage.verifying?.median).toBeGreaterThanOrEqual(0);
    expect(m.firstPassRate.verifying).toBe(0.5);
    expect(m.firstPassRate.implementing).toBe(1);
    expect(m.firstPassRate.ci_watch).toBe(1);
    expect(m.escalations.rate).toBe(0.5);
    expect(m.escalations.topReasons).toContainEqual({ reason: "verify failed 3 times", count: 1 });
    expect(m.retries.byLoop).toEqual({ verify: 3, e2e: 0, ci: 0 });
    expect(m.retries.perTask.median).toBe(2);
    expect(m.cost.totalUsd).toBe(0);
    expect(m.cost.perTaskUsd).toEqual({ median: null, p90: null });
    expect(m.queue.depth).toBe(0);
    expect(closed.id).toBeTruthy();
  });

  it("sums cost from stage runs, per stage and per task", async () => {
    const { closed } = await seed();
    await db.query(
      "update stage_runs set cost_usd = 1.5 where id = (select id from stage_runs where task_id = $1 and stage = 'implementing' limit 1)",
      [closed.id],
    );
    const m = await getMetrics("?since=30d");
    expect(m.cost.totalUsd).toBe(1.5);
    expect(m.cost.byStage.implementing).toBe(1.5);
    expect(m.cost.perTaskUsd).toEqual({ median: 1.5, p90: 1.5 });
  });

  it("reports the spend ceilings and what is left of the day's", async () => {
    expect((await getMetrics()).budget).toEqual({ taskUsd: null, dailyUsd: null, spentTodayUsd: 0, remainingTodayUsd: null });

    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, maxConcurrentTasks: 2, budget: { taskUsd: 5, dailyUsd: 10 } });
    const { closed } = await seed();
    await db.query("update stage_runs set cost_usd = 1.5 where task_id = $1 and stage = 'implementing'", [closed.id]);
    await db.query("update stage_runs set cost_usd = 4, started_at = now() - interval '2 days' where task_id = $1 and stage = 'triage'", [closed.id]);
    expect((await getMetrics()).budget).toEqual({ taskUsd: 5, dailyUsd: 10, spentTodayUsd: 1.5, remainingTodayUsd: 8.5 });
  });

  it("filters by window", async () => {
    await seed();
    const future = new Date(Date.now() + 60_000).toISOString();
    const m = await getMetrics(`?since=${encodeURIComponent(future)}`);
    expect(m.tasks).toMatchObject({ created: 0, closed: 0, open: 2 });
    expect(m.escalations.rate).toBeNull();
  });

  it("accepts 7d, 30d and an ISO timestamp for since", async () => {
    const week = await getMetrics("?since=7d");
    const month = await getMetrics("?since=30d");
    const iso = await getMetrics("?since=2026-01-01T00:00:00Z");
    const span = (m: Metrics) => new Date(m.until).getTime() - new Date(m.since).getTime();
    expect(span(week)).toBeCloseTo(7 * 86_400_000, -3);
    expect(span(month)).toBeCloseTo(30 * 86_400_000, -3);
    expect(iso.since).toBe("2026-01-01T00:00:00.000Z");
  });

  it("filters by repo, and groups by repo with one slim row per checkout", async () => {
    const a = await pipeline.createTask({ title: "a", repoPath: "/r/a" });
    await pipeline.start(a.id);
    for (let i = 0; i < 2; i++) await pipeline.decide(a.id, "approved");
    stubs.plan("verifying", fail, fail, fail);
    const b = await pipeline.createTask({ title: "b", repoPath: "/r/b" });
    await pipeline.start(b.id);
    await pipeline.decide(b.id, "approved");
    await pipeline.createTask({ title: "none" });

    const onlyA = await getMetrics("?repo=/r/a");
    expect(onlyA.repo).toBe("/r/a");
    expect(onlyA.tasks).toMatchObject({ created: 1, closed: 1, open: 0 });
    expect(onlyA.escalations.rate).toBe(0);
    expect(onlyA.cycleTimeMs.perStage.verifying?.runs).toBe(1);
    const onlyB = await getMetrics("?repo=/r/b");
    expect(onlyB.tasks).toMatchObject({ created: 1, closed: 0, open: 1, waitingOnYou: 1 });
    expect(onlyB.escalations.rate).toBe(1);
    expect(onlyB.retries.byLoop.verify).toBe(3);

    const grouped = await getMetrics("?groupBy=repo");
    expect(grouped.tasks.created).toBe(3);
    expect(grouped.byRepo).toEqual([
      {
        repo: "/r/a",
        tasks: { created: 1, closed: 1, open: 0, waitingOnYou: 0, running: 0, queued: 0, inSession: 0 },
        escalationRate: 0,
        firstPassVerifying: 1,
        costUsd: 0,
      },
      {
        repo: "/r/b",
        tasks: { created: 1, closed: 0, open: 1, waitingOnYou: 1, running: 0, queued: 0, inSession: 0 },
        escalationRate: 1,
        firstPassVerifying: 0,
        costUsd: 0,
      },
      {
        repo: null,
        tasks: { created: 1, closed: 0, open: 1, waitingOnYou: 0, running: 0, queued: 0, inSession: 0 },
        escalationRate: null,
        firstPassVerifying: null,
        costUsd: 0,
      },
    ]);
    expect((await getMetrics()).byRepo).toBeUndefined();
    const refused = await app().request("/metrics?groupBy=stage");
    expect(refused.status).toBe(400);
    expect(JSON.stringify(await refused.json())).toMatch(/repo, engine, fingerprint/);
  });

  it("groups the window's stage runs by fingerprint, runs from before fingerprints last", async () => {
    const task = await pipeline.createTask({ title: "a", repoPath: "/r/a" });
    const now = Date.now();
    const at = (msAgo: number) => new Date(now - msAgo);
    const runs = db.getRepository(StageRunEntity);
    const A = "a".repeat(64);
    const B = "b".repeat(64);
    const row = (stage: string, status: string, fingerprint: string | null, engine: string, costUsd: string | null, ms: number) =>
      runs.save({ taskId: task.id, stage: stage as never, attempt: 1, status: status as never, outcome: null, costUsd, fingerprint, engine: engine as never, startedAt: at(ms + 1000), endedAt: at(1000) });
    await row("triage", "passed", A, "claude:opus", "0.5000", 2000);
    await row("verifying", "failed", A, "claude:sonnet", "0.2500", 4000);
    await row("triage", "passed", B, "codex:sol", null, 1000);
    await row("triage", "passed", null, "claude:opus", "1.0000", 3000);

    const m = await getMetrics("?groupBy=fingerprint");
    expect(m.byFingerprint).toEqual([
      { fingerprint: A, runs: 2, passRate: 0.5, costUsd: 0.75, durationMs: { median: 3000, p90: 3800 }, stages: ["triage", "verifying"], engines: ["claude:opus", "claude:sonnet"] },
      { fingerprint: B, runs: 1, passRate: 1, costUsd: 0, durationMs: { median: 1000, p90: 1000 }, stages: ["triage"], engines: ["codex:sol"] },
      { fingerprint: null, runs: 1, passRate: 1, costUsd: 1, durationMs: { median: 3000, p90: 3000 }, stages: ["triage"], engines: ["claude:opus"] },
    ]);
    expect(m.byRepo).toBeUndefined();
    expect((await getMetrics("?groupBy=fingerprint&repo=/r/b")).byFingerprint).toEqual([]);
    expect((await getMetrics()).byFingerprint).toBeUndefined();
  });

  it("groups the window's stage runs by the engine they ran on, with groupBy=engine", async () => {
    const a = await pipeline.createTask({ title: "a", repoPath: "/r/x" });
    const b = await pipeline.createTask({ title: "b", repoPath: "/r/x" });
    const c = await pipeline.createTask({ title: "c", repoPath: "/r/x" });
    const now = Date.now();
    const at = (secondsAgo: number) => new Date(now - secondsAgo * 1000);
    const run = (taskId: string, stage: string, attempt: number, engine: EngineId | null, status: StageRunRow["status"], outcome: string, turns: number | null, costUsd: string | null, startedAgo: number, seconds: number) =>
      db.getRepository(StageRunEntity).save({ taskId, stage: stage as TaskState, attempt, engine, status, outcome, turns, costUsd, startedAt: at(startedAgo), endedAt: at(startedAgo - seconds) });
    // a: Codex hit its limit, Claude answered. b: Codex passed triage, Claude failed verifying and the task escalated.
    await run(a.id, "triage", 1, "codex:sol", "paused", "rate_limited", 1, null, 900, 10);
    await run(a.id, "triage", 2, "claude:opus", "passed", "pass", 10, "1.5", 880, 120);
    await run(b.id, "triage", 1, "codex:sol", "passed", "pass", 6, null, 800, 60);
    await run(b.id, "verifying", 1, "claude:opus", "failed", "fail", 20, "2.5", 600, 300);
    await db.getRepository(EventEntity).save({ taskId: b.id, kind: "transition", payload: { from: "verifying", to: "escalated" }, at: at(200) });
    await run(c.id, "triage", 1, null, "passed", "pass", null, null, 500, 30);

    const grouped = await getMetrics("?groupBy=engine");
    expect(grouped.byRepo).toBeUndefined();
    expect(grouped.byEngine).toEqual([
      { engine: "claude:opus", stageRuns: 2, firstPassRate: 0, escalations: 1, rateLimited: 0, meanTurns: 15, meanDurationMs: 210_000, costUsd: 4 },
      { engine: "codex:sol", stageRuns: 2, firstPassRate: 1, escalations: 0, rateLimited: 1, meanTurns: 6, meanDurationMs: 60_000, costUsd: 0 },
      { engine: null, stageRuns: 1, firstPassRate: 1, escalations: 0, rateLimited: 0, meanTurns: null, meanDurationMs: 30_000, costUsd: 0 },
    ]);
    expect((await getMetrics("?groupBy=engine&repo=/r/other")).byEngine).toEqual([]);
    expect((await getMetrics()).byEngine).toBeUndefined();
  });

  it("adds a scoreboard from the stage runs, scoped by repo, with the SQL reading size from the task record", async () => {
    const a = await pipeline.createTask({ title: "a", repoPath: "/r/a" });
    const b = await pipeline.createTask({ title: "b", repoPath: "/r/b" });
    await db.query("update tasks set record = jsonb_build_object('size', 'S') where id in ($1, $2)", [a.id, b.id]);
    const now = Date.now();
    const at = (minutesAgo: number) => new Date(now - minutesAgo * 60_000);
    const run = (taskId: string, stage: string, status: string, from: number, to: number, error: string | null = null) =>
      db.getRepository(StageRunEntity).save({ taskId, stage: stage as TaskState, attempt: 1, status: status as never, outcome: null, error, startedAt: at(from), endedAt: at(to) });
    await run(a.id, "implementing", "passed", 60, 40);
    await run(a.id, "delivering", "passed", 40, 30);
    await run(b.id, "implementing", "failed", 50, 45, "scope check failed: out of bounds");
    const helper = (client: string, ok: boolean, taskId: string | null, cost: number) =>
      db.query("insert into pack_runs (pack, engine, client, ok, duration_ms, cost_usd, task_id, started_at, ended_at) values ('size_estimate', 'claude:haiku', $1, $2, 120000, $3, $4, $5, $5)", [client, ok, cost, taskId, at(55)]);
    await helper("plan", true, a.id, 0.25);
    await helper("plan", false, null, 0.5);

    const all = await getMetrics();
    expect(all.scoreboard?.timeToPr.bySize).toEqual([{ size: "S", tasks: 1, wallMinutes: { median: 30, p90: 30 }, machineMinutes: { median: 30, p90: 30 }, targetMinutes: 30, metTarget: 1, helperCalls: 1, helperCostUsd: 0.25 }]);
    expect(all.scoreboard?.helpers).toEqual([{ client: "plan", calls: 2, failed: 1, minutes: 4, costUsd: 0.75 }]);
    expect(all.scoreboard?.timeToPr.open).toBe(1);
    expect(all.scoreboard?.failures).toEqual([{ stage: "implementing", causes: [{ cause: "scope", count: 1, minutes: 5 }] }]);
    const justB = await getMetrics("?repo=/r/b");
    expect(justB.scoreboard?.timeToPr.bySize).toEqual([]);
    expect(justB.scoreboard?.passRate).toHaveLength(1);
  });

  it("bounds the scoreboard's time to PR to tasks with a run in the window, and keeps a task's whole clock", async () => {
    const old = await pipeline.createTask({ title: "old", repoPath: "/r/a" });
    const spans = await pipeline.createTask({ title: "spans", repoPath: "/r/a" });
    await db.query("update tasks set record = jsonb_build_object('size', 'M')");
    const now = Date.now();
    const at = (minutesAgo: number) => new Date(now - minutesAgo * 60_000);
    const day = 1440;
    const run = (taskId: string, stage: string, from: number, to: number) =>
      db.getRepository(StageRunEntity).save({ taskId, stage: stage as TaskState, attempt: 1, status: "passed", outcome: null, startedAt: at(from), endedAt: at(to) });
    // old: everything ended 20 days ago, outside the default 7 day window.
    await run(old.id, "implementing", 20 * day + 60, 20 * day + 30);
    await run(old.id, "delivering", 20 * day + 30, 20 * day);
    // spans: first run 8 days ago, PR opened 10 minutes ago: wall time is the whole span.
    await run(spans.id, "triage", 8 * day, 8 * day - 5);
    await run(spans.id, "implementing", 8 * day - 5, 8 * day - 65);
    await run(spans.id, "delivering", 20, 10);

    const board = (await getMetrics()).scoreboard!;
    expect(board.timeToPr.open).toBe(0);
    expect(board.timeToPr.bySize).toHaveLength(1);
    expect(board.timeToPr.bySize[0]).toMatchObject({ size: "M", tasks: 1, wallMinutes: { median: 8 * day - 10 }, machineMinutes: { median: 5 + 60 + 10 } });
  });

  it("rejects a bad since with the error shape", async () => {
    const response = await app().request("/metrics?since=bogus");
    expect(response.status).toBe(400);
    expect(await response.json()).toMatchObject({ error: "invalid_request" });
  });
});

describe("GET /metrics economy", () => {
const economyConfig = { guard: { envelope_min_samples: 3 } } as EconomyConfig;
const economyStatus = (over: Partial<EconomyStatus> = {}): EconomyStatus => ({ envelopes: {}, guard: [], cost: { exec: 0, overhead: 0, overheadShare: 0, overheadUnpriced: 0 }, ...over });

/** An economy that remembers what it was asked. */
function spy(shown: EconomyStatus = economyStatus()) {
  const calls: unknown[][] = [];
  const port: Economy = { ...noEconomy(), status: async (...args) => (calls.push(["status", ...args]), shown) };
  return { calls, port };
}
const appOf = (port: Economy, known = ["/a/shop", "/a/api"]) => createApp({ db, pipeline, bus: new Bus(), economy: { port, knownRepos: async () => known, configOf: async () => economyConfig } });

  const shown = economyStatus({
    cost: { exec: 900, overhead: 100, overheadShare: 0.1, overheadUnpriced: 2 },
    guard: [
      { action: "redirect", calls: 3, at: "t", runId: "r1", pack: "implementing" },
      { action: "stop", calls: 9, at: "t", runId: "r2", pack: "implementing" },
      { action: "gate", calls: 1, at: "t", runId: "r3", pack: "implementing" },
    ],
    facts: [
      { id: "a", family: "f", source: "free", state: "active", text: "t", confirmations: 3, contradictions: 0, exercised: 1, fired: 1 },
      { id: "b", family: "f", source: "free", state: "promoted", text: "t", confirmations: 3, contradictions: 0, exercised: 1, fired: 1 },
      { id: "c", family: "f", source: "free", state: "candidate", text: "t", confirmations: 1, contradictions: 0, exercised: 0, fired: 0 },
    ],
    tools: { triage: { mask: ["web", "agent"], proposal: [] } },
  });

  it("is the selected repository's economy", async () => {
    const res = await appOf(spy(shown).port).request("/metrics?repo=/a/shop");
    const metrics = (await res.json()) as Metrics;
    expect(metrics.economy).toEqual({ effective: { exec: 900, overhead: 100 }, overheadShare: 0.1, overheadUnpriced: 2, guard: { redirects: 1, stops: 1 }, facts: { active: 1, promoted: 1 }, masked: 2 });
  });

  it("is the sum over the known repositories when none is selected", async () => {
    const metrics = (await (await appOf(spy(shown).port).request("/metrics")).json()) as Metrics;
    expect(metrics.economy).toEqual({ effective: { exec: 1800, overhead: 200 }, overheadShare: 0.1, overheadUnpriced: 4, guard: { redirects: 2, stops: 2 }, facts: { active: 2, promoted: 2 }, masked: 4 });
  });

  it("leaves the economy out for a repository the machine does not know, and reads nothing for it", async () => {
    const { calls, port } = spy(shown);
    const configured: string[] = [];
    const app = createApp({ db, pipeline, bus: new Bus(), economy: { port, knownRepos: async () => ["/a/shop"], configOf: async (repo) => (configured.push(repo), economyConfig) } });
    const res = await app.request("/metrics?repo=/etc/somewhere");
    expect(res.status).toBe(200);
    const metrics = (await res.json()) as Metrics;
    expect(metrics.economy).toBeUndefined();
    expect(metrics.budget).toBeDefined();
    expect(calls).toEqual([]);
    expect(configured).toEqual([]);
    expect(((await (await app.request("/metrics?repo=/a/shop")).json()) as Metrics).economy).toBeDefined();
  });

  it("is absent without an economy, and for the tasks with no repository", async () => {
    const without = (await (await createApp({ db, pipeline, bus: new Bus() }).request("/metrics")).json()) as Metrics;
    expect(without.economy).toBeUndefined();
    const none = (await (await appOf(spy(shown).port).request("/metrics?repo=")).json()) as Metrics;
    expect(none.economy).toBeUndefined();
  });
});
