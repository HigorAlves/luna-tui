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

export const JobKind = z.enum(["release_notes", "change_evidence", "status_report", "access_review", "design_spec", "design_audit", "economy_import"]);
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
