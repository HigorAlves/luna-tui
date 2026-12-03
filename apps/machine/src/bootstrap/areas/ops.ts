// The ops area (RFC 0015, B7): the floor over the answers the machine already gives, and the jobs over the routes it already has.
import { EngineId, isTerminal } from "@hardness/contracts";
import type { DataSource } from "typeorm";

import type { Bus } from "../../../../../packages/adapters/src/http/bus.ts";
import type { DesignRoutes } from "../../../../../packages/adapters/src/http/design.ts";
import { jobRunners } from "../../../../../packages/adapters/src/http/job-runners.ts";
import { parseSince } from "../../../../../packages/adapters/src/http/metrics.ts";
import type { RouteDeps } from "../../../../../packages/adapters/src/http/routes/kit.ts";
import { opsErrors, opsRoutes } from "../../../../../packages/adapters/src/http/routes/ops/ops.routes.ts";
import { toTask } from "../../../../../packages/adapters/src/http/serialize.ts";
import { PgJobStore } from "../../../../../packages/adapters/src/persistence/ops/job-store.ts";
import { computeMetrics } from "../../../../../packages/adapters/src/persistence/economy/metrics-query.ts";
import type { FloorDeps } from "../../../../../packages/application/src/ops/floor.ts";
import type { JobKeys, JobStore } from "../../../../../packages/application/src/ops/job-store.ts";
import { Jobs, type JobsDeps } from "../../../../../packages/application/src/ops/jobs.ts";
import type { Pipeline } from "../../../../../packages/application/src/pipeline/pipeline.ts";
import { Poke } from "../../../../../packages/application/src/ops/poke.ts";
import type { RepoRefs } from "../../../../../packages/application/src/projects/repo-refs.ts";
import { economyMetrics } from "../../../../../packages/domain/src/economy/metrics.ts";
import { engineInfo } from "../../../../../packages/domain/src/agents/engines.ts";

export interface OpsAreaDeps extends Pick<RouteDeps, "credentials" | "engineBudgets" | "repoHealth" | "economy" | "compliance"> {
  db: DataSource;
  bus: Pick<Bus, "subscribe">;
  pipeline: Pick<Pipeline, "list" | "glances" | "slots" | "budget" | "spentTodayUsd">;
  slack?: Pick<NonNullable<RouteDeps["slack"]>, "metrics">;
  design: DesignRoutes;
  refs: RepoRefs;
  /** The stream's `invalidations(bus)`. */
  news: { floor(): void; job: JobsDeps["changed"] };
  /** The stream's idempotency store. */
  keys: JobKeys;
  jobStore?: JobStore;
  now?: () => Date;
  pokeMs?: number;
}

/** What moves a number of the floor. */
const FLOOR: ReadonlySet<string> = new Set(["task.updated", "task.deleted", "run.started", "run.ended", "stage.started", "budget.alert", "repos.changed", "economy.changed", "slack.items", "slack.changed"]);

export function floorDeps(deps: OpsAreaDeps): FloorDeps {
  const { db, pipeline, economy } = deps;
  const now = deps.now ?? (() => new Date());
  const metrics = async (window: string, repo: string | null, groupBy: "repo" | "engine") =>
    computeMetrics(db, { since: parseSince(window, now()), slots: pipeline.slots, budget: { ...pipeline.budget, spentTodayUsd: await pipeline.spentTodayUsd() }, ...(repo === null ? {} : { repo }), groupBy });
  return {
    slots: () => pipeline.slots,
    async tickets() {
      const rows = (await pipeline.list()).filter((row) => !isTerminal(row.state));
      const glances = await pipeline.glances(rows.map((row) => row.id));
      return rows.map((row) => {
        const { running, column } = toTask(row, null, null, glances.get(row.id) ?? null);
        return { row, running, column };
      });
    },
    metrics: (window, repo) => metrics(window, repo, "repo"),
    byEngine: async (repo) => (await metrics("7d", repo, "engine")).byEngine ?? [],
    async engines() {
      const standings = await deps.engineBudgets.standings();
      return Promise.all(EngineId.options.map(async (id) => engineInfo(id, await deps.credentials.check(id), standings.get(id))));
    },
    repos: async () => (await deps.repoHealth?.()) ?? [],
    async economy(repo) {
      if (!economy) return null;
      const known = await economy.knownRepos();
      // A repository the machine does not know has no files of it: its policy is never read.
      const repos = repo === null ? known : known.filter((path) => path === repo);
      return economyMetrics(await Promise.all(repos.map(async (path) => economy.port.status(path, (await economy.configOf(path)).guard.envelope_min_samples))));
    },
    async slack() {
      if (!deps.slack) return null;
      const [d7, d30] = await Promise.all([deps.slack.metrics(parseSince("7d", now())), deps.slack.metrics(parseSince("30d", now()))]);
      return { d7, d30 };
    },
    pathOf: (given) => deps.refs.pathOf(given),
    nameOf: (path) => deps.refs.nameOf(path),
    now,
  };
}

export function opsArea(deps: OpsAreaDeps) {
  const jobs = new Jobs({
    store: deps.jobStore ?? new PgJobStore(deps.db),
    keys: deps.keys,
    runners: jobRunners({ design: deps.design, refs: deps.refs, ...(deps.compliance ? { compliance: deps.compliance } : {}), ...(deps.economy ? { economy: deps.economy } : {}) }),
    changed: (id, state) => deps.news.job(id, state),
    ...(deps.now ? { now: deps.now } : {}),
  });
  const poke = new Poke<"floor">(async () => deps.news.floor(), deps.pokeMs ?? 2000, (error) => console.warn("floor", error));
  let off: (() => void) | null = null;
  const loops = [
    { name: "jobs", start: () => jobs.open(), stop: () => jobs.close() },
    {
      name: "floor",
      start: (): void => void (off ??= deps.bus.subscribe((message) => FLOOR.has(message.type) && poke.poke("floor"))),
      stop: async (): Promise<void> => {
        off?.();
        off = null;
        await poke.stop();
      },
    },
  ];
  return { id: "ops", jobs, routes: opsRoutes({ floor: floorDeps(deps), jobs }), loops, onError: opsErrors };
}
