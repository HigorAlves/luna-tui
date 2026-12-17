// pack_runs: a `POST /runs` call's cost is the machine's spend like a stage run's, so the day's
// budget (spendSinceUsd) counts it.
import type { EngineId } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";
import { PgPackRunStore } from "../pack-run-store.ts";
import { StageRunEntity, TaskEntity } from "../../schemas.ts";
import { computeMetrics } from "../../economy/metrics-query.ts";
import { PgTaskStore } from "../../tasks/task-store.ts";
import { NO_RETRIES } from "@hardness/domain/tasks";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks, pack_runs, slack_triage_runs cascade");
});

const run = (startedAt: Date, costUsd: number | null) => ({
  pack: "chat_triage" as const, engine: "claude:haiku" as const, model: "m", client: "notch", ok: true, error: null, turns: 1, durationMs: 10, costUsd,
  startedAt: startedAt.toISOString(), endedAt: startedAt.toISOString(),
});

describe("spendSinceUsd", () => {
  it("counts the pack runs since then beside the stage runs", async () => {
    const task = await db.getRepository(TaskEntity).save({ title: "x", description: "", criteria: [], repoPath: null, branch: null, worktreePath: null, state: "triage", retries: { ...NO_RETRIES }, resumeTo: null, reason: null });
    await db.getRepository(StageRunEntity).save({ taskId: task.id, stage: "triage", attempt: 1, status: "passed", outcome: "pass", costUsd: "1.5000", startedAt: new Date() });
    const packs = new PgPackRunStore(db);
    await packs.record(run(new Date(), 0.25));
    await packs.record(run(new Date(), null));
    await packs.record(run(new Date(Date.now() - 3 * 86_400_000), 9));
    expect(await new PgTaskStore(db).spendSinceUsd(new Date(Date.now() - 86_400_000))).toBeCloseTo(1.75, 4);
  });
});

describe("engineSpendSinceUsd", () => {
  it("sums each engine's stage runs, pack runs and Slack triage runs since then; in a repo, that repo's stage runs only", async () => {
    const save = (repoPath: string | null) => db.getRepository(TaskEntity).save({ title: "x", description: "", criteria: [], repoPath, branch: null, worktreePath: null, state: "triage", retries: { ...NO_RETRIES }, resumeTo: null, reason: null });
    const inApp = await save("/r/app");
    const elsewhere = await save("/r/other");
    const stage = (taskId: string, engine: EngineId | null, costUsd: string | null, startedAt = new Date()) =>
      db.getRepository(StageRunEntity).save({ taskId, stage: "triage", attempt: 1, status: "passed", outcome: "pass", costUsd, engine, startedAt });
    await stage(inApp.id, "openai:sol", "2.0000");
    await stage(inApp.id, "openai:sol", "1.0000", new Date(Date.now() - 40 * 86_400_000));
    await stage(elsewhere.id, "openai:sol", "3.0000");
    await stage(elsewhere.id, null, "7.0000");
    await stage(elsewhere.id, "codex:sol", null);
    await new PgPackRunStore(db).record({ ...run(new Date(), 0.5), engine: "openai:sol" });
    await db.query("insert into slack_triage_runs (started_at, ended_at, engine, cost_usd) values (now(), now(), 'openai:luna', 0.25)");
    const since = new Date(Date.now() - 86_400_000);
    const store = new PgTaskStore(db);
    expect(Object.fromEntries(await store.engineSpendSinceUsd(since))).toEqual({ "openai:sol": 5.5, "openai:luna": 0.25, "codex:sol": 0 });
    expect(Object.fromEntries(await store.engineSpendSinceUsd(since, "/r/app"))).toEqual({ "openai:sol": 2 });
  });
});

describe("record", () => {
  it("stores the run record's runtime, pinned model, SDK version and fingerprint, null when the run named none", async () => {
    const packs = new PgPackRunStore(db);
    await packs.record({ ...run(new Date(), 0.1), runtime: "claude", modelId: "claude-haiku-5-5", sdkVersion: "0.3.311", fingerprint: "d".repeat(64) });
    await packs.record(run(new Date(), null));
    const rows = await db.query(`select runtime, model_id, sdk_version, fingerprint from pack_runs order by cost_usd nulls last`);
    expect(rows).toEqual([
      { runtime: "claude", model_id: "claude-haiku-5-5", sdk_version: "0.3.311", fingerprint: "d".repeat(64) },
      { runtime: null, model_id: null, sdk_version: null, fingerprint: null },
    ]);
  });
});

describe("task id", () => {
  const card = () => db.getRepository(TaskEntity).save({ title: "x", description: "", criteria: [], repoPath: null, branch: null, worktreePath: null, state: "triage", retries: { ...NO_RETRIES }, resumeTo: null, reason: null });

  it("stores the card's id, null when the call had none, and goes with the card when it is deleted", async () => {
    const task = await card();
    const packs = new PgPackRunStore(db);
    await packs.record({ ...run(new Date(), 0.1), taskId: task.id });
    await packs.record(run(new Date(), 0.2));
    expect(await db.query(`select task_id from pack_runs order by cost_usd`)).toEqual([{ task_id: task.id }, { task_id: null }]);
    await db.query(`delete from tasks where id = $1`, [task.id]);
    expect(await db.query(`select cost_usd from pack_runs`)).toHaveLength(1);
  });
});

describe("scoreboard helper numbers", () => {
  it("reads the window's calls per stage family and the per-task medians from the rows", async () => {
    const now = Date.now();
    const task = await db.getRepository(TaskEntity).save({ title: "x", description: "", criteria: [], repoPath: null, branch: null, worktreePath: null, state: "closed", retries: { ...NO_RETRIES }, resumeTo: null, reason: null, record: { size: "S" } });
    const stageRuns = db.getRepository(StageRunEntity);
    await stageRuns.save({ taskId: task.id, stage: "implementing", attempt: 1, status: "passed", outcome: "pass", startedAt: new Date(now - 3_600_000), endedAt: new Date(now - 3_000_000) });
    await stageRuns.save({ taskId: task.id, stage: "delivering", attempt: 1, status: "passed", outcome: "pass", startedAt: new Date(now - 3_000_000), endedAt: new Date(now - 2_900_000) });
    const packs = new PgPackRunStore(db);
    const call = (client: string, ok: boolean, taskId?: string) => packs.record({ ...run(new Date(now - 3_500_000), 0.5), client, ok, durationMs: 60_000, ...(taskId ? { taskId } : {}) });
    await call("plan", true, task.id);
    await call("plan", false, task.id);
    await call("review", true);
    const metrics = await computeMetrics(db, { since: new Date(now - 86_400_000), slots: { active: 0, max: 1, draining: false, latched: false } as never });
    expect(metrics.scoreboard!.helpers).toEqual([
      { client: "plan", calls: 2, failed: 1, minutes: 2, costUsd: 1 },
      { client: "review", calls: 1, failed: 0, minutes: 1, costUsd: 0.5 },
    ]);
    expect(metrics.scoreboard!.timeToPr.bySize[0]).toMatchObject({ size: "S", helperCalls: 2, helperCostUsd: 1 });
  });
});

describe("a pack run's cost", () => {
  it("keeps a Jev call's few millionths of a dollar instead of rounding them to nothing", async () => {
    await new PgPackRunStore(db).record({ ...run(new Date(), 0.000031122), pack: "triage_signals", engine: "jev", client: "intake" });
    const [row] = (await db.query("select cost_usd from pack_runs")) as Array<{ cost_usd: string }>;
    expect(Number(row!.cost_usd)).toBeCloseTo(0.000031122, 8);
  });
});
