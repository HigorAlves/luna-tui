// The stream's area (RFC 0015): run logs and files over HTTP, the publication of committed changes, and the
// nightly prune of idempotency keys.
import { readdir } from "node:fs/promises";
import { join } from "node:path";

import type { Task } from "@hardness/contracts";
import type { DataSource } from "typeorm";

import { everyRepoSecret } from "../../../../../packages/adapters/src/credentials/repo-secrets.ts";
import { dockerLogs } from "../../../../../packages/adapters/src/docker/container-logs.ts";
import { liveRuns } from "../../../../../packages/adapters/src/docker/docker.ts";
import type { Bus } from "../../../../../packages/adapters/src/http/bus.ts";
import { ChangeFeed, type Listen } from "../../../../../packages/adapters/src/http/change-feed.ts";
import { runFilesRoutes } from "../../../../../packages/adapters/src/http/routes/ops/run-files.routes.ts";
import { PgIdempotencyStore } from "../../../../../packages/adapters/src/persistence/ops/idempotency-store.ts";
import { listenTo } from "../../../../../packages/adapters/src/persistence/listen.ts";
import { EvidenceStore } from "../../../../../packages/application/src/evidence/evidence-store.ts";
import type { IdempotencyStore } from "../../../../../packages/application/src/ops/idempotency.ts";
import { RunFiles } from "../../../../../packages/application/src/ops/run-files.ts";
import { type ContainerLogs, type LiveRuns, RunLogs } from "../../../../../packages/application/src/ops/run-logs.ts";
import type { SecretStore } from "../../../../../packages/application/src/projects/secrets.ts";
import type { Pipeline } from "../../../../../packages/application/src/pipeline/pipeline.ts";
import type { TaskRow } from "../../../../../packages/domain/src/tasks/task.ts";

const DAY_MS = 24 * 60 * 60 * 1000;

export interface StreamAreaDeps {
  db: DataSource;
  databaseUrl: string;
  bus: Bus;
  pipeline: Pick<Pipeline, "get" | "stageRuns" | "artifacts" | "changesSince" | "lastSeq">;
  stateDir: string;
  /** A task as the API answers it, clocks and usage included. */
  serialize(row: TaskRow): Promise<Task>;
  machineSecrets(): Record<string, string>;
  repoSecrets: SecretStore;
  /** Replaced in tests. */
  live?: Pick<LiveRuns, "get">;
  containers?: ContainerLogs;
  listen?: Listen;
  idempotency?: IdempotencyStore;
}

export function streamArea(deps: StreamAreaDeps) {
  const { db, bus, pipeline, stateDir } = deps;
  const evidence = new EvidenceStore(stateDir);
  const runsOf = (taskId: string) => pipeline.stageRuns(taskId);
  const logs = new RunLogs({
    stateDir,
    runsOf,
    repoOf: async (taskId) => (await pipeline.get(taskId)).repoPath,
    live: deps.live ?? liveRuns,
    containers: deps.containers ?? dockerLogs(),
    machineSecrets: deps.machineSecrets,
    repoSecrets: (repoPath) => everyRepoSecret(deps.repoSecrets, repoPath),
  });
  const files = new RunFiles({
    stateDir,
    artifactsOf: (taskId) => pipeline.artifacts(taskId),
    runsOf,
    evidenceShaOf: async (taskId) => (await pipeline.get(taskId)).evidence?.commitSha ?? null,
    packOf: (taskId, sha) => evidence.readPack(taskId, sha),
    runFolders: () => readdir(join(stateDir, "runs")).catch(() => []),
  });
  const idempotency = deps.idempotency ?? new PgIdempotencyStore(db);
  const feedOf = () => new ChangeFeed({ bus, listen: deps.listen ?? listenTo(deps.databaseUrl), lastSeq: () => pipeline.lastSeq(), changesSince: (since) => pipeline.changesSince(since), serialize: deps.serialize });
  let feed: ChangeFeed | null = null;
  let pruning: NodeJS.Timeout | undefined;
  const prune = () => void idempotency.prune().then((n) => n > 0 && console.log(`pruned ${n} idempotency key(s)`), (error: unknown) => console.error("could not prune the idempotency keys", error));
  return {
    id: "stream",
    routes: runFilesRoutes({ logs, files, taskExists: (id) => pipeline.get(id) }),
    loops: [
      {
        name: "change feed",
        start: async () => {
          feed = feedOf();
          await feed.start();
        },
        stop: async () => {
          await feed?.stop();
          feed = null;
        },
      },
      {
        name: "idempotency keys",
        start: () => {
          prune();
          pruning = setInterval(prune, DAY_MS);
          pruning.unref();
        },
        stop: () => clearInterval(pruning),
      },
    ],
    /** For the POST routes of other areas (`idempotent(store, route)`). */
    idempotency,
  };
}
