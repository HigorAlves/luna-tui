// The ops area (RFC 0015, B7): the floor over the answers the machine already gives, and the jobs over the routes it already has.
import { type DockerSettings, EngineId, isTerminal } from "@hardness/contracts";
import type { DataSource } from "typeorm";

import type { Bus } from "@hardness/adapters/http";
import type { DesignRoutes } from "@hardness/adapters/http";
import { jobRunners } from "@hardness/adapters/http";
import { parseSince } from "@hardness/adapters/http";
import type { RouteDeps } from "@hardness/adapters/http";
import { opsErrors, opsRoutes } from "@hardness/adapters/http";
import { toTask } from "@hardness/adapters/http";
import { PgJobStore } from "@hardness/adapters/persistence";
import { computeMetrics } from "@hardness/adapters/persistence";
import type { FloorDeps } from "@hardness/application/ops";
import type { JobKeys, JobStore } from "@hardness/application/ops";
import { Jobs, type JobsDeps } from "@hardness/application/ops";
import { DockerCleanup, DockerCleanupSchedule, type DockerHostPort, dockerUsage } from "@hardness/application/ops";
import type { Pipeline } from "@hardness/application/pipeline";
import { Poke } from "@hardness/application/ops";
import type { RepoRefs } from "@hardness/application/projects";
import { economyMetrics } from "@hardness/domain/economy";
import { engineInfo } from "@hardness/domain/agents";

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
  /** The Docker cleanup: absent, `GET /docker/usage` answers 503 and no cleanup runs. */
  docker?: { host: DockerHostPort; settings(): Promise<DockerSettings>; openCacheVolumes(): Promise<string[]> };
  now?: () => Date;
  pokeMs?: number;
}

/** The cleanup jobs the usage and the schedule read: as long as a job row is kept. */
const CLEANUP_HISTORY_MS = 30 * 24 * 60 * 60 * 1000;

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
  const store = deps.jobStore ?? new PgJobStore(deps.db);
  const docker = deps.docker;
  const cleanup = docker ? new DockerCleanup(docker) : null;
  const jobs = new Jobs({
    store,
    keys: deps.keys,
    runners: {
      ...jobRunners({ design: deps.design, refs: deps.refs, ...(deps.compliance ? { compliance: deps.compliance } : {}), ...(deps.economy ? { economy: deps.economy } : {}) }),
      ...(cleanup ? { docker_cleanup: cleanup.jobRunner() } : {}),
    },
    changed: (id, state) => deps.news.job(id, state),
    ...(deps.now ? { now: deps.now } : {}),
  });
  const now = deps.now ?? (() => new Date());
  const cleanupJobs = () => store.list(new Date(now().getTime() - CLEANUP_HISTORY_MS));
  const schedule = docker
    ? new DockerCleanupSchedule({
        settings: docker.settings,
        host: docker.host,
        jobs: cleanupJobs,
        start: async (trigger) => void (await jobs.start({ kind: "docker_cleanup", input: { dryRun: false, trigger } }, `docker-cleanup:${trigger}:${now().toISOString()}`)),
        now,
      })
    : null;
  const poke = new Poke<"floor">(async () => deps.news.floor(), deps.pokeMs ?? 2000, (error) => console.warn("floor", error));
  let off: (() => void) | null = null;
  const loops = [
    { name: "jobs", start: () => jobs.open(), stop: () => jobs.close() },
    ...(schedule ? [{ name: "docker cleanup", start: () => schedule.start(), stop: () => schedule.stop() }] : []),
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
  return { id: "ops", jobs, routes: opsRoutes({ floor: floorDeps(deps), jobs, ...(docker ? { docker: { usage: () => dockerUsage({ host: docker.host, jobs: cleanupJobs }) } } : {}) }), loops, onError: opsErrors };
}
