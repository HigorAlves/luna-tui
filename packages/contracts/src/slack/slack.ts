// The Slack inbox: everything your Activity tab shows, plus the handles you watch, as the
// machine polls it, triages it and the board shows it. The machine classifies; the board
// only reads `split` and `triage`.
import { z } from "zod";

import type { Stats } from "../api/api.ts";
import { type Conversation, ConversationKind } from "./conversation.ts";
import type { EngineId } from "../engines/engines.ts";

/** Where an item sits for you. One split per item, picked by the machine's `splitOf`. */
export const SlackSplit = z.enum(["needs_reply", "waiting_on_them", "decide", "fyi", "snoozed", "done"]);
export type SlackSplit = z.infer<typeof SlackSplit>;

export const SlackPriority = z.enum(["P0", "P1", "P2", "P3"]);
export type SlackPriority = z.infer<typeof SlackPriority>;

export const SlackCategory = z.enum(["blocker", "decision", "question", "request", "fyi", "social", "automated", "compliance_request"]);
export type SlackCategory = z.infer<typeof SlackCategory>;

/** How an item reached your inbox. `watch` is a watched handle, keyword or channel. */
export const SlackItemKind = z.enum(["mention", "dm", "thread_reply", "reaction", "watch", "automated"]);
export type SlackItemKind = z.infer<typeof SlackItemKind>;

/** What a watch listens for. */
export const SlackWatchKind = z.enum(["usergroup", "broadcast", "keyword", "channel"]);
export type SlackWatchKind = z.infer<typeof SlackWatchKind>;

/** A handle, broadcast, keyword or channel the inbox treats as addressed to you. */
export interface SlackWatch {
  id: string;
  /** The workspace (team id) it belongs to; null on a row from before several workspaces. */
  workspace?: string | null;
  kind: SlackWatchKind;
  /** The usergroup id (`S…`), the broadcast (`here` | `channel` | `everyone`), the keyword, or the channel id. */
  value: string;
  /** What the board shows: `@platform-team`, `@here`, the keyword, `#channel`. */
  label: string;
  /** Channel ids a keyword is limited to; empty means everywhere. */
  channels: string[];
  enabled: boolean;
  /** The three broadcasts ship on and cannot be deleted, only switched off. */
  builtin: boolean;
  /** A floor for triage: an item matching this watch is at least this priority. */
  priority: SlackPriority | null;
  createdAt: string;
}

/** The workspace (team id). Optional until B8: with one workspace configured it may be left out, with several an old-form write without it is refused (409 `workspace_required`). */
const Workspace = z.string().min(1).max(40).optional();

export const SlackWatchInput = z.object({
  workspace: Workspace,
  kind: SlackWatchKind,
  value: z.string().min(1),
  label: z.string().min(1).optional(),
  channels: z.array(z.string()).default([]),
  priority: SlackPriority.nullable().default(null),
});
export type SlackWatchInput = z.infer<typeof SlackWatchInput>;

export const SlackWatchPatch = z.object({
  label: z.string().min(1).optional(),
  channels: z.array(z.string()).optional(),
  priority: SlackPriority.nullable().optional(),
  enabled: z.boolean().optional(),
});
export type SlackWatchPatch = z.infer<typeof SlackWatchPatch>;

/** What the `slack_triage` pack (or a rule) decided about an item. */
export interface SlackTriage {
  priority: SlackPriority;
  category: SlackCategory;
  /** The text asks you for something nobody has answered yet. */
  expectsReply: boolean;
  /** One line for the row: what they want from you, not what they said. */
  summary: string;
  why: string;
  /** A reply to edit and send, only when `expectsReply`. */
  draft: string | null;
  refs: { kind: "pr" | "issue" | "jira" | "url"; ref: string }[];
  /** A date the text names, ISO; null otherwise. */
  deadline: string | null;
  /** `rules` when the pre-pass settled it without the model. */
  by: "model" | "rules";
  triagedAt: string;
  /** You changed the priority by hand; re-triage keeps your value. */
  overridden: boolean;
}

export interface SlackUser {
  id: string;
  name: string;
  isBot: boolean;
}

/** One earlier message, for the model and the pane. */
export interface SlackMessage {
  ts: string;
  user: SlackUser;
  text: string;
}

/** One thing in your inbox: a message, or a thread's worth of them collapsed into one. */
export const SlackActionId = z.enum(["reply", "nudge", "done", "reopen", "snooze", "unsnooze", "undo", "task", "priority", "kind", "relation"]);
export type SlackActionId = z.infer<typeof SlackActionId>;
export interface SlackAction {
  id: SlackActionId;
  allowed: boolean;
  reason: string | null;
  /** A sentence to show first; null for none. */
  confirm: string | null;
}

/** A draft waiting for a person: what it is, the text a tap sends, and when it expires. */
export interface SlackDraft {
  id: string;
  kind: "reply" | "questions" | "shipped" | "status";
  text: string;
  /** The sha256 of `text`: the board sends it back with `id` when the reply is the draft's tap. */
  hash?: string;
  expiresAt: string;
}

export interface SlackItem {
  /** `<team id>:<channel id>:<message ts>`; for a collapsed thread, the parent's. A row from before several workspaces has no team id. */
  id: string;
  /** The workspace (team id); null on a row from before several workspaces. */
  workspace?: string | null;
  kind: SlackItemKind;
  channel: {
    id: string;
    name: string;
    kind: "channel" | "group" | "dm" | "mpim";
    /** Another organization is in it; absent where Slack did not say. */
    external?: boolean;
    /** Who is in a group DM, at most twenty; absent where Slack did not say, and elsewhere. */
    members?: Array<{ id: string; name: string }>;
  };
  author: SlackUser;
  /** The latest message's text, mrkdwn turned into plain text. */
  text: string;
  /** The parent's ts when the item is inside a thread. */
  threadTs: string | null;
  /** Up to three earlier messages of the thread or DM, oldest first. */
  context: SlackMessage[];
  permalink: string;
  /** The latest message's time, ISO. */
  ts: string;
  /** Why it is in your inbox: `me`, `usergroup:S…`, `broadcast:here`, `keyword:…`, `channel:C…`, `dm`, `thread`, `reaction`. */
  matched: string[];
  /** Messages collapsed into this item. */
  count: number;
  /** Replies in the thread since the item's first message. */
  replies: number;
  /** You posted in the thread after the latest message addressed to you. */
  youReplied: boolean;
  seenAt: string | null;
  doneAt: string | null;
  snoozedUntil: string | null;
  /** The thread moved after you cleared it; the pane says "new since you cleared it". */
  reopenedAt: string | null;
  /** When a reply is due under the SLA for its priority; null when none is expected or the item is cleared. */
  dueAt: string | null;
  /** `dueAt` has passed with no reply from you. */
  overdue: boolean;
  triage: SlackTriage | null;
  split: SlackSplit;
  linked: { pr: { repo: string; number: number; split: string } | null; taskId: string | null };
  /** The author is one of the VIPs, of all workspaces or of this one. Always sent by a machine that knows it. */
  vip?: boolean;
  /** What a person may do with it now, and why not. `allowed` is true exactly when `reason` is null. */
  actions?: SlackAction[];
  /** The draft that waits for a tap on this thread (a reply, a status, questions, the shipped summary); absent when none waits. */
  draft?: SlackDraft | null;
  /** The thread as the conversation machine holds it; absent or null on an item stored before wave 17. */
  conversation?: Conversation | null;
}

/** `GET /slack/items` and the `slack.items` stream event. */
export interface SlackSnapshot {
  items: SlackItem[];
  watches: SlackWatch[];
  me: SlackUser | null;
  polledAt: string | null;
  error: string | null;
  /** The Socket Mode websocket: `off` without an app token. */
  socket: "connected" | "disconnected" | "off";
  /** The reply SLA in effect, seconds by priority (rules file `## SLA`; defaults P0 600, P1 1800, P2 3600, P3 3600). */
  sla: Record<SlackPriority, number>;
  /** Now is inside the rules file's `## Quiet hours`: the board raises notices for P0 only. */
  quiet: boolean;
  /** What the machine reads: `opted_in` or `all` (`MACHINE_SLACK_SCOPE`). Absent from a machine before wave 17. */
  scope?: "opted_in" | "all";
  /** How many conversations are opted in, so the board can say why the view is empty. */
  optedIn?: number;
  /** Each configured workspace on its own: one that fails says so here and keeps its items as last read. */
  workspaces?: SlackWorkspace[];
}

/** One configured workspace, as `GET /slack/items` and `GET /slack/workspaces` show it. */
export interface SlackWorkspace {
  /** The team id; null while the credential has no identity yet (its first call failed). */
  id: string | null;
  name: string | null;
  /** The credential that reads it. */
  credential: string;
  me: SlackUser | null;
  polledAt: string | null;
  error: string | null;
  /** When a rate limit ends; null when none holds it. */
  backoffUntil: string | null;
  socket: "connected" | "disconnected" | "off";
  quiet: boolean;
  sla: Record<SlackPriority, number>;
  scope: "opted_in" | "all";
  optedIn: number;
}

/** A piece of a message's text: its styles, and at most one of a link or a mention. `text` is what to show. */
export interface SlackRun {
  text: string;
  style?: ("bold" | "italic" | "strike" | "code" | "pre" | "quote")[];
  /** http, https or mailto. */
  link?: string;
  /** The user's, the channel's or the usergroup's id. */
  user?: string;
  channel?: string;
  usergroup?: string;
  broadcast?: "here" | "channel" | "everyone";
}

/** One message of `GET /slack/items/:id/thread`. */
export interface SlackThreadMessage {
  ts: string;
  /** ISO. */
  at: string;
  author: SlackUser;
  /** Plain text, with secret-shaped strings cut. */
  text: string;
  /** The same text with its formatting, in order; one plain run for a message that held a secret, or that is shown as it was stored. */
  runs: SlackRun[];
  files: { id: string; name: string; kind: string }[];
  /** ISO time of the latest edit. */
  editedAt: string | null;
  mine: boolean;
}

/** `GET /slack/items/:id/thread`: the thread as Slack has it now. With `error` set it is what the backend last stored of it. */
export interface SlackThread {
  id: string;
  workspace: string | null;
  channel: SlackItem["channel"];
  /** The root's ts; null for a DM with no thread, which is answered in the DM itself. */
  threadTs: string | null;
  messages: SlackThreadMessage[];
  /** More messages exist than are shown: the first and the latest ones are. */
  truncated: boolean;
  error: string | null;
}

export const SlackItemPatch = z.object({
  workspace: Workspace,
  /** true clears the item (our side only unless the machine is told to mark Slack too); false reopens it. */
  done: z.boolean().optional(),
  /** ISO until when; null un-snoozes. */
  snoozedUntil: z.string().nullable().optional(),
  seen: z.boolean().optional(),
  /** A hand override of triage's priority. */
  priority: SlackPriority.optional(),
  /** A hand-set kind of the conversation: settles an `ask` and is ground truth for the decision. */
  kind: ConversationKind.optional(),
  /** With `done: true` on an item that has a waiting draft: why it was dismissed (`no_reply_needed`: nobody should reply; `bad_draft`: a reply was needed, this one was not it). Absent: no reason. */
  reason: z.enum(["no_reply_needed", "bad_draft"]).optional(),
});
export type SlackItemPatch = z.infer<typeof SlackItemPatch>;

/** `POST /slack/items/:id/relation`: what a person says a thread is about. `target` is an id of the stored shortlist, absent for a new candidate or none. */
export const SlackRelationInput = z.object({
  workspace: Workspace,
  relation: z.enum(["related_to_in_progress", "related_to_backlog", "new_candidate", "none"]),
  target: z.string().min(1).optional(),
});
export type SlackRelationInput = z.infer<typeof SlackRelationInput>;

/** `POST /slack/items/:id/reply`: `nudge` prefixes a mention of the item's author (`<@id> `), built on the machine. */
export const SlackReplyInput = z.object({ workspace: Workspace, text: z.string().min(1), nudge: z.boolean().optional(), draftId: z.string().optional(), draftHash: z.string().optional() });
export type SlackReplyInput = z.infer<typeof SlackReplyInput>;

/** `POST /slack/items/:id/undo`: takes back the last done or snooze. */
export const SlackUndoInput = z.object({ workspace: Workspace });
export type SlackUndoInput = z.infer<typeof SlackUndoInput>;

/** `POST /slack/items/:id/task`: a Backlog ticket from the item. */
export const SlackTaskInput = z.object({
  workspace: Workspace,
  title: z.string().min(1).optional(),
  repoPath: z.string().nullable().optional(),
  /** `owner/name`, or `github.com/owner/name`: the repository by its name. One of `repo` and `repoPath`. */
  repo: z.string().regex(/^(?:github\.com\/)?[A-Za-z0-9][\w-]*\/[A-Za-z0-9_][\w.-]*$/, "owner/name, or github.com/owner/name").optional(),
});
export type SlackTaskInput = z.infer<typeof SlackTaskInput>;

/** One run of the `slack_triage` pack: a batch of items through the stage container. */
export interface SlackTriageRun {
  id: string;
  startedAt: string;
  endedAt: string;
  /** Items in the batch. */
  items: number;
  model: string;
  /** The engine the run ran on; absent on runs from before engines. */
  engine?: EngineId | null;
  /** What the run's result named it ran on; absent on runs from before fingerprints. */
  runtime?: string;
  modelId?: string;
  sdkVersion?: string;
  fingerprint?: string;
  turns: number;
  costUsd: number | null;
  ok: boolean;
  error: string | null;
}

/** `GET /slack/triage-runs?since=7d|30d`: what triage cost, for the Floor. */
export interface SlackTriageRuns {
  since: string;
  runs: SlackTriageRun[];
  /** Items triaged across the runs. */
  items: number;
  costUsd: number;
}

/** `GET /slack/metrics?since=7d|30d`: how fast you answer. */
export interface SlackMetrics {
  since: string;
  /** Items that arrived in the window, by priority. */
  items: Record<SlackPriority, number>;
  /** Items that expected a reply and got one from you, by priority. */
  replied: Record<SlackPriority, number>;
  /** Of those replied, how many within an hour. */
  withinHour: number;
  /** Of those replied, how many inside their priority's SLA, by priority. */
  withinSla: Record<SlackPriority, number>;
  /** The SLA in effect, seconds by priority, as the rules file sets it. */
  sla: Record<SlackPriority, number>;
  /** Seconds from the message to your reply, by priority. */
  timeToReply: Record<SlackPriority, Stats>;
  byDay: { day: string; items: number; replied: number }[];
}
