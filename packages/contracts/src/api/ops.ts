// The floor and the jobs (RFC 0015, B7).
import type { ApiError, EconomyMetrics, EngineInfo, EngineMetrics, Metrics, RepoHealth, RepoMetrics, Slots } from "./api.ts";
import type { TaskState } from "../index.ts";
import type { SlackMetrics } from "../slack/slack.ts";
import { z } from "zod";

/** A ticket on the floor: `repo` is `host/owner/name`, null when it has none or the checkout has no GitHub remote. */
export interface FloorTicket {
  taskId: string;
  title: string;
  state: TaskState;
  column: string;
  repo: string | null;
  /** When it entered its state. */
  since: string | null;
}

/** A checkout on the wire: no path. `name` is its folder's. */
export interface FloorRepoName {
  repo: string | null;
  name: string | null;
}
export type FloorRepo = Omit<RepoHealth, "repo"> & FloorRepoName;
export type FloorRepoMetrics = Omit<RepoMetrics, "repo"> & FloorRepoName;
/** `GET /metrics` without its rows, which the floor gives apart. */
export type FloorMetrics = Omit<Metrics, "repo" | "byRepo" | "byEngine" | "byFingerprint" | "economy">;

export type FloorPart = "tickets" | "metrics" | "engines" | "repos" | "economy" | "slack";

/** `GET /floor`. A part that could not be read is null (a list: empty) and named in `errors`; the rest stands. */
export interface Floor {
  at: string;
  /** The repository the numbers are of (`?repo=`); null for all of them. */
  repo: string | null;
  slots: Slots;
  running: FloorTicket[];
  queued: FloorTicket[];
  /** The tickets a session works: they take no slot. */
  sessions: FloorTicket[];
  metrics: { d7: FloorMetrics; d30: FloorMetrics } | null;
  /** Over 7 days. */
  byRepo: FloorRepoMetrics[];
  byEngine: EngineMetrics[];
  engines: EngineInfo[];
  repos: FloorRepo[];
  /** Null with the economy off. */
  economy: EconomyMetrics | null;
  /** How fast you answer; null without Slack. */
  slack: { d7: SlackMetrics; d30: SlackMetrics } | null;
  errors: Array<{ part: FloorPart; message: string }>;
}

export const JobKind = z.enum(["release_notes", "change_evidence", "status_report", "access_review", "design_spec", "design_audit", "economy_import", "docker_cleanup"]);
export type JobKind = z.infer<typeof JobKind>;
export const JobState = z.enum(["queued", "running", "done", "failed", "cancelled"]);
export type JobState = z.infer<typeof JobState>;

export interface Job {
  id: string;
  kind: JobKind;
  state: JobState;
  createdAt: string;
  /** Null while it is queued. */
  startedAt: string | null;
  finishedAt: string | null;
  /** Why it failed, as the route of the same name would have said it. */
  error: Pick<ApiError, "error" | "message"> | null;
  /** What that route answers. */
  result: unknown;
}

/** `POST /jobs`: `input` is the body of the route of the same name, with `repo` as `host/owner/name` (or `owner/name`) in place of a path. */
export const JobInput = z.object({ kind: JobKind, input: z.record(z.string(), z.unknown()).default({}) }).strict();
export type JobInput = z.infer<typeof JobInput>;

/** `settings/docker`: when the machine cleans its Docker data, and how much it keeps. */
export const DockerSchedule = z.enum(["off", "daily", "weekly"]);
export type DockerSchedule = z.infer<typeof DockerSchedule>;
export const DockerSettings = z
  .object({
    /** `off` runs no cleanup by itself; a person can still start one. */
    schedule: DockerSchedule.default("daily"),
    /** Above this much Docker data, a cleanup runs before its time. */
    diskLimitGb: z.number().int().min(1).max(100_000).default(80),
    /** The build cache a cleanup keeps, so that the next image build stays fast. */
    keepBuildCacheGb: z.number().int().min(0).max(100_000).default(20),
    /** Also remove unused data the machine did not make: dangling images and anonymous volumes no container uses. */
    includeOther: z.boolean().default(false),
  })
  .strict();
export type DockerSettings = z.infer<typeof DockerSettings>;

export const CleanupItemKind = z.enum(["image", "container", "volume", "network", "build_cache"]);
export type CleanupItemKind = z.infer<typeof CleanupItemKind>;
export const CleanupItem = z.object({ kind: CleanupItemKind, name: z.string(), bytes: z.number() });
export type CleanupItem = z.infer<typeof CleanupItem>;
export const CleanupTrigger = z.enum(["person", "schedule", "disk"]);
export type CleanupTrigger = z.infer<typeof CleanupTrigger>;

/** What a `docker_cleanup` job answers: what it removed, or would remove on a dry run. */
export const CleanupResult = z.object({
  dryRun: z.boolean(),
  trigger: CleanupTrigger,
  items: z.array(CleanupItem),
  /** Bytes the items hold; on a dry run, what a real run would free. */
  freedBytes: z.number(),
  /** Items Docker refused to remove (an image a new container took meanwhile). */
  failed: z.array(CleanupItem),
});
export type CleanupResult = z.infer<typeof CleanupResult>;

/** `POST /docker/cleanup`, and the input of a `docker_cleanup` job. */
export const DockerCleanupInput = z.object({ dryRun: z.boolean().default(false), trigger: CleanupTrigger.default("person") }).strict();
export type DockerCleanupInput = z.infer<typeof DockerCleanupInput>;

export const DockerKindUsage = z.object({
  totalBytes: z.number(),
  reclaimableBytes: z.number(),
  /** The part the machine made; null when Docker cannot tell (the build cache). */
  machineBytes: z.number().nullable(),
});
export type DockerKindUsage = z.infer<typeof DockerKindUsage>;

export const DockerCleanupRun = z.object({
  jobId: z.string(),
  state: JobState,
  createdAt: z.string(),
  finishedAt: z.string().nullable(),
  /** Null until it ends, and when it failed. */
  result: CleanupResult.nullable(),
  error: z.object({ error: z.string(), message: z.string() }).nullable(),
});
export type DockerCleanupRun = z.infer<typeof DockerCleanupRun>;

/** `GET /docker/usage`. */
export const DockerUsage = z.object({
  kinds: z.object({ images: DockerKindUsage, buildCache: DockerKindUsage, volumes: DockerKindUsage, containers: DockerKindUsage }),
  totalBytes: z.number(),
  /** The newest cleanup job that ended, or null. */
  lastRun: DockerCleanupRun.nullable(),
  /** True while a cleanup job is queued or running. */
  running: z.boolean(),
});
export type DockerUsage = z.infer<typeof DockerUsage>;
