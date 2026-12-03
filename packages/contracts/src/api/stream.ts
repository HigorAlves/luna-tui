// What RFC 0015 adds to `GET /events`: planner entities and their deletions (with a `seq`, replayed),
// `reset` when a cursor cannot be replayed from, and the live-only messages (runs and invalidations).
// The messages themselves are part of `StreamMessage` (api.ts).
import type { EngineId } from "../engines/engines.ts";
import type { TaskState } from "../index.ts";

/** A planner entity of the stream (RFC 0015, "Messages"). */
export const ENTITY_NAMES = ["project", "label", "template", "recurrence", "view", "day", "focus", "focus_block", "board_order", "recipe", "comment", "subtask"] as const;
export type EntityName = (typeof ENTITY_NAMES)[number];

/** An entity as it is now, or gone; both are replayed. */
export type EntityMessage =
  | { type: "entity.updated"; entity: EntityName; id: string; seq: number; value: Record<string, unknown> }
  | { type: "entity.deleted"; entity: EntityName; id: string; seq: number };

/** The cursor cannot be replayed from: what it needs was `pruned`, or it is `ahead` of the sequence (another database). The client reads everything again and goes on from `seq`. */
export interface ResetMessage {
  type: "reset";
  seq: number;
  reason: "pruned" | "ahead";
}

/** A stage run started or ended; `run.started` is sent again when the run's engine is known. Live only. */
export type RunMessage =
  | { type: "run.started"; taskId: string; runId: string; stage: TaskState; attempt: number; engine: EngineId | null; startedAt: string }
  | { type: "run.ended"; taskId: string; runId: string; stage: TaskState; status: "passed" | "failed" | "paused" | "aborted"; outcome: string | null; endedAt: string };

/** Something a client listed changed, and it reads the list again. Live only. */
export type Invalidation =
  | { type: "inbox.changed" | "notices.changed" | "floor.changed" | "backlog.changed" | "tickets.changed" | "compliance.changed" | "economy.changed" | "repos.changed" }
  | { type: "jira.changed"; site: string }
  | { type: "slack.changed"; workspace: string }
  | { type: "settings.changed"; area: string; rev: number }
  | { type: "credentials.changed"; id: string }
  | { type: "budgets.changed"; scope: "ticket" | "project" | "day" | "repo"; id: string }
  | { type: "job.changed"; id: string; state: "queued" | "running" | "done" | "failed" | "cancelled" }
  /** A project or its settings changed (RFC 0015, B9): the client reads it again. */
  | { type: "project.changed"; id: string };

/** What `GET /events?areas=` may keep. Messages are grouped by `areaOf`; `reset`, `ready` and `ping` always pass. */
export const STREAM_AREAS = [
  "tasks", "runs", "planner", "metrics", "budgets", "github", "slack", "jira", "inbox", "notices", "floor", "backlog", "tickets", "compliance", "economy", "repos", "settings", "credentials", "jobs", "projects",
] as const;
export type StreamArea = (typeof STREAM_AREAS)[number];

const AREA_OF: Record<string, StreamArea> = {
  "task.updated": "tasks", "task.deleted": "tasks", "task.event": "tasks", "task.shipped": "tasks",
  "stage.started": "runs", "task.closed": "runs", "run.started": "runs", "run.ended": "runs",
  "task.metrics": "metrics", "budget.alert": "budgets", "budgets.changed": "budgets",
  "entity.updated": "planner", "entity.deleted": "planner",
  "github.prs": "github", "github.prs.all": "github", "github.activity": "github",
  "slack.items": "slack", "slack.changed": "slack", "jira.changed": "jira",
  "inbox.changed": "inbox", "notices.changed": "notices", "floor.changed": "floor", "backlog.changed": "backlog", "tickets.changed": "tickets",
  "compliance.changed": "compliance", "economy.changed": "economy", "repos.changed": "repos",
  "settings.changed": "settings", "credentials.changed": "credentials", "job.changed": "jobs", "project.changed": "projects",
};

/** The area of a message type; null for `reset`, which every stream gets. */
export const areaOf = (type: string): StreamArea | null => AREA_OF[type] ?? null;
