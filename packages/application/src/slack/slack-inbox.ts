// The Slack inbox's poller: everything your Activity tab shows (mentions, DMs, thread replies,
// reactions, broadcasts, watched handles), folded into items, run through the rules file and
// the slack_triage pack in batches, kept in Postgres and published as one snapshot the board
// reads over HTTP and follows on the event stream. A poll persists and publishes what it found
// at once; the pack runs afterwards, one container at a time, and publishes again when its
// verdicts land. The twin of GitHubPulls: same start/stop/pollOnce,
// same publish-only-when-changed rule, same backoff on a rate limit. Acting on an item (reply,
// done, snooze, ticket) lives here too, since each changes what the next poll shows.
import { mkdir, readFile, rename, writeFile } from "node:fs/promises";
import { dirname } from "node:path";

import { FACTORY_DEFAULTS } from "@hardness/contracts";
import type {
  ConversationRelation,
  SlackItem,
  SlackItemPatch,
  SlackRelationInput,
  SlackRun,
  SlackMetrics,
  SlackPriority,
  SlackSnapshot,
  SlackTaskInput,
  SlackThread,
  SlackThreadMessage,
  SlackTriage,
  SlackTriageRuns,
  SlackWatch,
  SlackWatchInput,
  SlackWatchPatch,
} from "@hardness/contracts";

import { type SocketEvent, type SocketState, escapeMrkdwn, toPlainText } from "@hardness/domain/slack";
import { stats } from "@hardness/domain/shared";
import { inConversationScope, optedIn, type SlackScope } from "@hardness/domain/slack";
import { candidateOf } from "@hardness/domain/slack";
import { humansActive } from "@hardness/domain/slack";
import { domainTokens } from "@hardness/domain/shared";
import { carriesSecret, postableDraft } from "@hardness/domain/shared";
import { applyEdit, canonicalMessageOf, emptyConversation, foldMessage, latestText } from "@hardness/domain/slack";
import { maskPii, screen } from "@hardness/domain/shared";
import {
  type IncomingMessage,
  KEEP_DONE_MS,
  type SlackItemRow,
  compareTs,
  dueOf,
  fingerprint,
  fold,
  inSnapshot,
  matchWatches,
  mentionsUser,
  prUrlsIn,
  refsIn,
  slackTsToDate,
  splitOf,
  toSlackItem,
  touch,
} from "@hardness/domain/slack";
import { DEFAULT_SLA, LEARNED_TEMPLATE, vipOf, RULES_TEMPLATE, type SlaTargets, type SlackRules, applyRules, firstLine, inQuietHours, learn, learnedPath, parseRules, withFloor } from "@hardness/domain/slack";
import { slackActions } from "@hardness/domain/slack";
import { rootTsOf, slackItemId } from "@hardness/domain/slack";
import { slackRuns } from "@hardness/domain/slack";
import type { WorkspaceRules } from "@hardness/domain/slack";
import type { TaskRow } from "@hardness/domain/tasks";
import { ChannelClaims } from "./channel-claims.ts";
import { type Assessed, CATEGORY } from "./conversation-machine.ts";
import type { ConversationActions } from "./conversation-actions.ts";
import { type Tap, SlackRefusedError, SlackSender, outcomeUnknown, standingOf } from "./slack-send.ts";
import { type DraftRow, draftHash, type ConversationDrafts } from "./conversation-drafts.ts";
import type { ConversationTruth } from "@application/agents/conversation-truth.ts";
import { cardText, settled as threadQuiet } from "@hardness/domain/tickets";
import type { NewTask } from "@application/pipeline/pipeline.ts";
import { type ChannelInfo, type Conversation, type RawMessage, type Slack, SlackError, type SlackMe, type Usergroup, messageOf } from "./slack.ts";
import { NoCheckoutError } from "@application/github/pr-tasks.ts";
import { Fence, type Pass, isFenced } from "@application/ops/fence.ts";
import type { SlackWorkspaceStore } from "./slack-workspaces.ts";
import type { SlackMetricRow, SlackStore } from "./slack-store.ts";
import { type TriageItem, TriageRunError, type Triager } from "./slack-triage.ts";
import { Ticker } from "@application/inbox/ticker.ts";
import { HeldSafetyError } from "@application/tickets/ticket-refusals.ts";
import { type TicketScreen, ticketOfText } from "@application/tickets/ticket-screen.ts";

/** What the HTTP routes need from the inbox; the real class and a test fake both fit. */
export interface SlackInboxPort {
  readonly snapshot: SlackSnapshot;
  /** `force` polls even inside a rate-limit backoff (the board's refresh); scheduled and socket polls wait it out. */
  pollOnce(force?: boolean, workspace?: string): Promise<SlackSnapshot>;
  patch(id: string, patch: SlackItemPatch, tap: Tap): Promise<SlackItem>;
  /** A person's say on what a thread is about: a stored answer and a truth record, never a post. */
  relate(id: string, input: SlackRelationInput): Promise<SlackItem>;
  /** Posts `text` (escaped) in the item's thread as you; `nudge` prefixes a mention of its author. */
  reply(id: string, text: string, tap: Tap, nudge?: boolean, seen?: { id: string; hash: string }, workspace?: string): Promise<SlackItem>;
  /** The item's thread as Slack has it now. */
  thread(id: string, workspace?: string): Promise<SlackThread>;
  /** Takes back the last Done or snooze. */
  undo(id: string, workspace?: string): Promise<SlackItem>;
  toTask(id: string, input: SlackTaskInput, tap: Tap): Promise<TaskRow>;
  watches(workspace?: string): Promise<SlackWatch[]>;
  addWatch(input: SlackWatchInput): Promise<SlackWatch>;
  patchWatch(id: string, patch: SlackWatchPatch): Promise<SlackWatch>;
  deleteWatch(id: string): Promise<void>;
  metrics(since: Date, workspace?: string): Promise<SlackMetrics>;
  triageRuns(since: Date): Promise<SlackTriageRuns>;
  digest(): Promise<string>;
  /** For the board's autocomplete; cached ten minutes. */
  usergroups(workspace?: string): Promise<Usergroup[]>;
  channels(workspace?: string): Promise<ChannelInfo[]>;
}

export class NoItemError extends Error {
  constructor(id: string) {
    super(`no Slack item ${id}`);
    this.name = "NoItemError";
  }
}

export class NoWatchError extends Error {
  constructor(id: string) {
    super(`no watch ${id}`);
    this.name = "NoWatchError";
  }
}

export class BuiltinWatchError extends Error {
  constructor(label: string) {
    super(`${label} is built in; switch it off instead of deleting it`);
    this.name = "BuiltinWatchError";
  }
}

/** A relation a person set that the stored shortlist does not allow: a target it does not hold, a missing one, or one where none belongs. */
export { SlackRefusedError };

export class BadRelationError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "BadRelationError";
  }
}

/** Nothing to take back: no Done or snooze since the last undo, or the item was answered. */
export class NothingToUndoError extends Error {
  constructor(id: string) {
    super(`nothing to undo on ${id}`);
    this.name = "NothingToUndoError";
  }
}

/** The reply went out and only its record failed: it is never sent again by itself (HTTP 502 `sent_not_recorded`). */
export class SentNotRecordedError extends Error {
  constructor(message: string) {
    super(`the reply was sent, and its record failed: ${message}`);
    this.name = "SentNotRecordedError";
  }
}

/** A ticket's repository given twice, by name and by path. */
export class BadTaskRepoError extends Error {
  constructor() {
    super("give the repository as `repo` or as `repoPath`, not both");
    this.name = "BadTaskRepoError";
  }
}

export class AlreadyTaskError extends Error {
  constructor(id: string, taskId: string) {
    super(`${id} already became task ${taskId.slice(0, 8)}`);
    this.name = "AlreadyTaskError";
  }
}

/** A ticket made from a Slack item by a person's tap: what today's call takes, and the thread it came from, for the new contract's own source. */
export interface SlackTickets {
  create(ticket: { task: NewTask; by: "person"; thread: { workspace: string | null; channel: string; root: string; permalink: string } }): Promise<TaskRow>;
}

export interface SlackInboxOptions {
  /** The ticket safety screen (RFC 0012). It reads the text of a message before a person's tap makes a card of it. When it is absent, nothing is screened. */
  screen?: TicketScreen;
  slack: Slack;
  /** null: agents off, or no credential or runner image; items stay `triage: null`. */
  triager: Triager | null;
  store: SlackStore;
  intervalMs: number;
  /** Called with the new snapshot when its items, watches, error or socket state changed. */
  publish: (snapshot: SlackSnapshot) => void;
  /** The task an item became, if it still exists. */
  findTask: (taskId: string) => Promise<TaskRow | null>;
  /** The PR inbox's view of a PR named in a message, if it is in there. */
  linkPr: (refs: { repo: string; number: number }[]) => SlackItem["linked"]["pr"];
  createTask: (input: NewTask) => Promise<TaskRow>;
  /** The tickets contract (RFC 0015): a ticket of source kind `luna`, made by a person. Absent: `createTask`, as before. */
  tickets?: SlackTickets;
  /** `MACHINE_SLACK_MARK_READ=on`: done also moves your read cursor in Slack. */
  markRead: boolean;
  rulesPath: string;
  /** Non-null: Socket Mode is on; the snapshot reports its state. */
  socketToken: string | null;
  now?: () => Date;
  /** Tests inject a fake file system. */
  files?: { read(path: string): Promise<string | null>; write(path: string, text: string): Promise<void> };
  /** Days to keep slack_triage_runs rows (`MACHINE_RETENTION_DAYS`); 0 or unset keeps them. */
  retentionDays?: number;
  /** `MACHINE_SLACK_SCOPE`; unset is `opted_in`. */
  scope?: SlackScope;
  /** The channels repositories claim in `conversation.channels`; unset claims none. */
  claims?: Pick<ChannelClaims, "refresh" | "repoOf" | "claimed" | "configOf">;
  /** The Conversation Machine's chain. Without it (agents off) every item takes the `slack_triage` path as before. */
  assessor?: { assess(row: SlackItemRow): Promise<Assessed> };
  /** The reply draft written after the relation: stored in `triage.draft`, never posted. A failing run retries the chain. */
  drafter?: { draft(row: SlackItemRow, onRefused?: (why: string) => void): Promise<string | null> };
  /** What a relation does once it is not `ask` (attach, bump, add): never a post, never a card. Absent: the relation is stored and nothing else happens. */
  actions?: Pick<ConversationActions, "apply" | "undo">;
  /** Ground truth of a hand-set kind or priority. */
  truth?: Pick<ConversationTruth, "override" | "relation" | "outcome">;
  /** The drafts that wait for a tap, one per thread. */
  drafts?: ConversationDrafts;
  /** Called, not awaited, with each item triage called a `compliance_request` once its verdict is stored. A failing hook is a warning. */
  onTriaged?: (row: SlackItemRow) => unknown;
  /** The card's own PR link as the machine supplies it (the address a draft about the card may hold whole); absent or unreadable, no address is allowed. */
  cardAddress?: (cardId: string) => Promise<string | null>;
  /** The one door to Slack; built from `slack` when absent. */
  sender?: SlackSender;
  /** `MACHINE_SLACK_DIGEST_AT` is set: the daily digest may be posted to the operator's own DM. */
  digest?: boolean;
  /** The workspace this inbox reads, with its own cursors, rules and learned priors. Without it: the one inbox from before several workspaces, with the rules file. */
  workspace?: { id: string; states: Pick<SlackWorkspaceStore, "get" | "saveCursors" | "learn" | "unlearn">; rules: () => Promise<WorkspaceRules> };
  /** Where `owner/name` is checked out here; null when it is not. Absent: nowhere. */
  resolveRepo?: (slug: string) => Promise<string | null>;
  /** Why this workspace cannot send; null when it can. Absent: it can. */
  canSend?: () => string | null;
  /** Another job clears what is past its 30 days (`SlackRetention`): the poll prunes no item. */
  externalRetention?: boolean;
}

const RATE_LIMIT_BACKOFF_MS = 5 * 60_000;
/** A failed container (Docker down, a timeout, no result) is retried this long after each failure; past the last one the item stays untriaged. */
const TRIAGE_RETRY_MS = [60_000, 5 * 60_000, 15 * 60_000];
const DAY_MS = 86_400_000;
const HOUR_MS = 3_600_000;
/** Items go overdue with no Slack event: the snapshot is recomputed this often. */
const TICK_MS = 60_000;
/** The first poll looks back this far. */
const FIRST_LOOKBACK_MS = DAY_MS;
/** Threads touched this recently are re-read for replies. */
const THREAD_WINDOW_MS = 7 * DAY_MS;
/** `conversations.history` calls one poll may spend on channels nobody flagged. */
const SWEEP_BUDGET = 40;
/** Every Nth poll sweeps channels the socket did not flag. */
const SWEEP_EVERY = 5;
const TRACKED_THREADS = 20;
/** The most members of a group DM that its channel names. */
const MEMBERS_MAX = 20;
const LISTING_TTL_MS = 10 * 60_000;
const SEARCH_PAGES = 5;
/** One read of `conversations.history`, and how many of them one poll spends on one channel that filled up meanwhile. */
const HISTORY_PAGE = 100;
const HISTORY_PAGES = 10;
/** The most messages of a thread the thread read answers: the first, and the latest. */
const THREAD_MESSAGES = 200;
/** Subtypes that are messages someone wrote, not joins, pins or topic changes. */
const MESSAGE_SUBTYPES = new Set([null, "bot_message", "thread_broadcast", "file_share", "me_message"]);

const BUILTIN_WATCHES: Array<{ value: string; label: string }> = [
  { value: "here", label: "@here" },
  { value: "channel", label: "@channel" },
  { value: "everyone", label: "@everyone" },
];

const toSlackTs = (date: Date): string => (date.getTime() / 1000).toFixed(6);
/** The SLA as the board sees it: 0 stands for "no SLA" on the wire. */
const toWireSla = (sla: SlaTargets): SlackSnapshot["sla"] => ({ P0: sla.P0 ?? 0, P1: sla.P1 ?? 0, P2: sla.P2 ?? 0, P3: sla.P3 ?? 0 });
/** What a learned prior is keyed by: the channel for watch and app items, the author otherwise; the name rides along as the label. */
const learnedKey = (row: SlackItemRow): { key: string; label: string } =>
  row.kind === "watch" || row.kind === "automated" ? { key: row.channel.id, label: `#${row.channel.name}` } : { key: row.author.id, label: `@${row.author.name}` };

/** Writes go to a temp file then rename into place: a reader (you, in an editor) never sees a half-written file. */
const realFiles: NonNullable<SlackInboxOptions["files"]> = {
  read: (path) => readFile(path, "utf8").catch((error: NodeJS.ErrnoException) => (error.code === "ENOENT" ? null : Promise.reject(error))),
  write: async (path, text) => {
    await mkdir(dirname(path), { recursive: true });
    const tmp = `${path}.${process.pid}.tmp`;
    await writeFile(tmp, text, "utf8");
    await rename(tmp, path);
  },
};

/** How fast the person answers, over each workspace's rows against that workspace's own reply clocks. `wireSla` is what the answer shows as the clocks. */
export function slackMetrics(since: Date, groups: Array<{ rows: SlackMetricRow[]; sla: SlaTargets }>, wireSla: SlackSnapshot["sla"]): SlackMetrics {
  const zero = (): Record<SlackPriority, number> => ({ P0: 0, P1: 0, P2: 0, P3: 0 });
  const items = zero();
  const replied = zero();
  const withinSla = zero();
  const seconds: Record<SlackPriority, number[]> = { P0: [], P1: [], P2: [], P3: [] };
  let withinHour = 0;
  const days = new Map<string, { items: number; replied: number }>();
  for (const { row, sla } of groups.flatMap((g) => g.rows.map((row) => ({ row, sla: g.sla })))) {
    const day = row.arrivedAt.slice(0, 10);
    const d = days.get(day) ?? { items: 0, replied: 0 };
    d.items++;
    if (row.priority) items[row.priority]++;
    if (row.repliedAt) {
      d.replied++;
      const s = (new Date(row.repliedAt).getTime() - new Date(row.ts).getTime()) / 1000;
      if (s < 3600) withinHour++;
      if (row.priority) {
        if (row.expectsReply) {
          replied[row.priority]++;
          const target = sla[row.priority];
          if (target !== null && s <= target) withinSla[row.priority]++;
        }
        seconds[row.priority].push(s);
      }
    }
    days.set(day, d);
  }
  return {
    since: since.toISOString(),
    items,
    replied,
    withinHour,
    withinSla,
    sla: wireSla,
    timeToReply: { P0: stats(seconds.P0), P1: stats(seconds.P1), P2: stats(seconds.P2), P3: stats(seconds.P3) },
    byDay: [...days.entries()].sort(([a], [b]) => a.localeCompare(b)).map(([day, d]) => ({ day, ...d })),
  };
}

/** What one poll gathered before it is written: changed rows, the rows they started from, and which of them need triage. */
interface Gathered {
  changed: Map<string, SlackItemRow>;
  /** Each changed row as the store held it when the poll first read it (null: new); an action meanwhile shows as a difference. */
  base: Map<string, SlackItemRow | null>;
  pending: Map<string, { floor: SlackPriority | null; settled: SlackTriage | null }>;
}

/** One pass of a loop, or one tap: the client and the store it began with. Once its fence is renewed no call of it reaches either. */
interface Run {
  pass: Pass;
  slack: Slack;
  store: SlackStore;
}

/** Where the poll's reads got to, applied to the inbox only once the rows are saved. */
interface Cursors {
  sinceTs: string;
  channels: Map<string, string>;
}

/** A private channel, a DM or a group DM, by the conversation's own mark, else by the channel's kind. */
const privateRow = (row: { conversation?: { private?: boolean } | null; channel: { kind: string } }): boolean => row.conversation?.private ?? row.channel.kind !== "channel";

export class SlackInbox implements SlackInboxPort {
  snapshot: SlackSnapshot = { items: [], watches: [], me: null, polledAt: null, error: null, socket: "off", sla: toWireSla(DEFAULT_SLA), quiet: false };
  /** How long until the next poll: the interval, or the backoff after a rate limit. */
  nextDelayMs: number;

  private timer: NodeJS.Timeout | undefined;
  /** The minute tick that recomputes what is overdue. */
  private readonly clock = new Ticker(() => this.tick(), TICK_MS);
  private soon: NodeJS.Timeout | undefined;
  private stopped = false;
  private polling: Promise<SlackSnapshot> | null = null;
  private me: SlackMe | null = null;
  private sinceTs: string | null = null;
  /** After a rate limit: no scheduled or socket poll before this time; a forced refresh still runs. */
  private backoffUntil = 0;
  private polls = 0;
  private warnedNoTriager = false;
  private warnedAuth = false;
  private socketState: SocketState = "disconnected";
  /** Channels a Socket Mode event touched since the last poll. */
  private readonly dirty = new Set<string>();
  /** Reactions the socket reported, folded in by the next poll. */
  private readonly queued: IncomingMessage[] = [];
  /** Edits and deletions the socket announced, applied at the next poll. */
  private readonly edits: { id: string; text: string | null; deleted: boolean; at: string }[] = [];
  /** The latest ts read per channel. */
  private readonly cursors = new Map<string, string>();
  private readonly sweptAt = new Map<string, number>();
  private listings: { usergroups?: { at: number; value: Usergroup[] }; channels?: { at: number; value: ChannelInfo[] } } = {};
  private readonly now: () => Date;
  private readonly files: NonNullable<SlackInboxOptions["files"]>;
  /** The rules the last refresh read; the minute tick recomputes due times and the quiet flag with them. */
  private sla: SlaTargets = DEFAULT_SLA;
  private lastRules: SlackRules | null = null;
  /** Items waiting for the pack, with the floor the rules set, how often the container failed on them and when they may run again; one container runs at a time. */
  private readonly triageQueue = new Map<string, { floor: SlackPriority | null; failures: number; notBefore: number }>();
  private triaging: Promise<void> | null = null;
  private retryTimer: NodeJS.Timeout | undefined;
  /** The first poll of a run re-queues what the last run left untriaged. */
  private recovered = false;

  private scope: SlackScope;
  /** When the last whole read began, and where the very first one starts: a channel with no cursor of its own is read from there. */
  private readTo: string | null = null;
  private restored = false;
  private generation = 0;
  /** The loops' passes: ended by a stop, a start and a new credential. */
  private readonly loops = new Fence();
  /** A person's taps: ended by a new credential alone. A click does not need the area's switch. */
  private readonly taps = new Fence();
  /** The polls and triages under way. */
  private readonly inFlight = new Set<Promise<unknown>>();
  private readonly claims: NonNullable<SlackInboxOptions["claims"]>;
  /** The conversations a person opted in, as of the last poll. */
  private opted = new Set<string>();

  private readonly sender: SlackSender;

  private readonly options: SlackInboxOptions;

  constructor(options: SlackInboxOptions) {
    this.options = { ...options };
    this.sender = options.sender ?? new SlackSender(options.slack);
    this.scope = options.scope ?? "opted_in";
    this.claims = options.claims ?? new ChannelClaims(async () => [], async () => ({ conversation: FACTORY_DEFAULTS.conversation, scoring: FACTORY_DEFAULTS.scoring }));
    this.now = options.now ?? (() => new Date());
    this.files = options.files ?? realFiles;
    this.nextDelayMs = options.intervalMs;
    this.snapshot.socket = options.socketToken ? "disconnected" : "off";
  }

  /** Polls now, then again after each poll's delay; recomputes what is overdue every minute. Never throws. */
  start(): void {
    if (this.generation > 0 && !this.stopped) return;
    this.stopped = false;
    this.renew();
    const generation = ++this.generation;
    const poll = () => {
      void this.pollOnce()
        .catch((error: unknown) => console.warn(`slack inbox: poll failed: ${messageOf(error)}`))
        .finally(() => {
          if (this.stopped || generation !== this.generation) return;
          this.timer = setTimeout(poll, this.nextDelayMs);
          this.timer.unref();
        });
    };
    poll();
    this.clock.start();
  }

  /** The loops are on. */
  get running(): boolean {
    return this.generation > 0 && !this.stopped;
  }

  /** When a rate limit ends; null when none holds this workspace. */
  get heldUntil(): string | null {
    return this.backoffUntil > this.now().getTime() ? new Date(this.backoffUntil).toISOString() : null;
  }

  get identity(): SlackMe | null {
    return this.me;
  }

  get readScope(): SlackScope {
    return this.scope;
  }

  private during(fence: Fence): Run {
    const pass = fence.pass();
    return { pass, slack: pass.guard(this.options.slack), store: pass.guard(this.options.store) };
  }

  /** Ends the passes under way: what they read is not kept, and the next poll does not wait for them. */
  private renew(): void {
    this.loops.renew();
    this.polling = null;
  }

  private track<T>(work: Promise<T>): Promise<T> {
    const held = work.finally(() => this.inFlight.delete(held));
    this.inFlight.add(held);
    held.catch(() => {});
    return held;
  }

  /** Resolves once the polls and the triage under way have ended. */
  async settled(): Promise<void> {
    await Promise.allSettled([...this.inFlight]);
  }

  /** The credential changed: who it is, the names and the listings are asked again, and a rate limit of the old one holds nothing. */
  renewed(): void {
    this.renew();
    this.taps.renew();
    this.me = null;
    this.names.clear();
    this.listings = {};
    this.backoffUntil = 0;
    this.warnedAuth = false;
  }

  /** Whether Socket Mode is on for this workspace: the snapshot reports its state. */
  set socketOn(on: boolean) {
    this.options.socketToken = on ? "on" : null;
  }

  /** The interval of the settings. */
  set pollEvery(ms: number) {
    this.options.intervalMs = ms;
    if (this.backoffUntil <= this.now().getTime()) this.nextDelayMs = ms;
  }

  stop(): void {
    this.stopped = true;
    this.renew();
    if (this.timer) clearTimeout(this.timer);
    this.clock.stop();
    if (this.soon) clearTimeout(this.soon);
    if (this.retryTimer) clearTimeout(this.retryTimer);
    this.timer = undefined;
    // A handle left behind would keep every later event from being read.
    this.soon = undefined;
    this.retryTimer = undefined;
  }

  /**
   * The minute tick: an ask goes overdue, a snooze ends, with nothing from Slack to say so.
   * A pure recompute over the snapshot it already holds (no store, no file), published only
   * when a due time, an overdue flag or a split flipped.
   */
  tick(): void {
    this.kickTriage();
    if (this.options.drafts) void this.expireDrafts().catch((error: unknown) => isFenced(error) || console.warn(`slack inbox: draft expiry failed: ${messageOf(error)}`));
    const now = this.now();
    const items = this.snapshot.items.map((item) => {
      const next = { ...item, ...dueOf(item, now, this.sla), split: splitOf(item, now) };
      return { ...next, actions: slackActions(next, { send: this.sendReason(), undo: item.actions?.some((a) => a.id === "undo" && a.allowed) ?? false }) };
    });
    this.publishIfChanged({ ...this.snapshot, items, quiet: this.lastRules ? inQuietHours(this.lastRules, now) : false });
  }

  /** Whether a thread is a private conversation; one that cannot be read counts as private. */
  private idOf(channel: string, root: string, kind?: "reaction"): string {
    return slackItemId(this.options.workspace?.id, channel, root, kind);
  }

  /** Whether a draft is on a thread of this inbox's workspace. */
  private readonly owns = (draft: { workspace?: string }): boolean => (draft.workspace || null) === (this.options.workspace?.id || null);

  private async isPrivate(thread: string, store: SlackStore): Promise<boolean> {
    const row = await store.item(thread).catch(() => null);
    return row === null || privateRow(row);
  }

  /** Marks the drafts past their expiry `expired` (kept, never posted) and clears their mirror in `triage.draft`. Run by the minute tick. */
  async expireDrafts(): Promise<void> {
    if (!this.options.drafts) return;
    const on = this.during(this.loops);
    const drafts = on.pass.guard(this.options.drafts);
    const truth = this.options.truth ? on.pass.guard(this.options.truth) : undefined;
    await drafts.abandonStuck(this.now(), this.owns);
    const done = await drafts.expire(this.now(), this.owns);
    for (const d of done) {
      await truth?.outcome({ thread: d.thread, draft: d.id, outcome: "expired", machine: d.text, records: d.records, private: await this.isPrivate(d.thread, on.store) }).catch(() => {});
      await this.clearMirror(d.thread, on.store);
    }
    if (done.length > 0) await this.refresh(this.snapshot.polledAt, this.snapshot.error, on);
  }

  private async clearMirror(thread: string, store: SlackStore): Promise<void> {
    const row = await store.item(thread);
    if (row?.triage?.draft) await store.save([{ ...row, triage: { ...row.triage, draft: null } }]);
  }

  /** One poll; a poll already running is shared rather than doubled. Inside a rate-limit backoff only a forced one runs. */
  pollOnce(force = false): Promise<SlackSnapshot> {
    if (!force && !this.polling && this.now().getTime() < this.backoffUntil) return Promise.resolve(this.snapshot);
    if (!this.polling) {
      const poll: Promise<SlackSnapshot> = this.track(this.poll(this.during(this.loops))).finally(() => {
        if (this.polling === poll) this.polling = null;
      });
      this.polling = poll;
    }
    return this.polling;
  }

  /** A Socket Mode event: the channel is read at the next poll, which comes soon. */
  handleSocketEvent(event: SocketEvent): void {
    if (this.stopped) return;
    if (event.type === "message") {
      // An edit or a deletion names the channel on the envelope, or on the message it carries.
      const channel = event.channel ?? event.message?.channel ?? event.previous_message?.channel;
      if (!channel) return;
      if (!inConversationScope({ id: channel, kind: "channel" }, this.opted, this.scope)) return;
      this.dirty.add(channel);
      if (event.subtype === "message_changed" && event.message?.ts) this.edits.push({ id: `${channel}:${event.message.ts}`, text: event.message.text ?? "", deleted: false, at: slackTsToDate(event.ts).toISOString() });
      else if (event.subtype === "message_deleted" && (event.deleted_ts ?? event.previous_message?.ts)) this.edits.push({ id: `${channel}:${event.deleted_ts ?? event.previous_message!.ts}`, text: null, deleted: true, at: slackTsToDate(event.ts).toISOString() });
    } else if (event.type === "reaction_added" && event.item.channel && event.item.ts && this.me && event.item_user === this.me.id && inConversationScope({ id: event.item.channel, kind: "channel" }, this.opted, this.scope)) {
      const { channel, ts } = event.item;
      const at = slackTsToDate(event.event_ts);
      // Its own id: a reaction on the root of a thread you are in must not replace that thread's item.
      this.queued.push({
        id: this.idOf(channel, ts, "reaction"),
        kind: "reaction",
        channel: { id: channel, name: channel, kind: "channel" },
        author: { id: event.user, name: event.user, isBot: false },
        text: `:${event.reaction}: on your message`,
        threadTs: null,
        context: [],
        permalink: "",
        ts: at.toISOString(),
        slackTs: event.event_ts,
        matched: ["reaction"],
      });
    } else {
      return;
    }
    if (this.soon) return;
    this.soon = setTimeout(() => {
      this.soon = undefined;
      void this.pollOnce().catch(() => {});
    }, 3_000);
    this.soon.unref();
  }

  setSocketState(state: SocketState): void {
    this.socketState = state;
    void this.refresh(this.snapshot.polledAt, this.snapshot.error).catch(() => {});
  }

  private async whoAmI(on: Run): Promise<SlackMe> {
    if (!this.me) {
      const me = await on.slack.me();
      on.pass.check();
      // A token replaced by one of another workspace never reads or writes under this one's name.
      if (this.options.workspace && me.team && me.team.id !== this.options.workspace.id) throw new SlackError(`the token is for another workspace (${me.team.id}), not ${this.options.workspace.id}`);
      this.me = me;
      this.names.set(this.me.id, this.me.name);
    }
    return this.me;
  }

  private async poll(on: Run): Promise<SlackSnapshot> {
    const polledAt = this.now().toISOString();
    let error: string | null = null;
    try {
      if (!this.recovered) {
        await this.requeueUntriaged(on);
        this.recovered = true;
      }
      await this.gather(on);
      if (!this.options.externalRetention) await this.prune(on.store);
      this.nextDelayMs = this.options.intervalMs;
    } catch (thrown) {
      // Stopped meanwhile, or of a token that was replaced: its failure is nobody's.
      if (on.pass.ended) return this.snapshot;
      error = messageOf(thrown);
      if (/rate ?limit/i.test(error)) {
        this.nextDelayMs = RATE_LIMIT_BACKOFF_MS;
        this.backoffUntil = this.now().getTime() + RATE_LIMIT_BACKOFF_MS;
      }
      if (/auth|token|401/i.test(error)) {
        if (!this.warnedAuth) console.warn(`slack inbox: ${error}`);
        this.warnedAuth = true;
      } else {
        console.warn(`slack inbox: ${error}`);
      }
    }
    const snapshot = await this.refresh(polledAt, error, on).catch((thrown: unknown) => (isFenced(thrown) ? this.snapshot : Promise.reject(thrown)));
    if (on.pass.ended) return this.snapshot;
    // The pack runs after the poll has published: a container never holds the snapshot back.
    this.kickTriage();
    return snapshot;
  }

  /** Resolves once no triage is in flight or queued. Tests wait on it; the poll never does. */
  async idle(): Promise<void> {
    while (this.triaging) await this.triaging;
  }

  /** Open items the pack never reached (a restart mid-run, a container that kept failing) go back in the queue. */
  private async requeueUntriaged(on: Run): Promise<void> {
    if (!this.options.triager) return;
    const rows = await on.store.items(this.now());
    on.pass.check();
    for (const row of rows) if (!row.doneAt && row.triage === null && row.kind !== "reaction") this.triageQueue.set(row.id, { floor: null, failures: 0, notBefore: 0 });
  }

  /** Done items past the 30 days the snapshot shows go, and triage runs past the retention window. */
  private async prune(store: SlackStore): Promise<void> {
    const now = this.now().getTime();
    const days = this.options.retentionDays ?? 0;
    const { items, runs } = await store.prune(new Date(now - KEEP_DONE_MS), days > 0 ? new Date(now - days * DAY_MS) : null);
    if (items > 0 || runs > 0) console.log(`slack inbox: pruned ${items} done item(s), ${runs} old triage run(s)`);
  }

  /** Rebuilds the snapshot from the store and the rules, and publishes it when it changed. Also what shows a workspace's items before its first poll. */
  async show(): Promise<SlackSnapshot> {
    await this.restore();
    return this.refresh(this.snapshot.polledAt, this.snapshot.error);
  }

  /** Where this workspace's reads got to before the restart. */
  private async restore(on?: Run): Promise<{ startedTs: string | null }> {
    const { workspace } = this.options;
    const store = on?.store ?? this.options.store;
    const state = workspace ? await workspace.states.get(workspace.id) : null;
    if (!state) return { startedTs: null };
    if (!this.restored) {
      this.restored = true;
      // A workspace that took the rows from before has no cursor of its own yet: it goes on where those rows end, or at its own start when that is earlier.
      const newest = state.sinceTs ?? (await store.latestTs());
      on?.pass.check();
      this.sinceTs = state.sinceTs ?? (newest !== null && compareTs(newest, state.startedTs) < 0 ? newest : state.startedTs);
      this.readTo = state.readToTs ?? this.sinceTs;
      for (const [id, ts] of Object.entries(state.channels)) this.cursors.set(id, ts);
      if (this.snapshot.polledAt === null && state.polledAt) this.snapshot = { ...this.snapshot, polledAt: state.polledAt.toISOString() };
    }
    return { startedTs: state.startedTs };
  }

  private async refresh(polledAt: string | null, error: string | null, on?: Run): Promise<SlackSnapshot> {
    const now = this.now();
    const store = on?.store ?? this.options.store;
    const rules = await this.rules();
    on?.pass.check();
    this.sla = rules.sla;
    this.lastRules = rules;
    let rows = await store.items(new Date(now.getTime() - KEEP_DONE_MS));
    // An FYI nobody touched for a week is done: stamped now, so it ages out of the snapshot like one you cleared.
    const aged = rows.filter((row) => !row.doneAt && splitOf(row, now) === "done").map((row) => ({ ...row, doneAt: now.toISOString() }));
    if (aged.length > 0) {
      await store.save(aged);
      const stamped = new Map(aged.map((row) => [row.id, row]));
      rows = rows.map((row) => stamped.get(row.id) ?? row);
    }
    const waitingDrafts = new Map((await this.options.drafts?.allWaiting().catch(() => []) ?? []).map((d) => [d.thread, d]));
    const items = rows
      .filter((row) => inSnapshot(row, now))
      .map((row) => {
        const pr = this.options.linkPr(prUrlsIn(row.text)) ?? row.linked.pr;
        const d = waitingDrafts.get(row.id);
        return this.wire({ ...row, linked: { ...row.linked, pr }, ...(d ? { draft: { id: d.id, kind: d.kind === "reply" || d.kind === "questions" || d.kind === "shipped" || d.kind === "status" ? d.kind : "reply", text: d.text, hash: draftHash(d.text), expiresAt: d.expiresAt.toISOString() } } : {}) }, now);
      });
    const watches = await store.watches();
    on?.pass.check();
    this.publishIfChanged({
      items,
      watches,
      me: this.me ? { ...this.me, isBot: false } : null,
      polledAt,
      error,
      socket: this.options.socketToken ? this.socketState : "off",
      sla: toWireSla(this.sla),
      quiet: inQuietHours(rules, now),
      scope: this.scope,
      optedIn: this.opted.size,
    });
    return this.snapshot;
  }

  private sendReason(): string | null {
    return this.options.canSend?.() ?? null;
  }

  /** An item as it goes out: with its split and due time, whether its author is a VIP, and what may be done with it. */
  private wire(row: SlackItemRow, now: Date): SlackItem {
    const item = toSlackItem(row, now, this.sla);
    return { ...item, vip: this.lastRules ? vipOf(this.lastRules, row.author) : false, actions: slackActions(item, { send: this.sendReason(), undo: !!row.undo }) };
  }

  /** The one place the snapshot is replaced: the board hears about it only when something it shows changed. */
  private publishIfChanged(next: SlackSnapshot): void {
    const prints = (items: SlackItem[]) => items.map(fingerprint).join("\n");
    const changed =
      prints(next.items) !== prints(this.snapshot.items) ||
      JSON.stringify(next.watches) !== JSON.stringify(this.snapshot.watches) ||
      JSON.stringify(next.sla) !== JSON.stringify(this.snapshot.sla) ||
      next.error !== this.snapshot.error ||
      next.socket !== this.snapshot.socket ||
      next.quiet !== this.snapshot.quiet ||
      next.optedIn !== this.snapshot.optedIn;
    this.snapshot = next;
    if (changed) this.options.publish(next);
  }

  /** The rules file (created from the template when it is missing) with the learned sibling merged in. */
  private async rules(): Promise<SlackRules> {
    if (this.options.workspace) {
      const rules = await this.options.workspace.rules();
      this.scope = rules.scope;
      return rules;
    }
    let text = await this.files.read(this.options.rulesPath);
    if (text === null) {
      await this.files.write(this.options.rulesPath, RULES_TEMPLATE);
      console.log(`slack inbox: wrote the default rules file to ${this.options.rulesPath}`);
      text = RULES_TEMPLATE;
    }
    return parseRules(text, await this.files.read(learnedPath(this.options.rulesPath)));
  }

  /** The watches, with the three broadcasts seeded on the first run. */
  private async ensureWatches(store: SlackStore = this.options.store): Promise<SlackWatch[]> {
    const have = await store.watches();
    const missing = BUILTIN_WATCHES.filter((b) => !have.some((w) => w.kind === "broadcast" && w.value === b.value));
    for (const b of missing) await store.addWatch({ kind: "broadcast", value: b.value, label: b.label, channels: [], priority: null, builtin: true });
    return missing.length > 0 ? store.watches() : have;
  }

  private async gather(on: Run): Promise<void> {
    const { slack, store, pass } = on;
    const { workspace } = this.options;
    const me = await this.whoAmI(on);
    await this.restore(on);
    const watches = await this.ensureWatches(store);
    await this.claims.refresh().catch(() => {});
    const rules = await this.rules();
    pass.check();
    const opted = optedIn(watches, this.claims.claimed());
    this.opted = opted;
    const { scope } = this;
    const now = this.now();
    const gathered: Gathered = { changed: new Map(), base: new Map(), pending: new Map() };
    this.polls++;
    /** Nothing moves on the inbox until the rows are saved: a throw midway leaves the next poll to re-find the same messages. */
    const moved: Cursors = { sinceTs: this.sinceTs ?? (await store.latestTs()) ?? toSlackTs(new Date(now.getTime() - FIRST_LOOKBACK_MS)), channels: new Map() };
    const cursorOf = (id: string) => moved.channels.get(id) ?? this.cursors.get(id);
    const began = toSlackTs(now);
    /** Where a channel with no cursor starts: a day back, or where the last whole read began when that is longer ago. */
    const lookback = toSlackTs(new Date(now.getTime() - FIRST_LOOKBACK_MS));
    const floor = this.readTo !== null && compareTs(this.readTo, lookback) < 0 ? this.readTo : lookback;
    const flagged = [...this.dirty];
    const reactions = this.queued.slice();

    const ingest = async (incoming: IncomingMessage, raw: { text: string; author: SlackItem["author"]; files?: RawMessage["files"]; editedTs?: string | null }) => {
      const verdict = applyRules(
        {
          author: raw.author,
          text: incoming.text,
          channel: incoming.channel,
          mentionsMe: mentionsUser(raw.text, me.id),
          isOwn: raw.author.id === me.id,
          matched: incoming.matched,
          watches,
        },
        rules,
        now,
      );
      if (verdict.drop) return;
      let existing = gathered.changed.get(incoming.id);
      if (!existing) {
        existing = (await store.item(incoming.id)) ?? undefined;
        if (!gathered.base.has(incoming.id)) gathered.base.set(incoming.id, existing ?? null);
      }
      const folded = fold(existing ?? null, incoming, now);
      const { retriage } = folded;
      let item = workspace && folded.item.workspace !== workspace.id ? { ...folded.item, workspace: workspace.id } : folded.item;
      if (incoming.kind !== "reaction") {
        const message = canonicalMessageOf(
          { ts: incoming.slackTs, user: raw.author.id, botId: null, text: raw.text, subtype: null, threadTs: incoming.threadTs, replyCount: 0, latestReply: null, files: raw.files, editedTs: raw.editedTs },
          { channel: incoming.channel, author: raw.author, permalink: incoming.permalink, text: incoming.text },
        );
        const conversation = foldMessage(item.conversation ?? emptyConversation(incoming.channel, this.claims.repoOf(incoming.channel.id)), message, screen(raw.text));
        const repo = this.claims.repoOf(incoming.channel.id);
        const placed = conversation.repo === repo ? conversation : { ...conversation, repo };
        if (placed !== item.conversation) item = { ...item, conversation: placed };
      }
      if (retriage) gathered.pending.set(incoming.id, { floor: verdict.floor, settled: verdict.triage });
      if (retriage || item !== existing) gathered.changed.set(incoming.id, item);
    };

    // 1. Mentions, through search, since the last poll's newest hit.
    const since = moved.sinceTs;
    let cursor: string | undefined;
    for (let page = 0; page < (scope === "all" ? SEARCH_PAGES : 0); page++) {
      const found = await slack.searchMentions(me.id, since, cursor);
      for (const hit of found.hits) {
        if (compareTs(hit.ts, moved.sinceTs) > 0) moved.sinceTs = hit.ts;
        const channel = await this.channelOf(hit.channel.id, hit.channel.name, on);
        if (rules.muted.includes(channel.id.toLowerCase()) || rules.muted.includes(channel.name.toLowerCase())) continue;
        const threadTs = /[?&]thread_ts=(\d+\.\d+)/.exec(hit.permalink)?.[1] ?? null;
        const author = await this.authorOf(hit.user, null, on);
        await ingest(
          {
            id: this.idOf(channel.id, threadTs ?? hit.ts),
            kind: "mention",
            channel,
            author,
            text: await this.plain(hit.text, on),
            threadTs: threadTs === hit.ts ? null : threadTs,
            context: [],
            permalink: hit.permalink,
            ts: slackTsToDate(hit.ts).toISOString(),
            slackTs: hit.ts,
            matched: ["me", ...matchWatches(hit.text, channel.id, watches)],
          },
          { text: hit.text, author },
        );
      }
      if (!found.nextCursor) break;
      cursor = found.nextCursor;
    }

    // 2. DMs, every poll; 3. channels the socket flagged, plus a rotating slice of the rest.
    const sweep = async (conv: Conversation) => {
      const oldest = cursorOf(conv.id) ?? floor;
      const messages = await slack.history(conv.id, oldest, HISTORY_PAGE);
      // A channel that filled up while this workspace could not be read is read to its end.
      for (let page = 1; page < HISTORY_PAGES && messages.length === page * HISTORY_PAGE; page++) messages.push(...(await slack.history(conv.id, messages.at(-1)!.ts, HISTORY_PAGE)));
      pass.check();
      this.sweptAt.set(conv.id, now.getTime());
      for (const m of messages) {
        if (compareTs(m.ts, cursorOf(conv.id) ?? oldest) > 0) moved.channels.set(conv.id, m.ts);
        if (!MESSAGE_SUBTYPES.has(m.subtype)) continue;
        if (m.threadTs && m.threadTs !== m.ts && m.subtype !== "thread_broadcast") continue;
        const isDm = conv.kind === "dm" || conv.kind === "mpim";
        const mention = mentionsUser(m.text, me.id);
        const keys = matchWatches(m.text, conv.id, watches);
        // A channel a repository claims is opted in without a watch: its messages are the conversation machine's to read.
        if (scope !== "all" && !isDm && opted.has(conv.id) && !keys.some((k) => k.startsWith("channel:"))) keys.push(`channel:${conv.id}`);
        const matched = isDm ? ["dm"] : [...(mention ? ["me"] : []), ...keys];
        if (matched.length === 0) continue;
        const author = await this.authorOf(m.user, m.botId, on);
        if (author.id === me.id) continue;
        const channel = isDm ? await this.channelOf(conv.id, conv.name, on) : { id: conv.id, name: conv.name, kind: conv.kind, ...(conv.external === undefined ? {} : { external: conv.external }) };
        const kind: SlackItem["kind"] = isDm ? "dm" : mention ? "mention" : author.isBot ? "automated" : "watch";
        const threadTs = m.threadTs && m.threadTs !== m.ts ? m.threadTs : null;
        const id = this.idOf(conv.id, threadTs ?? m.ts);
        await ingest(
          {
            id,
            kind,
            channel,
            author,
            text: await this.plain(m.text, on),
            threadTs,
            context: [],
            permalink: await slack.permalink(conv.id, m.ts).catch(() => ""),
            ts: slackTsToDate(m.ts).toISOString(),
            slackTs: m.ts,
            matched,
          },
          { text: m.text, author, files: m.files, editedTs: m.editedTs },
        );
      }
    };
    if (scope === "all") for (const dm of await slack.conversations(["im", "mpim"])) await sweep(dm);
    const listed = (await this.listChannels(on)).filter((c) => inConversationScope(c, opted, scope));
    // An opted-in DM or group DM is in no channel list: it is swept by its own id.
    const extra: ChannelInfo[] = [];
    if (scope !== "all") for (const id of opted) if (!listed.some((c) => c.id === id)) extra.push(await this.channelOf(id, id, on));
    const channels = [...listed, ...extra];
    const due = channels.filter((c) => flagged.includes(c.id));
    if (scope !== "all" || this.polls % SWEEP_EVERY === 1) {
      const rest = channels.filter((c) => !due.includes(c)).sort((a, b) => (this.sweptAt.get(a.id) ?? 0) - (this.sweptAt.get(b.id) ?? 0));
      due.push(...rest.slice(0, Math.max(0, SWEEP_BUDGET - due.length)));
    }
    for (const channel of due) await sweep({ id: channel.id, name: channel.name, kind: channel.kind, ...(channel.external === undefined ? {} : { external: channel.external }) });

    // 4. Reactions the socket queued.
    for (const reaction of reactions) {
      const channel = await this.channelOf(reaction.channel.id, reaction.channel.name, on);
      const author = await this.authorOf(reaction.author.id, null, on);
      const permalink = await slack.permalink(channel.id, rootTsOf(reaction.id)).catch(() => "");
      await ingest({ ...reaction, channel, author, text: screen(`${reaction.text} from @${author.name}`).text, permalink }, { text: "", author });
    }

    // 5. Threads you are in that moved: replies counted, your own reply noticed, context refreshed.
    const stored = await store.items(new Date(now.getTime() - KEEP_DONE_MS));
    // Edits and deletions the socket announced: applied to the message they name, wherever its thread is held.
    const edits = this.edits.slice();
    for (const edit of edits) {
      const holder = [...gathered.changed.values(), ...stored].find((r) => r.conversation?.history.some((m) => m.id === edit.id));
      if (!holder) continue;
      if (!gathered.base.has(holder.id)) gathered.base.set(holder.id, stored.find((r) => r.id === holder.id) ?? null);
      const text = edit.deleted ? undefined : await this.plain(edit.text ?? "", on);
      const edited = await this.followEdit(holder, edit.id, { text, editedAt: edit.at, deleted: edit.deleted }, gathered);
      if (edited !== holder) gathered.changed.set(holder.id, edited);
    }
    const tracked = [...new Map([...stored, ...gathered.changed.values()].map((row) => [row.id, gathered.changed.get(row.id) ?? row])).values()]
      .filter((row) => row.kind !== "reaction" && now.getTime() - new Date(row.ts).getTime() <= THREAD_WINDOW_MS && inConversationScope(row.channel, opted, scope))
      .sort((a, b) => compareTs(b.slackTs, a.slackTs))
      .slice(0, TRACKED_THREADS);
    for (const row of stored) if (!gathered.base.has(row.id)) gathered.base.set(row.id, row);
    for (const row of tracked) {
      const threadTs = row.threadTs ?? rootTsOf(row.id, row.slackTs);
      let replies: RawMessage[];
      try {
        replies = await slack.replies(row.channel.id, threadTs, threadTs);
      } catch (error) {
        console.warn(`slack inbox: replies of ${row.id}: ${messageOf(error)}`);
        continue;
      }
      let conv = row.conversation ?? emptyConversation(row.channel);
      const rootId = `${row.channel.id}:${threadTs}`;
      for (const r of replies) {
        const id = `${row.channel.id}:${r.ts}`;
        const author = await this.authorOf(r.user, r.botId, on);
        const held = conv.history.find((m) => m.id === id);
        if (!held) {
          const text = await this.plain(r.text, on);
          conv = foldMessage(conv, canonicalMessageOf(r, { channel: row.channel, author, permalink: "", text }), screen(r.text));
        } else if (r.editedTs && held.editedAt !== slackTsToDate(r.editedTs).toISOString()) {
          const edited = await this.followEdit({ ...row, conversation: conv }, id, { text: await this.plain(r.text, on), editedAt: slackTsToDate(r.editedTs).toISOString() }, gathered);
          conv = edited.conversation!;
          if (edited.text !== row.text) row.text = edited.text;
        }
      }
      // A stored reply Slack no longer returns was deleted.
      const present = new Set(replies.map((r) => `${row.channel.id}:${r.ts}`));
      for (const m of conv.history) {
        if (m.id === rootId || m.deleted || present.has(m.id) || compareTs(m.ts, threadTs) <= 0) continue;
        const edited = await this.followEdit({ ...row, conversation: conv }, m.id, { editedAt: now.toISOString(), deleted: true }, gathered);
        conv = edited.conversation!;
        if (edited.text !== row.text) row.text = edited.text;
      }
      const base = conv !== row.conversation ? { ...row, conversation: conv } : row;
      if (replies.length === 0) {
        if (base !== row) gathered.changed.set(row.id, base);
        continue;
      }
      const latest = replies.at(-1)!;
      const before = replies.filter((r) => compareTs(r.ts, row.slackTs) < 0).slice(-3);
      const context: SlackItem["context"] = [];
      for (const r of before) context.push({ ts: r.ts, user: await this.authorOf(r.user, r.botId, on), text: await this.plain(r.text, on) });
      // A reply addressed to you after the latest folded message is a new ask: fold it.
      const asks = replies.filter((r) => compareTs(r.ts, row.slackTs) > 0 && r.user !== me.id && (mentionsUser(r.text, me.id) || matchWatches(r.text, row.channel.id, watches).length > 0 || row.kind === "dm"));
      let current = base;
      for (const ask of asks) {
        const author = await this.authorOf(ask.user, ask.botId, on);
        const folded = fold(current, { ...current, author, text: await this.plain(ask.text, on), ts: slackTsToDate(ask.ts).toISOString(), slackTs: ask.ts, matched: [...(mentionsUser(ask.text, me.id) ? ["me"] : []), ...matchWatches(ask.text, row.channel.id, watches), ...(row.kind === "dm" ? ["dm"] : [])], context }, now);
        current = folded.item;
        if (folded.retriage) gathered.pending.set(row.id, { floor: null, settled: null });
      }
      const moved = touch(current, { replies: replies.length, latestIsYours: latest.user === me.id, context }, now);
      if (moved.retriage && !gathered.pending.has(row.id)) gathered.pending.set(row.id, { floor: null, settled: null });
      if (moved.item !== row || base !== row) gathered.changed.set(row.id, moved.item);
    }

    // 6. Settle what the rules decided and queue the rest for the pack; 7. persist. The pack's
    //    verdicts land in a later publish, so a poll never waits on the container.
    this.settle(gathered);
    const rows: SlackItemRow[] = [];
    for (const row of gathered.changed.values()) {
      // The poll took a while: what you did to the row meanwhile (done, snooze, a priority) outlives it.
      const merged = await this.mergeActions(row, gathered.base.get(row.id) ?? null, store);
      rows.push({ ...merged, linked: { ...merged.linked, pr: this.options.linkPr(prUrlsIn(merged.text)) ?? merged.linked.pr } });
    }
    await store.save(rows);
    pass.check();
    this.sinceTs = moved.sinceTs;
    for (const [id, ts] of moved.channels) this.cursors.set(id, ts);
    this.readTo = began;
    if (workspace) await pass.guard(workspace.states).saveCursors(workspace.id, { sinceTs: this.sinceTs, readToTs: this.readTo, channels: Object.fromEntries(this.cursors), polledAt: now });
    for (const id of flagged) this.dirty.delete(id);
    this.queued.splice(0, reactions.length);
    this.edits.splice(0, edits.length);
  }

  /**
   * The row as the poll wants it, with your actions since the poll read it kept: when the
   * store's row differs from `base`, only what the poll owns (text, times, replies, context,
   * match reasons, triage) lands on it; a hand-set priority stays on top of a new triage.
   */
  private async mergeActions(polled: SlackItemRow, base: SlackItemRow | null, store: SlackStore): Promise<SlackItemRow> {
    const fresh = await store.item(polled.id);
    if (!fresh || JSON.stringify(fresh) === JSON.stringify(base)) return polled;
    return {
      ...fresh,
      text: polled.text,
      author: polled.author,
      ts: polled.ts,
      slackTs: polled.slackTs,
      permalink: polled.permalink,
      context: polled.context,
      matched: polled.matched,
      count: polled.count,
      replies: polled.replies,
      youReplied: fresh.youReplied || polled.youReplied,
      triage: polled.triage ? this.keepOverride(fresh.triage, polled.triage) : fresh.triage,
    };
  }

  /** Rules-settled items get their triage now; the others wait for the pack, floor remembered. */
  private settle(gathered: Gathered): void {
    for (const [id, { floor, settled }] of gathered.pending) {
      const row = gathered.changed.get(id);
      if (!row) continue;
      if (settled) {
        gathered.changed.set(id, { ...row, triage: this.keepOverride(row.triage, settled) });
        continue;
      }
      if (this.chain(row)) {
        // The thread must be quiet for the debounce; a message that mentions the person does not wait. A held item is picked up by the timer or the minute tick.
        const seconds = this.claims.configOf(row.channel.id).conversation.debounce_seconds;
        const hold = !row.matched.includes("me") && !threadQuiet(row.ts, this.now(), seconds);
        this.triageQueue.set(id, { floor, failures: 0, notBefore: hold ? new Date(row.ts).getTime() + seconds * 1000 : 0 });
        continue;
      }
      if (!this.options.triager) {
        if (!this.warnedNoTriager) console.warn("slack inbox: no triager (agents off, or no credential or runner image): items are listed without triage");
        this.warnedNoTriager = true;
        continue;
      }
      // A new message resets the retry clock: the item is worth a fresh try.
      this.triageQueue.set(id, { floor, failures: 0, notBefore: 0 });
    }
  }

  /** Whether the Conversation Machine's chain handles this item: it is there and the conversation's repository has `auto` off (the default). */
  private chain(row: SlackItemRow): boolean {
    return !!this.options.assessor && this.claims.configOf(row.channel.id).conversation.auto !== "on";
  }

  /** The VIP rule of the rules file, for the enrichment's author profile. */
  isVip(author: { id: string; name: string }): boolean {
    return this.lastRules ? vipOf(this.lastRules, { ...author, isBot: false }) : false;
  }

  /**
   * Starts a triage run when items are ready and none is in flight; the next one starts when
   * it ends. Items waiting out a retry delay are left for a timer (or the next poll).
   */
  private kickTriage(): void {
    if (this.triaging || this.triageQueue.size === 0 || this.stopped) return;
    const now = this.now().getTime();
    const ready = new Map([...this.triageQueue].filter(([, entry]) => entry.notBefore <= now));
    if (ready.size === 0) {
      if (this.retryTimer) return;
      const earliest = Math.min(...[...this.triageQueue.values()].map((entry) => entry.notBefore));
      this.retryTimer = setTimeout(() => {
        this.retryTimer = undefined;
        this.kickTriage();
      }, Math.max(0, earliest - now));
      this.retryTimer.unref();
      return;
    }
    for (const id of ready.keys()) this.triageQueue.delete(id);
    const done = new Set<string>();
    this.triaging = this.track(this.drainTriage(ready, this.during(this.loops), done))
      .catch((error: unknown) => {
        if (!isFenced(error)) return console.warn(`slack inbox: triage failed: ${messageOf(error)}`);
        // Stopped meanwhile: what has no verdict waits for the next start, or for the new credential.
        for (const [id, entry] of ready) if (!done.has(id) && !this.triageQueue.has(id)) this.triageQueue.set(id, entry);
      })
      .finally(() => {
        this.triaging = null;
        this.kickTriage();
      });
  }

  /** One pack run over the items given. A run that produced nothing re-queues them with backoff; past the last retry they stay untriaged. */
  private async drainTriage(queued: Map<string, { floor: SlackPriority | null; failures: number; notBefore: number }>, on: Run, done: Set<string>): Promise<void> {
    const { pass, store } = on;
    const triager = this.options.triager ? pass.guard(this.options.triager) : null;
    if (queued.size === 0) return;
    const rows = new Map<string, SlackItemRow>();
    for (const id of queued.keys()) {
      const row = await store.item(id);
      if (row) rows.set(id, row);
    }
    if (rows.size === 0) return;
    // The new chain: one typed call per conversation, the priority in code. A failed call retries on the clock and leaves triage as it was.
    for (const [id, row] of [...rows]) {
      if (!this.chain(row)) continue;
      rows.delete(id);
      const entry = queued.get(id)!;
      let out: Assessed;
      try {
        out = await pass.guard(this.options.assessor!).assess(row);
      } catch (error) {
        if (pass.ended) pass.check();
        console.warn(`slack inbox: conversation assess failed for ${id}: ${messageOf(error)}`);
        const delay = TRIAGE_RETRY_MS[entry.failures];
        if (delay !== undefined) this.triageQueue.set(id, { ...entry, failures: entry.failures + 1, notBefore: this.now().getTime() + delay });
        continue;
      }
      const fresh = await store.item(id);
      if (!fresh) continue;
      const conversation = fresh.conversation ?? emptyConversation(fresh.channel);
      const kept = conversation.classification?.by === "person" ? conversation.classification : out.classification;
      let relation = conversation.relation?.by === "person" ? conversation.relation : out.relation;
      let linked = fresh.linked;
      let triage = withFloor(this.keepOverride(fresh.triage, out.triage), entry.floor);
      const previous = conversation.relation;
      // The draft is asked before any action runs: a failed run retries the chain, and no action has run yet to run twice.
      let draftText: string | null = null;
      if (relation && relation.type !== "ask" && this.options.drafter) {
        const me = await this.whoAmI(on).catch(() => null);
        const quiet = me !== null && humansActive(conversation.history, me.id, this.now(), this.claims.configOf(fresh.channel.id).conversation.active_minutes);
        let refused: string | null = null;
        if (!quiet) {
          try {
            draftText = await pass.guard(this.options.drafter).draft({ ...fresh, triage, conversation: { ...conversation, classification: kept, relation, shortlist: out.shortlist } }, (why) => void (refused = why));
          } catch (error) {
            pass.check();
            console.warn(`slack inbox: conversation draft failed for ${id}: ${messageOf(error)}`);
            const delay = TRIAGE_RETRY_MS[entry.failures];
            if (delay !== undefined) this.triageQueue.set(id, { ...entry, failures: entry.failures + 1, notBefore: this.now().getTime() + delay });
            continue;
          }
        }
        if (draftText && triage) triage = { ...triage, draft: draftText };
        if (refused && triage) triage = { ...triage, why: `${triage.why}; ${refused}` };
      }
      // An action that began is finished and its item kept, whatever is stopped meanwhile: otherwise it would run again.
      pass.check();
      let acted = false;
      if (relation && relation.type !== "ask" && this.options.actions) {
        if (previous?.applied && previous.type === relation.type && previous.target === relation.target) relation = { ...relation, applied: previous.applied };
        else if (!relation.applied) {
          acted = true;
          try {
            if (previous) await this.options.actions.undo(previous, relation);
            // The action reads the classification it was assessed with (a backlog item is created from its scores), not the one the row held before this run.
            const done = await this.options.actions.apply({ ...fresh, conversation: { ...conversation, classification: kept, relation, shortlist: out.shortlist } }, relation);
            relation = done.relation;
            if (done.taskId) linked = { ...linked, taskId: done.taskId };
            if (done.priority && triage && !triage.overridden) triage = { ...triage, priority: done.priority };
          } catch (error) {
            console.warn(`slack inbox: relation action failed for ${id}: ${messageOf(error)}`);
          }
        }
      }
      const stored: SlackItemRow = { ...fresh, linked, triage, conversation: { ...conversation, classification: kept, relation, shortlist: out.shortlist } };
      await (acted ? this.options.store : store).save([stored]);
      done.add(id);
      pass.check();
      this.requested([stored]);
      // The thread was assessed again: its waiting draft is replaced by the new one, or dropped.
      if (this.options.drafts) {
        const drafts = pass.guard(this.options.drafts);
        if (draftText) await drafts.open({ workspace: fresh.workspace, thread: id, channel: fresh.channel.id, threadTs: rootTsOf(id, fresh.slackTs), kind: "reply", text: draftText, cardId: relation?.type === "related_to_in_progress" ? relation.target : null, private: conversation.private, records: kept.records });
        else await drafts.supersede(id);
      }
      await this.refresh(this.snapshot.polledAt, this.snapshot.error, on);
    }
    if (!triager || rows.size === 0) return;
    const [me, watches, rules] = await Promise.all([this.whoAmI(on), store.watches(), this.rules()]);
    const toModel: TriageItem[] = [...rows.values()].map((row) => ({
      id: row.id,
      channel: row.channel.kind === "dm" ? `dm with @${row.channel.name}` : `#${row.channel.name}`,
      author: `@${row.author.name}`,
      text: row.text,
      context: row.context.map((m) => `@${m.user.name}: ${m.text}`),
      matched: row.matched,
      isBot: row.author.isBot,
      threadReplies: row.replies,
    }));
    let answers: Awaited<ReturnType<Triager["triage"]>> = new Map();
    let failed = false;
    try {
      const learned = Object.entries(rules.learned).map(([k, v]) => `- ${v.label ?? k}: ${v.direction} (${v.n})`);
      answers = await triager.triage(toModel, { me: { id: me.id, name: me.name }, notes: rules.notes, learned, vips: rules.vips, watches });
    } catch (error) {
      pass.check();
      console.warn(`slack inbox: triage failed: ${messageOf(error)}`);
      failed = true;
      if (error instanceof TriageRunError) answers = error.answers;
    }
    pass.check();
    if (failed) {
      // The container did not run (or left nothing) for these: triage stays null and they wait for a retry.
      const now = this.now().getTime();
      const dropped: string[] = [];
      for (const [id, entry] of queued) {
        if (answers.has(id)) continue;
        rows.delete(id);
        const delay = TRIAGE_RETRY_MS[entry.failures];
        if (delay === undefined) dropped.push(id);
        else this.triageQueue.set(id, { ...entry, failures: entry.failures + 1, notBefore: now + delay });
      }
      if (dropped.length > 0) console.warn(`slack inbox: giving up on triage for ${dropped.length} item(s) after ${TRIAGE_RETRY_MS.length} retries; they stay untriaged until a new message arrives`);
      if (rows.size === 0) return;
    }
    const at = this.now().toISOString();
    const skipped = (row: SlackItemRow): SlackTriage => ({
      priority: "P2",
      category: "fyi",
      expectsReply: false,
      summary: firstLine(row.text),
      why: "the model skipped it",
      draft: null,
      refs: [],
      deadline: null,
      by: "rules",
      triagedAt: at,
      overridden: false,
    });
    // The container took a while: re-read each row so the verdict lands on what you did meanwhile.
    const saved: SlackItemRow[] = [];
    for (const id of rows.keys()) {
      const row = await store.item(id);
      if (!row) continue;
      const answer = answers.get(id);
      const triage = answer ? { ...answer, refs: refsIn(row.text), by: "model" as const, triagedAt: at, overridden: false } : skipped(row);
      saved.push({ ...row, triage: withFloor(this.keepOverride(row.triage, triage), queued.get(id)?.floor ?? null) });
    }
    await store.save(saved);
    for (const row of saved) done.add(row.id);
    pass.check();
    this.requested(saved);
    await this.refresh(this.snapshot.polledAt, this.snapshot.error, on);
  }

  /** The compliance requests among freshly triaged rows go to the questionnaire job, which never blocks triage. */
  private requested(rows: SlackItemRow[]): void {
    const hook = this.options.onTriaged;
    if (!hook) return;
    for (const row of rows) {
      if (row.triage?.category !== "compliance_request") continue;
      try {
        void Promise.resolve(hook(row)).catch((error: unknown) => console.warn(`slack inbox: questionnaire for ${row.id} failed: ${messageOf(error)}`));
      } catch (error) {
        console.warn(`slack inbox: questionnaire for ${row.id} failed: ${messageOf(error)}`);
      }
    }
  }

  /** A hand-set priority outlives a re-triage. */
  private keepOverride(previous: SlackTriage | null, next: SlackTriage): SlackTriage {
    return previous?.overridden ? { ...next, priority: previous.priority, overridden: true } : next;
  }

  /**
   * An edit or a deletion applied to the message it names. When it was the thread's latest message the item's text follows it and
   * the item is triaged again (unless nothing readable is left).
   */
  private async followEdit(row: SlackItemRow, id: string, edit: { text?: string; editedAt: string; deleted?: boolean }, gathered: Gathered): Promise<SlackItemRow> {
    if (!row.conversation) return row;
    const conversation = applyEdit(row.conversation, { id, ...edit });
    if (conversation === row.conversation) return row;
    const isLatest = id === `${row.channel.id}:${row.slackTs}`;
    if (!isLatest) return { ...row, conversation };
    const text = latestText(conversation);
    if (text !== row.text && text !== "" && !gathered.pending.has(row.id)) gathered.pending.set(row.id, { floor: null, settled: null });
    return { ...row, conversation, text };
  }

  /** mrkdwn to plain text, with every mentioned user named. */
  private async plain(text: string, on: Run): Promise<string> {
    for (const [, id] of text.matchAll(/<@([A-Z0-9]+)>/g)) if (!this.names.has(id!)) await this.authorOf(id!, null, on);
    // Every path into a stored row reads text through here: a token, a card number or a key block never gets that far.
    return screen(toPlainText(text, (id) => this.names.get(id))).text;
  }

  /** The formatting of a raw message whose plain text is `plain`. A message with a secret cut out keeps none: a token split by a mark, or inside an address, must not come back through a run. */
  private runsOf(raw: string, plain: string): SlackRun[] {
    const name = (id: string) => this.names.get(id);
    if (screen(raw).secrets > 0 || toPlainText(raw, name) !== plain) return plain === "" ? [] : [{ text: plain }];
    const runs = slackRuns(raw, name);
    return screen(runs.map((r) => r.text).join("")).secrets > 0 || runs.some((r) => r.link !== undefined && screen(r.link).secrets > 0) ? [{ text: plain }] : runs;
  }

  private readonly names = new Map<string, string>();

  private async authorOf(user: string | null, botId: string | null, on: Run): Promise<SlackItem["author"]> {
    if (user) {
      try {
        const info = await on.slack.userInfo(user);
        on.pass.check();
        this.names.set(user, info.name);
        return { id: info.id, name: info.name, isBot: info.isBot };
      } catch {
        on.pass.check();
        return { id: user, name: user, isBot: false };
      }
    }
    return { id: botId ?? "app", name: "app", isBot: true };
  }

  private async channelOf(id: string, fallbackName: string, on: Run): Promise<SlackItem["channel"]> {
    try {
      const info = await on.slack.channelInfo(id);
      if (info.kind === "dm") {
        const other = await this.authorOf(info.name, null, on);
        return { id, name: other.name, kind: "dm", ...(info.external === undefined ? {} : { external: info.external }) };
      }
      const members = info.kind === "mpim" ? await this.membersOf(id, on) : undefined;
      return { id, name: info.name, kind: info.kind, ...(info.external === undefined ? {} : { external: info.external }), ...(members ? { members } : {}) };
    } catch {
      on.pass.check();
      return { id, name: fallbackName, kind: "channel" };
    }
  }

  /** Who is in a group DM; undefined where Slack does not say (a token with no such scope). */
  private async membersOf(id: string, on: Run): Promise<SlackItem["channel"]["members"]> {
    const ids = await on.slack.members(id).catch(() => null);
    on.pass.check();
    return ids ? Promise.all(ids.slice(0, MEMBERS_MAX).map(async (user) => ({ id: user, name: (await this.authorOf(user, null, on)).name }))) : undefined;
  }

  private async get(id: string): Promise<SlackItemRow> {
    const row = await this.options.store.item(id);
    if (!row) throw new NoItemError(id);
    return row;
  }

  private async saveAndPublish(row: SlackItemRow): Promise<SlackItem> {
    await this.options.store.save([row]);
    const snapshot = await this.refresh(this.snapshot.polledAt, this.snapshot.error);
    return snapshot.items.find((i) => i.id === row.id) ?? this.wire(row, this.now());
  }

  /** Keeps what an action taught (the workspace's own priors, or the machine-owned sibling of the rules file); a failure here must not fail the action. */
  private async learnFrom(row: SlackItemRow, direction: "lowered" | "raised"): Promise<void> {
    if (this.options.workspace) {
      const { key, label } = learnedKey(row);
      await this.options.workspace.states.learn(this.options.workspace.id, key, direction, label).catch((error: unknown) => console.warn(`slack inbox: could not keep a learned prior: ${messageOf(error)}`));
      return;
    }
    const path = learnedPath(this.options.rulesPath);
    try {
      const text = (await this.files.read(path)) ?? LEARNED_TEMPLATE;
      const { key, label } = learnedKey(row);
      await this.files.write(path, learn(text, key, direction, label));
    } catch (error) {
      console.warn(`slack inbox: could not update ${path}: ${messageOf(error)}`);
    }
  }

  async patch(id: string, patch: SlackItemPatch, tap: Tap): Promise<SlackItem> {
    const row = await this.get(id);
    const now = this.now().toISOString();
    let next = row;
    const was = { doneAt: row.doneAt, snoozedUntil: row.snoozedUntil, reopenedAt: row.reopenedAt };
    if (patch.done === true && !row.doneAt) {
      const teaches = !row.youReplied && !row.repliedAt;
      next = { ...next, doneAt: now, snoozedUntil: null, undo: { ...was, learned: teaches ? { key: learnedKey(row).key, direction: "lowered" } : null } };
      const ignored = this.options.drafts ? await this.options.drafts.ignore(row.id).catch(() => null) : null;
      if (ignored) {
        await this.options.truth?.outcome({ thread: row.id, draft: ignored.id, outcome: "ignored", machine: ignored.text, records: ignored.records, private: privateRow(row), ...(patch.reason ? { reason: patch.reason } : {}) }).catch(() => {});
        if (next.triage?.draft) next = { ...next, triage: { ...next.triage, draft: null } };
      }
      if (teaches) await this.learnFrom(row, "lowered");
      if (this.options.workspace ? (await this.options.workspace.rules()).markRead : this.options.markRead) {
        try {
          const on = this.during(this.taps);
          await this.whoAmI(on);
          const sender = this.sender.during(on.pass);
          await sender.mark(tap, row.channel.id, row.slackTs);
        } catch (error) {
          console.warn(`slack inbox: conversations.mark failed: ${messageOf(error)}`);
        }
      }
    } else if (patch.done === false) {
      next = { ...next, doneAt: null, reopenedAt: null, undo: null };
    }
    if (patch.snoozedUntil !== undefined && patch.snoozedUntil !== row.snoozedUntil) next = { ...next, snoozedUntil: patch.snoozedUntil, undo: patch.done === true ? next.undo : { ...was, learned: null } };
    if (patch.seen) next = { ...next, seenAt: next.seenAt ?? now };
    if (patch.kind) {
      const conversation = next.conversation ?? emptyConversation(next.channel);
      const previous = conversation.classification;
      next = {
        ...next,
        conversation: { ...conversation, classification: { ...(previous ?? { records: {} }), kind: patch.kind, confidence: 1, by: "person", at: now, verdict: "ok" } },
        ...(next.triage ? { triage: { ...next.triage, category: CATEGORY[patch.kind] ?? next.triage.category } } : {}),
      };
      await this.options.truth?.override({ thread: row.id, classification: previous ?? null, kind: patch.kind }).catch(() => {});
    }
    if (patch.priority) {
      await this.options.truth?.override({ thread: row.id, classification: row.conversation?.classification ?? null, priority: patch.priority }).catch(() => {});
      const base: SlackTriage = next.triage ?? { priority: patch.priority, category: "fyi", expectsReply: false, summary: firstLine(next.text), why: "set by hand", draft: null, refs: [], deadline: null, by: "rules", triagedAt: now, overridden: true };
      next = { ...next, triage: { ...base, priority: patch.priority, overridden: true } };
    }
    const saved = await this.saveAndPublish(next);
    if (patch.kind && next.triage?.category === "compliance_request" && row.triage?.category !== "compliance_request") this.requested([next]);
    return saved;
  }

  /** Takes back the last Done or snooze, and what it taught. A read mark in Slack and a draft it settled stay as they are. */
  async undo(id: string): Promise<SlackItem> {
    const row = await this.get(id);
    if (!row.undo) throw new NothingToUndoError(id);
    const { learned, ...was } = row.undo;
    if (learned && this.options.workspace) await this.options.workspace.states.unlearn(this.options.workspace.id, learned.key, learned.direction).catch((error: unknown) => console.warn(`slack inbox: could not take back a learned prior: ${messageOf(error)}`));
    return this.saveAndPublish({ ...row, ...was, undo: null });
  }

  /** The item's thread as Slack has it now, kept nowhere; what was stored of it, with the error, when Slack does not answer. */
  async thread(id: string): Promise<SlackThread> {
    const row = await this.get(id);
    const root = rootTsOf(row.id, row.slackTs);
    // A top-level DM is answered in the DM itself, so it has no thread: what was written around it is its thread.
    const inDm = (row.channel.kind === "dm" || row.channel.kind === "mpim") && row.threadTs === null;
    const of = { id: row.id, workspace: row.workspace ?? null, channel: row.channel, threadTs: inDm ? null : root };
    const on = this.during(this.taps);
    const { slack } = on;
    try {
      const me = await this.whoAmI(on);
      const read = await slack.thread(row.channel.id, root);
      const raw = new Map(read.messages.map((m) => [m.ts, m]));
      if (inDm) for (const m of await slack.history(row.channel.id, toSlackTs(new Date(new Date(row.ts).getTime() - DAY_MS)), HISTORY_PAGE)) raw.set(m.ts, m);
      const sorted = [...raw.values()].sort((a, b) => compareTs(a.ts, b.ts));
      const long = sorted.length > THREAD_MESSAGES;
      const shown = long ? [sorted[0]!, ...sorted.slice(1 - THREAD_MESSAGES)] : sorted;
      const messages: SlackThreadMessage[] = [];
      for (const m of shown) {
        const author = await this.authorOf(m.user, m.botId, on);
        const text = await this.plain(m.text, on);
        messages.push({ ts: m.ts, at: slackTsToDate(m.ts).toISOString(), author, text, runs: this.runsOf(m.text, text), files: m.files ?? [], editedAt: m.editedTs ? slackTsToDate(m.editedTs).toISOString() : null, mine: m.user === me.id });
      }
      return { ...of, messages, truncated: long || read.more, error: null };
    } catch (error) {
      const held = (row.conversation?.history ?? []).filter((m) => !m.deleted);
      const stored = held.length > 0 ? held : [{ ts: row.slackTs, author: row.author, text: row.text, attachments: [], editedAt: null }];
      return { ...of, messages: stored.map((m) => ({ ts: m.ts, at: slackTsToDate(m.ts).toISOString(), author: m.author, text: m.text, runs: m.text === "" ? [] : [{ text: m.text }], files: m.attachments, editedAt: m.editedAt, mine: m.author.id === this.me?.id })), truncated: false, error: messageOf(error) };
    }
  }

  async relate(id: string, input: SlackRelationInput): Promise<SlackItem> {
    const row = await this.get(id);
    const conversation = row.conversation ?? emptyConversation(row.channel);
    const entry = input.target === undefined ? undefined : (conversation.shortlist ?? []).find((e) => e.id === input.target);
    const related = input.relation === "related_to_in_progress" || input.relation === "related_to_backlog";
    if (related && input.target === undefined) throw new BadRelationError("a related thread needs a target");
    if (!related && input.target !== undefined) throw new BadRelationError("this relation takes no target");
    if (related && !entry) throw new BadRelationError("target is not among the thread's candidates");
    if (entry && (input.relation === "related_to_backlog") !== (entry.kind === "backlog")) throw new BadRelationError("target does not match the relation");
    const now = this.now().toISOString();
    const record = conversation.relation?.record ?? conversation.classification?.records.relation;
    const relation = { type: input.relation, target: entry?.id ?? null, confidence: 1, by: "person" as const, at: now, ...(record ? { record } : {}), ...(entry?.otherSource ? { otherSource: entry.otherSource } : {}) };
    await this.options.truth?.relation?.({ thread: row.id, record: record ?? null, relation: input.relation, slot: entry?.slot ?? null }).catch(() => {});
    // A person's say runs the action too (a tap authorises it): what the machine's relation raised is taken back first.
    let stored: ConversationRelation = relation;
    let linked = row.linked;
    let triage = row.triage;
    if (this.options.actions) {
      if (conversation.relation) await this.options.actions.undo(conversation.relation, relation);
      const done = await this.options.actions.apply(row, relation);
      stored = done.relation;
      if (done.taskId) linked = { ...linked, taskId: done.taskId };
      if (done.priority && triage && !triage.overridden) triage = { ...triage, priority: done.priority };
    }
    return this.saveAndPublish({ ...row, linked, triage, conversation: { ...conversation, relation: stored } });
  }

  async reply(id: string, text: string, tap: Tap, nudge = false, seen?: { id: string; hash: string }): Promise<SlackItem> {
    // The client of the click: a credential replaced from here on ends it, so neither token sends what was meant for the other.
    const on = this.during(this.taps);
    const row = await this.get(id);
    // Nothing that looks like a secret is sent, typed or drafted; a draft sent as drafted must still equal its own `postableDraft()`.
    const waiting = this.options.drafts ? await this.options.drafts.waiting(row.id) : null;
    if (carriesSecret(text)) throw new SlackRefusedError("the text carries something shaped like a secret, so it was not sent");
    // The same rule that wrote the draft (`postableDraft`): the card's own PR link, as the machine supplies it now, may stand whole; any other address makes it unsafe.
    // A file name already in the stored text was screened when the draft was written (against the docs the machine supplied), so it is read as such here.
    if (waiting && text === waiting.text) {
      const given = waiting.cardId && this.options.cardAddress ? await this.options.cardAddress(waiting.cardId).catch(() => null) : null;
      if (postableDraft(text, given ? [given] : [], domainTokens(text)) !== text) throw new SlackRefusedError("the draft is not safe to send as it stands");
    }
    // The tap's claim comes before Slack is called: the waiting draft is `posting` under the thread's lock with the hash of the text the person saw,
    // so a second tap in flight finds none to claim and posts nothing.
    const drafts = this.options.drafts;
    if (drafts && (await drafts.inFlight(row.id))) throw new SlackRefusedError("this draft is already being sent");
    // A claim needs the id and the hash of the draft the person saw. A reply without them, or with another draft's, is the person's own text: posted, and no draft is settled or labelled.
    const matches = !!(drafts && waiting && seen && seen.id === waiting.id && seen.hash === draftHash(waiting.text));
    const claimed = matches ? await drafts!.claim(row.id, text, seen) : null;
    if (matches && !claimed) throw new SlackRefusedError("this draft is already being sent");
    // The draft's text was flattened and its `<` escaped when it was written; typed text is escaped here, a draft sent as drafted only for what is left.
    const outward = claimed && text === claimed.text ? escapeMrkdwn(text.replace(/&lt;/g, "<").replace(/&gt;/g, ">")) : escapeMrkdwn(text);
    // The thread is the item's own ts (the root of a collapsed thread, not its latest message);
    // a top-level DM is answered in the DM itself.
    const isDm = row.channel.kind === "dm" || row.channel.kind === "mpim";
    const threadTs = isDm && row.threadTs === null ? undefined : rootTsOf(row.id, row.slackTs);
    // What you typed is escaped so it cannot open a mention or a link; the nudge's mention is built here, by id.
    try {
      if (this.options.workspace) await this.whoAmI(on);
      const sender = this.sender.during(on.pass);
      await sender.postMessage(tap, row.channel.id, `${nudge ? `<@${row.author.id}> ` : ""}${outward}`, threadTs);
    } catch (error) {
      if (claimed && !outcomeUnknown(error)) await drafts!.release(claimed.id).catch(() => {});
      throw error;
    }
    // The message went out: it stays posted whatever fails below, and a caller is never told to send it again.
    return this.settleReply(row, text, claimed).catch((error: unknown) => Promise.reject(new SentNotRecordedError(messageOf(error))));
  }

  private async settleReply(sent: SlackItemRow, text: string, claimed: DraftRow | null): Promise<SlackItem> {
    let row = sent;
    const { drafts } = this.options;
    const now = this.now();
    // The claimed draft is settled by what was sent.
    if (claimed && drafts) {
      const settled = await drafts.finish(claimed.id, text).catch(() => null);
      if (settled) {
        await this.options.truth?.outcome({ thread: row.id, draft: settled.draft.id, outcome: settled.outcome, machine: settled.draft.original ?? settled.draft.text, person: text, records: settled.draft.records, private: privateRow(row) }).catch(() => {});
        if (row.triage?.draft) row = { ...row, triage: { ...row.triage, draft: null } };
      }
    }
    if (now.getTime() - new Date(row.arrivedAt).getTime() < HOUR_MS) await this.learnFrom(row, "raised");
    return this.saveAndPublish({ ...row, doneAt: now.toISOString(), youReplied: true, repliedAt: now.toISOString(), snoozedUntil: null, undo: null });
  }

  async toTask(id: string, input: SlackTaskInput, _tap: Tap): Promise<TaskRow> {
    const row = await this.get(id);
    if (row.linked.taskId && (await this.options.findTask(row.linked.taskId))) throw new AlreadyTaskError(id, row.linked.taskId);
    if (input.repo !== undefined && (input.repoPath ?? null) !== null) throw new BadTaskRepoError();
    let repoPath = input.repoPath ?? null;
    if (input.repo !== undefined) {
      const slug = input.repo.replace(/^github\.com\//, "");
      repoPath = (await this.options.resolveRepo?.(slug)) ?? null;
      // A ticket in no repository, when one was named, is not what was asked for.
      if (repoPath === null) throw new NoCheckoutError(slug);
    }
    // The safety screen reads the title and the text that the card carries, as the card carries them. Slack has no ticket row to hold.
    // A hold makes no card, and the tap gets fixed words, never model text.
    // By design, this screen does not cover `slack_triage` and the conversation packs. They read Slack text before any tap. RFC 0012 covers what becomes a card, not what the machine reads to rank a message.
    const screen = async (title: string, description: string): Promise<void> => {
      if (!this.options.screen) return;
      const screened = await this.options.screen.screen(ticketOfText({ key: `slack:${row.channel.id}:${row.slackTs}`, title, description }), null);
      if (screened.verdict !== "safe") throw new HeldSafetyError(row.id, "held: the message may carry instructions for the agent");
    };
    const where = row.channel.kind === "dm" ? `DM with @${row.channel.name}` : `#${row.channel.name}`;
    // A conversation the machine classified, or a private one, becomes a card from `candidateOf`: the thread masked and capped, and for a private one no text at all.
    // The card is made here and nowhere else: a relation's action never calls `createTask`.
    // A row stored before this wave has no conversation object: it is private unless its channel is a public one, so a DM's text never enters a card.
    const stored = row.conversation ?? null;
    if ((stored && (stored.classification || stored.private)) || (!stored && row.channel.kind !== "channel")) {
      const candidate = candidateOf(row);
      const c = stored ?? emptyConversation(row.channel);
      const priority = c.classification?.priority ?? row.triage?.priority;
      const confidence = c.classification?.confidence;
      const title = input.title ?? candidate.title;
      const description = cardText(c.private ? candidate.text : `From Slack: @${row.author.name} in ${where}${row.permalink ? ` · ${row.permalink}` : ""}\n\n${candidate.text}`);
      await screen(title, description);
      const task = await this.makeTicket(row, {
        title,
        description,
        repoPath: repoPath ?? c.repo ?? null,
        source: { kind: "slack", channel: row.channel.id, ts: row.slackTs, permalink: row.permalink, ...(row.workspace ? { workspace: row.workspace } : {}) },
        reporter: { id: row.author.id, name: row.author.name, channel: "slack" },
        originMachine: "conversation",
        hints: { ...(c.classification ? { kind: c.classification.kind } : {}), ...(priority ? { urgency: priority } : {}), ...(confidence !== undefined ? { confidence } : {}) },
      });
      await this.saveAndPublish({ ...row, linked: { ...row.linked, taskId: task.id } });
      return task;
    }
    // The public branch keeps the thread as the person wrote it, with e-mail addresses and phone numbers masked (a card is read by more people than a thread).
    const context = row.context.map((m) => `> @${m.user.name}: ${maskPii(m.text).replace(/\n/g, "\n> ")}`);
    const description = [
      `From Slack: @${row.author.name} in ${where}${row.permalink ? ` · ${row.permalink}` : ""}`,
      "",
      ...(context.length > 0 ? [...context, ">"] : []),
      `> @${row.author.name}: ${maskPii(row.text).replace(/\n/g, "\n> ")}`,
    ].join("\n");
    const title = input.title ?? maskPii(row.triage?.summary ?? firstLine(row.text));
    const text = cardText(description);
    await screen(title, text);
    const task = await this.makeTicket(row, {
      title,
      description: text,
      repoPath,
      source: { kind: "slack", channel: row.channel.id, ts: row.slackTs, permalink: row.permalink, ...(row.workspace ? { workspace: row.workspace } : {}) },
      reporter: { id: row.author.id, name: row.author.name, channel: "slack" },
    });
    await this.saveAndPublish({ ...row, linked: { ...row.linked, taskId: task.id } });
    return task;
  }

  /** The one place a ticket is made from an item: through the tickets contract once it is wired, else as before. */
  private makeTicket(row: SlackItemRow, task: NewTask): Promise<TaskRow> {
    return this.options.tickets ? this.options.tickets.create({ task, by: "person", thread: { workspace: row.workspace ?? null, channel: row.channel.id, root: rootTsOf(row.id, row.slackTs), permalink: row.permalink } }) : this.options.createTask(task);
  }

  async watches(): Promise<SlackWatch[]> {
    return this.ensureWatches();
  }

  async addWatch(input: SlackWatchInput): Promise<SlackWatch> {
    let label = input.label;
    if (!label) {
      if (input.kind === "usergroup") label = `@${(await this.usergroups().catch(() => [])).find((g) => g.id === input.value)?.handle ?? input.value}`;
      else if (input.kind === "channel") label = `#${await this.options.slack.channelInfo(input.value).then((c) => c.name, () => input.value)}`;
      else if (input.kind === "broadcast") label = `@${input.value}`;
      else label = input.value;
    }
    const watch = await this.options.store.addWatch({ ...input, label });
    await this.refresh(this.snapshot.polledAt, this.snapshot.error);
    return watch;
  }

  async patchWatch(id: string, patch: SlackWatchPatch): Promise<SlackWatch> {
    const watch = await this.options.store.patchWatch(id, patch);
    if (!watch) throw new NoWatchError(id);
    await this.refresh(this.snapshot.polledAt, this.snapshot.error);
    return watch;
  }

  async deleteWatch(id: string): Promise<void> {
    const watch = (await this.options.store.watches()).find((w) => w.id === id);
    if (!watch) throw new NoWatchError(id);
    if (watch.builtin) throw new BuiltinWatchError(watch.label);
    await this.options.store.deleteWatch(id);
    await this.refresh(this.snapshot.polledAt, this.snapshot.error);
  }

  async metrics(since: Date): Promise<SlackMetrics> {
    const group = await this.metricGroup(since);
    return slackMetrics(since, [group], toWireSla(group.sla));
  }

  /** This workspace's part of the figures of several. */
  async metricGroup(since: Date): Promise<{ rows: SlackMetricRow[]; sla: SlaTargets }> {
    const [rows, { sla }] = await Promise.all([this.options.store.metricRows(since), this.rules()]);
    return { rows, sla };
  }

  /** `GET /slack/triage-runs`: the pack's runs since `since`, with the items and cost summed. */
  async triageRuns(since: Date): Promise<SlackTriageRuns> {
    const runs = await this.options.store.triageRuns(since);
    const items = runs.reduce((sum, run) => sum + run.items, 0);
    const costUsd = Math.round(runs.reduce((sum, run) => sum + (run.costUsd ?? 0), 0) * 10_000) / 10_000;
    return { since: since.toISOString(), runs, items, costUsd };
  }

  /** The ten-line morning text: what is overdue, open P0/P1, what waits on others, yesterday's response time. `publicOnly`: for a channel, so no line of a private conversation. */
  async digest(publicOnly = false): Promise<string> {
    const now = this.now();
    const { sla } = await this.rules();
    const rows = (await this.options.store.items(new Date(now.getTime() - KEEP_DONE_MS))).map((row) => ({ row, split: splitOf(row, now) }));
    const overdue = rows.filter(({ row }) => dueOf(row, now, sla).overdue).length;
    const line = (r: SlackItemRow) => `- ${r.triage?.priority ?? "P?"} #${r.channel.name} @${r.author.name}: ${r.triage?.summary ?? firstLine(r.text, 60)}`;
    const shown = publicOnly ? rows.filter(({ row }) => !privateRow(row)) : rows;
    const urgent = shown.filter(({ row, split }) => split === "needs_reply" && (row.triage?.priority === "P0" || row.triage?.priority === "P1")).map(({ row }) => row);
    const waiting = shown.filter(({ split }) => split === "waiting_on_them").map(({ row }) => row);
    const needs = rows.filter(({ split }) => split === "needs_reply").length;
    const yesterday = await this.metrics(new Date(now.getTime() - DAY_MS));
    const all = Object.values(yesterday.timeToReply).flatMap((s) => (s.median === null ? [] : [s.median]));
    const median = all.length > 0 ? Math.round(all.reduce((a, b) => a + b, 0) / all.length / 60) : null;
    const total = Object.values(yesterday.items).reduce((a, b) => a + b, 0);
    return [
      `Slack inbox · ${now.toISOString().slice(0, 10)}`,
      ...(overdue > 0 ? [`${overdue} overdue now`] : []),
      `Needs reply: ${needs} (${urgent.length} at P0/P1)`,
      ...urgent.slice(0, 4).map(line),
      `Waiting on them: ${waiting.length}`,
      ...waiting.slice(0, 2).map(line),
      `Last 24h: ${total} item(s), ${yesterday.withinHour} answered within the hour${median === null ? "" : `, median reply ${median} min`}`,
    ].join("\n");
  }

  /** Posts the digest to your own DM, or to the channel the settings name. */
  async postDigest(to: string | null = null): Promise<void> {
    // The one clock that writes: only when the operator set the digest's time (`MACHINE_SLACK_DIGEST_AT`, or `settings/slack`), and only where they said.
    const standing = standingOf({ digest: this.options.digest === true });
    if (!standing) return;
    const on = this.during(this.loops);
    const me = await this.whoAmI(on);
    const sender = this.sender.during(on.pass);
    const channel = to ?? (await sender.openDm(standing, me.id));
    await sender.postMessage(standing, channel, escapeMrkdwn(await this.digest(to !== null)));
  }

  async usergroups(): Promise<Usergroup[]> {
    const cached = this.listings.usergroups;
    if (cached && this.now().getTime() - cached.at < LISTING_TTL_MS) return cached.value;
    const on = this.during(this.taps);
    const value = await on.slack.usergroups();
    on.pass.check();
    this.listings.usergroups = { at: this.now().getTime(), value };
    return value;
  }

  async channels(): Promise<ChannelInfo[]> {
    return this.listChannels(this.during(this.taps));
  }

  private async listChannels(on: Run): Promise<ChannelInfo[]> {
    const cached = this.listings.channels;
    if (cached && this.now().getTime() - cached.at < LISTING_TTL_MS) return cached.value;
    const value = await on.slack.conversations(["public_channel", "private_channel"]);
    on.pass.check();
    this.listings.channels = { at: this.now().getTime(), value };
    return value;
  }
}
