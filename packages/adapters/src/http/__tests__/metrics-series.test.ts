import { TestPipeline } from "@hardness/testing/pipeline";
import type { Metrics, MetricsSeries, RecentRuns } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { previewOn } from "@hardness/testing/policies";

import { Pipeline } from "@hardness/application/pipeline";
import type { StageResult } from "@hardness/application/shared";
import { StubStages } from "@hardness/application/pipeline";
import { freshTestDatabase } from "@hardness/testing/database";
import { buildSeries, repoRuns } from "@adapters/persistence/economy/history-query.ts";
import { createApp } from "../app.ts";
import { Bus } from "../bus.ts";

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
async function get<T>(path: string): Promise<T> {
  const response = await app().request(path);
  expect(response.status).toBe(200);
  return (await response.json()) as T;
}
const sum = (values: number[]) => values.reduce((a, b) => a + b, 0);

/** A task that closed in /r/a and one that escalated in /r/b two days ago. */
async function seed() {
  const closed = await pipeline.createTask({ title: "closed", repoPath: "/r/a" });
  await pipeline.start(closed.id);
  for (let i = 0; i < 2; i++) await pipeline.decide(closed.id, "approved");
  stubs.plan("verifying", fail, fail, fail);
  const escalated = await pipeline.createTask({ title: "escalated", repoPath: "/r/b" });
  await pipeline.start(escalated.id);
  await pipeline.decide(escalated.id, "approved");
  await db.query("update stage_runs set cost_usd = 0.25");
  await db.query("update events set at = at - interval '2 days' where task_id = $1", [escalated.id]);
  await db.query("update stage_runs set started_at = started_at - interval '2 days', ended_at = ended_at - interval '2 days' where task_id = $1", [escalated.id]);
  return { closed, escalated };
}

describe("GET /metrics/series", () => {
  it("gives a zero row for every day of an empty window, with null rates", async () => {
    const series = await get<MetricsSeries>("/metrics/series?since=7d");
    expect(series.days).toHaveLength(8);
    for (const day of series.days) expect(day).toMatchObject({ closed: 0, waitingOnYou: 0, escalated: 0, firstPassRate: null, costUsd: 0, byRepo: [], byEngine: [] });
    expect(series.days.map((d) => d.day)).toEqual([...series.days.map((d) => d.day)].sort());
    expect(series.hours).toEqual([]);
  });

  it("adds up to GET /metrics for the same window", async () => {
    await seed();
    const series = await get<MetricsSeries>("/metrics/series?since=30d");
    const metrics = await get<Metrics>("/metrics?since=30d&groupBy=engine");
    expect(sum(series.days.map((d) => d.closed))).toBe(metrics.tasks.closed);
    expect(sum(series.days.map((d) => d.closed))).toBe(1);
    expect(sum(series.days.map((d) => d.costUsd))).toBeCloseTo(metrics.cost.totalUsd);
    expect(sum(series.days.map((d) => d.escalated))).toBe(1);
    expect(sum(series.days.flatMap((d) => d.byEngine.map((e) => e.stageRuns)))).toBe(sum(metrics.byEngine!.map((e) => e.stageRuns)));
    expect(sum(series.hours.map((h) => h.runs))).toBe(sum(metrics.byEngine!.map((e) => e.stageRuns)));
    expect(sum(series.days.flatMap((d) => d.byRepo.map((r) => r.costUsd)))).toBeCloseTo(metrics.cost.totalUsd);
  });

  it("puts each fact on its UTC day and counts waits and first passes", async () => {
    await seed();
    const { days } = await get<MetricsSeries>("/metrics/series?since=7d");
    const today = days.at(-1)!;
    const before = days.at(-3)!;
    expect(today.closed).toBe(1);
    expect(today.byRepo.find((r) => r.repo === "/r/a")).toMatchObject({ closed: 1 });
    expect(today.waitingOnYou).toBeGreaterThan(0);
    expect(today.firstPassRate).toBe(1);
    expect(before).toMatchObject({ closed: 0, escalated: 1, firstPassRate: 0 });
    expect(before.byRepo).toEqual([{ repo: "/r/b", closed: 0, costUsd: before.costUsd }]);
    expect(before.costUsd).toBeGreaterThan(0);
  });

  it("limits to one repository", async () => {
    await seed();
    const one = await get<MetricsSeries>("/metrics/series?since=7d&repo=/r/b");
    expect(sum(one.days.map((d) => d.closed))).toBe(0);
    expect(sum(one.days.map((d) => d.escalated))).toBe(1);
    for (const cell of one.hours) {
      expect(cell.weekday).toBeGreaterThanOrEqual(0);
      expect(cell.weekday).toBeLessThanOrEqual(6);
      expect(cell.runs).toBeGreaterThan(0);
    }
  });

  it("is a 400 for a since it cannot read", async () => {
    expect((await app().request("/metrics/series?since=soon")).status).toBe(400);
  });
});

describe("buildSeries", () => {
  it("counts hours by UTC weekday from Monday as 0, and fills the days between", () => {
    const run = (at: string) => ({ at: new Date(at), stage: "implementing", attempt: 1, status: "passed", engine: null, repo: null, cost: 0 });
    // 2026-12-14 is a Monday, 2026-12-20 a Sunday.
    const series = buildSeries({ closed: [], waiting: [], escalated: [], runs: [run("2026-12-14T10:30:00Z"), run("2026-12-14T10:45:00Z"), run("2026-12-20T23:59:00Z")] }, new Date("2026-12-14T08:00:00Z"), new Date("2026-12-20T23:59:59Z"));
    expect(series.days.map((d) => d.day)).toEqual(["2026-12-14", "2026-12-15", "2026-12-16", "2026-12-17", "2026-12-18", "2026-12-19", "2026-12-20"]);
    expect(series.hours).toEqual([
      { weekday: 0, hour: 10, runs: 2 },
      { weekday: 6, hour: 23, runs: 1 },
    ]);
  });
});

describe("GET /runs/recent", () => {
  it("gives the newest finished runs, newest last, with the outcome a chart shows", async () => {
    await seed();
    const { runs } = await get<RecentRuns>("/runs/recent");
    expect(runs.length).toBeGreaterThan(0);
    const times = runs.map((r) => Date.parse(r.startedAt));
    expect(times).toEqual([...times].sort((a, b) => a - b));
    expect(runs.filter((r) => r.repo === "/r/b" && r.stage === "verifying").map((r) => r.outcome)).toEqual(["failed", "failed", "failed"]);
    expect(runs.find((r) => r.repo === "/r/a")).toMatchObject({ outcome: "passed", costUsd: 0.25 });
    expect(runs[0]!.durationMs).toBeGreaterThanOrEqual(0);
  });

  it("keeps to the limit and the repo, and refuses a limit outside 1 to 100", async () => {
    await seed();
    expect((await get<RecentRuns>("/runs/recent?limit=2")).runs).toHaveLength(2);
    const mine = await get<RecentRuns>("/runs/recent?repo=/r/a");
    expect(mine.runs.every((r) => r.repo === "/r/a")).toBe(true);
    for (const limit of ["0", "101", "x"]) expect((await app().request(`/runs/recent?limit=${limit}`)).status).toBe(400);
  });

  it("is empty with no runs", async () => {
    expect(await get<RecentRuns>("/runs/recent")).toEqual({ runs: [] });
  });
});

describe("a repository's runs for GET /repos", () => {
  it("gives the last runs oldest first, the week and the last run", async () => {
    await seed();
    const b = await repoRuns(db, "/r/b");
    expect(b.recent.filter((o) => o === "failed")).toHaveLength(3);
    expect(b.week.runs).toBeGreaterThan(3);
    expect(b.week.firstPassRate).toBe(0);
    expect(b.week.escalationRate).toBe(1);
    expect(b.week.costUsd).toBeGreaterThan(0);
    expect(b.lastRunAt).toBeInstanceOf(Date);
    expect(await repoRuns(db, "/r/none")).toMatchObject({ queued: 0, recent: [], week: { runs: 0, firstPassRate: null, escalationRate: null, costUsd: 0 }, lastRunAt: null });
  });
});
