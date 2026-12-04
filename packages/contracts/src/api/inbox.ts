// The inbox, the digest and the notices (RFC 0015, B4): what needs a person, worked out by the machine. The client merges in what only it knows
// (its own local sessions, Teams) and builds every notice's sentence from the item.
import { z } from "zod";

import { GateAuto } from "../card/gates.ts";

/** What a person does about an item, in the order a client shows it. The first four are a ticket's (the Rust board's `Split`). */
export const InboxSplit = z.enum(["approve", "review", "failed", "stale", "reply", "decide", "pr", "machine"]);
export type InboxSplit = z.infer<typeof InboxSplit>;

export const InboxKind = z.enum(["ticket", "pr", "slack", "ticket_draft", "compliance_draft", "base", "budget", "jira", "mcp"]);
export type InboxKind = z.infer<typeof InboxKind>;

/** `allowed` is true exactly when `reason` is null; `confirm` is a sentence to show first. */
/** An item's action. `confirm` is the sentence to show first; `needsReason` (a ticket's send-back) says to ask for a note first. Both are for the client's prompt and enforced by no route. */
export const InboxAction = z.object({ id: z.string(), allowed: z.boolean(), reason: z.string().nullable(), confirm: z.string().nullable(), needsReason: z.boolean().optional() });
export type InboxAction = z.infer<typeof InboxAction>;

export const InboxGate = z.object({
  /** What a decision names. */
  id: z.string(),
  /** When the machine answers it by itself, and how; null when a person has to. */
  auto: GateAuto.nullable(),
  /** Why it does not, when it might have. */
  autoOff: z.string().nullable(),
  /** One yes answers it: it may be approved with others (`POST /inbox/approve-all`). */
  together: z.boolean(),
});
export type InboxGate = z.infer<typeof InboxGate>;

export const InboxItem = z.object({
  /** Stable while the item is the same thing (`task:<id>`, `pr:<owner>/<name>#<n>`, `slack:<id>`…). Percent-encoded in a path. */
  key: z.string(),
  kind: InboxKind,
  /** The ticket it is about; null when it is about none. */
  taskId: z.string().nullable(),
  split: InboxSplit,
  title: z.string(),
  /** What it waits for, in a few words. */
  why: z.string(),
  /** When the wait began: the order, oldest first. */
  since: z.string(),
  overdue: z.boolean(),
  priority: z.enum(["P0", "P1", "P2", "P3"]).nullable(),
  gate: InboxGate.nullable(),
  actions: z.array(InboxAction),
  /** What `PATCH /inbox/{key}` was made on; 0 before any. */
  rev: z.number().int(),
  seenAt: z.string().nullable(),
  snoozedUntil: z.string().nullable(),
  doneAt: z.string().nullable(),
});
export type InboxItem = z.infer<typeof InboxItem>;

export const InboxCounts = z.object({ all: z.number().int(), approve: z.number().int(), review: z.number().int(), failed: z.number().int(), stale: z.number().int(), reply: z.number().int(), decide: z.number().int(), pr: z.number().int(), machine: z.number().int() });
export type InboxCounts = z.infer<typeof InboxCounts>;

export const InboxView = z.object({ items: z.array(InboxItem), counts: InboxCounts, seq: z.number().int() });
export type InboxView = z.infer<typeof InboxView>;

/** `PATCH /inbox/{key}`: at least one. They hold for the item as it stands now: a new gate, or a thread that moved, brings it back. */
export const InboxPatch = z
  .object({ snoozedUntil: z.iso.datetime().nullable().optional(), done: z.boolean().optional(), seen: z.boolean().optional() })
  .strict()
  .refine((p) => p.snoozedUntil !== undefined || p.done !== undefined || p.seen !== undefined, { message: "name snoozedUntil, done or seen" });
export type InboxPatch = z.infer<typeof InboxPatch>;

export const ApproveAllInput = z.object({ split: InboxSplit, gates: z.array(z.object({ taskId: z.uuid(), gate: z.string().min(1) })).min(1).max(100) });
export type ApproveAllInput = z.infer<typeof ApproveAllInput>;

export const ApproveAllResult = z.object({ taskId: z.string(), ok: z.boolean(), error: z.string().optional(), message: z.string().optional() });
export type ApproveAllResult = z.infer<typeof ApproveAllResult>;

/** What changed, in the order the digest shows it. */
export const DigestGroup = z.enum(["shipped", "escalated", "needs_you", "closed"]);
export type DigestGroup = z.infer<typeof DigestGroup>;

export const Digest = z.object({ since: z.string().nullable(), groups: z.array(z.object({ group: DigestGroup, taskIds: z.array(z.string()) })) });
export type Digest = z.infer<typeof Digest>;

export const NoticeKind = z.enum(["needs_you", "escalated", "paused", "gate_overdue", "stage_overdue", "jira_moved", "pr", "slack"]);
export type NoticeKind = z.infer<typeof NoticeKind>;

/** Ids and a kind, never a title or a text. */
export const Notice = z.object({
  id: z.string(),
  kind: NoticeKind,
  ref: z.object({ entity: z.enum(["task", "pr", "slack"]), id: z.string() }),
  at: z.string(),
  seenAt: z.string().nullable(),
});
export type Notice = z.infer<typeof Notice>;

/** `values` of `settings/inbox`. */
export const InboxSettings = z.object({
  /** The kinds no notice is made of. */
  muted: z.array(NoticeKind).default([]),
});
export type InboxSettings = z.infer<typeof InboxSettings>;
