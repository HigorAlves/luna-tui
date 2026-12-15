// Per-day history for charts: the metrics series, the newest finished runs and a repository's recent activity.
// Rows come from Postgres and the numbers are computed here, with the definitions `computeMetrics` uses,
// so the days add up to the totals of `GET /metrics` for the same window. A day with no data is a row of zeros.
import { type EngineId, type MetricsSeries, type MetricsSeriesDay, type RecentRun, type RunOutcome, RUN_OR_GATE, WAITING_ON_USER, isTerminal, type TaskState } from "@hardness/contracts";
import { dayOf, daysBetween } from "@hardness/domain/shared";
import { runOutcomeOf } from "@hardness/domain/tasks";
import type { DataSource } from "typeorm";

import { ratio } from "@adapters/http/metrics.ts";

const DAY_MS = 86_400_000;

/** Which tasks a query reads, as in `computeMetrics`: a path is that repo's tasks, "" the tasks with none, null every task. `t` is the tasks row. */
const inScope = (n: number) => `($${n}::text is null or ($${n} = '' and t.repo_path is null) or t.repo_path = $${n})`;

export interface SeriesRows {
  closed: Array<{ at: Date; repo: string | null }>;
  waiting: Array<{ at: Date }>;
  escalated: Array<{ at: Date }>;
  runs: Array<{ at: Date; stage: string; attempt: number; status: string; engine: EngineId | null; repo: string | null; cost: number }>;
}

const byName = (a: string | null, b: string | null) => (a === null ? 1 : b === null ? -1 : a.localeCompare(b));

/** The window day by day. The pure part of `computeMetricsSeries`. */
export function buildSeries(rows: SeriesRows, since: Date, until: Date): MetricsSeries {
  const days = new Map<string, MetricsSeriesDay>(
    daysBetween(since, until).map((day) => [day, { day, closed: 0, waitingOnYou: 0, escalated: 0, firstPassRate: null, costUsd: 0, byRepo: [], byEngine: [] }]),
  );
  const repoOf = (day: MetricsSeriesDay, repo: string | null) => {
    let row = day.byRepo.find((r) => r.repo === repo);
    if (!row) day.byRepo.push((row = { repo, closed: 0, costUsd: 0 }));
    return row;
  };
  for (const r of rows.closed) {
    const day = days.get(dayOf(r.at));
    if (!day) continue;
    day.closed += 1;
    repoOf(day, r.repo).closed += 1;
  }
  for (const r of rows.waiting) {
    const day = days.get(dayOf(r.at));
    if (day) day.waitingOnYou += 1;
  }
  for (const r of rows.escalated) {
    const day = days.get(dayOf(r.at));
    if (day) day.escalated += 1;
  }
  const firsts = new Map<string, { passed: number; finished: number }>();
  const cells = new Map<string, { weekday: number; hour: number; runs: number }>();
  for (const r of rows.runs) {
    const key = dayOf(r.at);
    const day = days.get(key);
    if (!day) continue;
    day.costUsd += r.cost;
    repoOf(day, r.repo).costUsd += r.cost;
    let engine = day.byEngine.find((e) => e.engine === r.engine);
    if (!engine) day.byEngine.push((engine = { engine: r.engine, stageRuns: 0, costUsd: 0 }));
    engine.stageRuns += 1;
    engine.costUsd += r.cost;
    // The first attempt of verifying, as `RepoMetrics.firstPassVerifying`.
    if (r.stage === "verifying" && r.attempt === 1 && (r.status === "passed" || r.status === "failed")) {
      const first = firsts.get(key) ?? { passed: 0, finished: 0 };
      first.finished += 1;
      if (r.status === "passed") first.passed += 1;
      firsts.set(key, first);
    }
    const weekday = (r.at.getUTCDay() + 6) % 7;
    const hour = r.at.getUTCHours();
    const cell = cells.get(`${weekday}:${hour}`) ?? { weekday, hour, runs: 0 };
    cell.runs += 1;
    cells.set(`${weekday}:${hour}`, cell);
  }
  for (const day of days.values()) {
    const first = firsts.get(day.day);
    if (first) day.firstPassRate = ratio(first.passed, first.finished);
    day.byRepo.sort((a, b) => byName(a.repo, b.repo));
    day.byEngine.sort((a, b) => byName(a.engine, b.engine));
  }
  return { since: since.toISOString(), days: [...days.values()], hours: [...cells.values()].sort((a, b) => a.weekday - b.weekday || a.hour - b.hour) };
}

export async function computeMetricsSeries(db: DataSource, options: { since: Date; until?: Date; repo?: string | null }): Promise<MetricsSeries> {
  const until = options.until ?? new Date();
  const scope = "repo" in options ? (options.repo === null ? "" : options.repo!) : null;
  const params = [options.since, until, scope];
  const transitions: { at: Date; from: string | null; to: string | null; gate: string | null; repo: string | null }[] = await db.query(
    `select e.at, e.payload->>'from' as "from", e.payload->>'to' as "to", e.payload->>'gate' as gate, t.repo_path as repo
       from events e join tasks t on t.id = e.task_id
      where e.kind = 'transition' and e.payload->>'to' in ('closed', 'escalated', ${[...WAITING_ON_USER, ...RUN_OR_GATE].map((s) => `'${s}'`).join(", ")})
        and e.at >= $1 and e.at <= $2 and ${inScope(3)}`,
    params,
  );
  const runs: { at: Date; stage: string; attempt: number; status: string; engine: EngineId | null; repo: string | null; cost: string | null }[] = await db.query(
    `select r.started_at as at, r.stage, r.attempt, r.status, r.engine, t.repo_path as repo, r.cost_usd as cost
       from stage_runs r join tasks t on t.id = r.task_id
      where r.started_at >= $1 and r.started_at <= $2 and ${inScope(3)}`,
    params,
  );
  const to = (name: string) => transitions.filter((r) => r.to === name);
  return buildSeries(
    {
      closed: to("closed").map((r) => ({ at: new Date(r.at), repo: r.repo })),
      escalated: to("escalated").map((r) => ({ at: new Date(r.at) })),
      // A state that holds a stage or a gate is a wait only for a step that opened a gate, as in `gateWaits`.
      waiting: transitions.filter((r) => (RUN_OR_GATE.has(r.to as TaskState) ? r.gate === "true" : WAITING_ON_USER.has(r.to as TaskState) && r.to !== r.from)).map((r) => ({ at: new Date(r.at) })),
      runs: runs.map((r) => ({ ...r, at: new Date(r.at), cost: r.cost === null ? 0 : Number(r.cost) })),
    },
    options.since,
    until,
  );
}

type FinishedRow = { id: string; task_id: string; repo: string | null; stage: string; status: string; outcome: string | null; at: Date; ms: string | null; cost: string | null };

const FINISHED = `select r.id, r.task_id, t.repo_path as repo, r.stage, r.status, r.outcome, r.started_at as at, r.cost_usd as cost,
              extract(epoch from (r.ended_at - r.started_at)) * 1000 as ms
         from stage_runs r join tasks t on t.id = r.task_id
        where r.status in ('passed', 'failed') and ${inScope(1)}
        order by r.started_at desc limit $2`;

/** The newest finished runs, newest last. `repo` as in `computeMetrics`: absent for every task. */
export async function recentRuns(db: DataSource, options: { limit: number; repo?: string | null }): Promise<RecentRun[]> {
  const scope = "repo" in options ? (options.repo === null ? "" : options.repo!) : null;
  const rows: FinishedRow[] = await db.query(FINISHED, [scope, options.limit]);
  return rows
    .map((r) => ({ r, outcome: runOutcomeOf(r.status, r.outcome) }))
    .flatMap(({ r, outcome }) =>
      outcome === null
        ? []
        : [{ id: r.id, taskId: r.task_id, repo: r.repo, stage: r.stage, outcome, startedAt: new Date(r.at).toISOString(), durationMs: r.ms === null ? null : Number(r.ms), costUsd: r.cost === null ? null : Number(r.cost) }],
    )
    .reverse();
}

/** What `GET /repos` shows of a repository's runs: the last 24, the queue and the week. */
export async function repoRuns(db: DataSource, repo: string, now: Date = new Date()) {
  const weekAgo = new Date(now.getTime() - 7 * DAY_MS);
  const recent = (await recentRuns(db, { limit: 24, repo })).map((r) => r.outcome);
  const tasks: { state: string; queued: boolean }[] = await db.query("select state, queued from tasks where repo_path = $1", [repo]);
  const week: { task_id: string; stage: string; attempt: number; status: string; cost: string | null }[] = await db.query(
    `select r.task_id, r.stage, r.attempt, r.status, r.cost_usd as cost from stage_runs r join tasks t on t.id = r.task_id
      where t.repo_path = $1 and r.started_at >= $2 and r.started_at <= $3`,
    [repo, weekAgo, now],
  );
  const escalated: { task_id: string }[] = await db.query(
    `select distinct e.task_id from events e join tasks t on t.id = e.task_id
      where t.repo_path = $1 and e.kind = 'transition' and e.payload->>'to' = 'escalated' and e.at >= $2 and e.at <= $3`,
    [repo, weekAgo, now],
  );
  const last: { at: Date | null }[] = await db.query("select max(r.started_at) as at from stage_runs r join tasks t on t.id = r.task_id where t.repo_path = $1", [repo]);
  const firsts = week.filter((r) => r.stage === "verifying" && r.attempt === 1 && (r.status === "passed" || r.status === "failed"));
  return {
    queued: tasks.filter((t) => t.queued && !isTerminal(t.state as TaskState)).length,
    recent: recent as RunOutcome[],
    week: {
      runs: week.length,
      firstPassRate: ratio(firsts.filter((r) => r.status === "passed").length, firsts.length),
      // As `GET /metrics`: the tasks that escalated, of the tasks that started a run.
      escalationRate: ratio(escalated.length, new Set(week.map((r) => r.task_id)).size),
      costUsd: week.reduce((sum, r) => sum + (r.cost === null ? 0 : Number(r.cost)), 0),
    },
    lastRunAt: last[0]?.at ? new Date(last[0].at) : null,
  };
}
