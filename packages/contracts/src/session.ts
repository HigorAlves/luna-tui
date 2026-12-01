// A session (Claude Code, Codex, the on-device model) that works a ticket on someone's Mac and reports to the machine (RFC 0015).
// The machine never sees the session's folder: nothing here carries a path.
import { z } from "zod";

/** `host/owner/name`, the only way a repository is named on the wire. */
export const RepoAddress = z.string().max(300).regex(/^[a-z0-9.-]+(?::\d+)?\/[\w.-]+\/[\w.-]+$/i, "must be host/owner/name");
export type RepoAddress = z.infer<typeof RepoAddress>;

/** Who writes a ticket, when it is a session. */
export const EditedBy = z.strictObject({ kind: z.literal("session"), sessionId: z.uuid() });
export type EditedBy = z.infer<typeof EditedBy>;

export const SessionAgent = z.enum(["claude-code", "codex", "apple"]);
export type SessionAgent = z.infer<typeof SessionAgent>;

/** The board columns a session can say it is in. */
export const SessionStage = z.enum(["Plan", "Build", "Verify", "Evidence", "Ship"]);
export type SessionStage = z.infer<typeof SessionStage>;

export const SessionStatus = z.enum(["working", "waiting", "done", "failed"]);
export type SessionStatus = z.infer<typeof SessionStatus>;

export const SessionPrState = z.enum(["open", "merged", "closed"]);
export const SessionChecks = z.strictObject({ state: z.string().max(40), passed: z.number().int().min(0), total: z.number().int().min(0) });

/** `task.session`: who holds the ticket and what it last reported. */
export const TaskSession = z.object({
  sessionId: z.uuid(),
  agent: SessionAgent,
  client: z.string(),
  stage: SessionStage.nullable(),
  status: SessionStatus,
  summary: z.string().nullable(),
  /** The branch the session works on: its pull request's head must be this one. */
  branch: z.string().nullable().optional(),
  /** The state is the backend's own reading of GitHub, never the session's word. */
  pr: z.object({ repo: RepoAddress, number: z.number().int(), state: SessionPrState }).nullable(),
  checks: z.object({ state: z.string(), passed: z.number().int(), total: z.number().int() }).nullable(),
  /** The total so far, not a difference. */
  costUsd: z.number().nullable(),
  takenAt: z.string(),
  reportedAt: z.string().nullable(),
});
export type TaskSession = z.infer<typeof TaskSession>;

/** Who does the work of a ticket: the machine's stages, or a session on someone's Mac. */
export const TaskExecution = z.enum(["pipeline", "session"]);
export type TaskExecution = z.infer<typeof TaskExecution>;

/** `POST /tasks/:id/session`. */
export const TakeSessionInput = z.strictObject({ sessionId: z.uuid(), agent: SessionAgent, client: z.string().trim().min(1).max(64) });
export type TakeSessionInput = z.infer<typeof TakeSessionInput>;

/** `PATCH /tasks/:id/session`: what the session has to say. A `reportKey` seen before changes nothing. */
export const SessionReportInput = z.strictObject({
  sessionId: z.uuid(),
  reportKey: z.string().min(1).max(200),
  stage: SessionStage.nullable().optional(),
  status: SessionStatus.optional(),
  summary: z.string().max(4000).nullable().optional(),
  /** Before its `pr`, or with it. Fixed once there is one. */
  branch: z.string().trim().min(1).max(250).optional(),
  /** Taken only in the ticket's own repository, open, with `branch` of that repository as its head: 409 `pr_mismatch` for any other. */
  pr: z.object({ repo: RepoAddress, number: z.number().int().min(1), state: SessionPrState.optional() }).nullable().optional(),
  checks: SessionChecks.nullable().optional(),
  costUsd: z.number().min(0).nullable().optional(),
});
export type SessionReportInput = z.infer<typeof SessionReportInput>;

/** `DELETE /tasks/:id/session`: the holder ends its hold, or a person's click forces it. */
export const ReleaseSessionInput = z.union([z.strictObject({ sessionId: z.uuid() }), z.strictObject({ force: z.literal(true) })]);
export type ReleaseSessionInput = z.infer<typeof ReleaseSessionInput>;

const handoffNotes = { branch: z.string().trim().min(1).max(250).optional(), note: z.string().trim().min(1).max(8000).optional() };
/** `POST /tasks/:id/handoff`: the ticket goes to the pipeline. `branch` and `note` reach its first stage as context only. */
export const HandoffInput = z.union([z.strictObject({ sessionId: z.uuid(), ...handoffNotes }), z.strictObject({ force: z.literal(true), ...handoffNotes })]);
export type HandoffInput = z.infer<typeof HandoffInput>;
