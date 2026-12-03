// The inbox as it runs: it reads what others keep (the board, the PR and Slack pollers, the drafts, the images, the MCP logins), on what the bus says and
// by the minute, lays a person's marks over it, and makes the notices. It starts no model and writes to no service. Nothing depends on it.
import type { ApproveAllResult, Digest, InboxItem, InboxSettings, InboxSplit, InboxView, Notice, PullRequest, SlackItem, Task } from "@hardness/contracts";

import { type ComplianceDraftFacts, type BaseFacts, type InboxEntry, type InboxFacts, type InboxMark, type TicketDraftFacts, type TicketFacts, digestOf, hiddenBy, inboxCounts, inboxItems, noFacts, undated } from "@hardness/domain/inbox";
import { type InboxSource, type JiraMove, conditionsOf, settle } from "@hardness/domain/inbox";
import { TransitionError } from "@hardness/domain/tasks";
import type { InboxStore, NoticeCursor } from "./inbox-store.ts";
import { ApproverRequiredError, ConfigRebuildError, CoverageGapsError, NotReleaseOwnerError, OutsideApproverRequiredError, SameApproverError, SplitChangedError, SplitNotValidError, StaleGateError, TaskBusyError, TaskNotFoundError } from "@application/pipeline/pipeline.ts";
import { Poke } from "@application/ops/poke.ts";
import { MINUTE_MS, Ticker } from "./ticker.ts";

/** What the inbox reads, each part on its own: one that fails never blanks the others. Null: not read yet (a poller before its first poll). */
export interface InboxReader {
  tickets(): Promise<{ tickets: TicketFacts[]; moves: JiraMove[] }>;
  /** Changes whenever `tickets()` would answer with other rows, and costs much less. What is no row (an event, a clock) is not in it. */
  ticketsSignature(): Promise<string>;
  prs(): Promise<PullRequest[] | null>;
  slack(): Promise<{ items: SlackItem[]; quiet: boolean } | null>;
  drafts(): Promise<{ ticketDrafts: TicketDraftFacts[]; complianceDrafts: ComplianceDraftFacts[] }>;
  bases(): Promise<BaseFacts[]>;
  mcp(): Promise<Array<{ server: string; loggedIn: boolean }>>;
}

/** The `*.changed` messages it sends: the stream's `invalidations(bus)` is one. */
export interface InboxNews {
  inbox(): void;
  notices(): void;
}

export interface InboxDeps {
  reader: InboxReader;
  store: InboxStore;
  news: InboxNews;
  /** The stream's last `seq`. */
  lastSeq(): Promise<number>;
  /** Every ticket, for the digest. */
  digestTickets(): Promise<Array<Pick<Task, "id" | "state" | "waitingOnYou" | "updatedAt">>>;
  /** Approves the open gate if it is that one. */
  decide(taskId: string, gate: string): Promise<void>;
  settings?: () => Promise<InboxSettings>;
  now?: () => Date;
  pokeMs?: number;
  everyMs?: number;
  warn?: (line: string) => void;
}

export class NoInboxItemError extends Error {
  constructor(key: string) {
    super(`nothing waits under ${key.slice(0, 200)}`);
    this.name = "NoInboxItemError";
  }
}

export class StaleInboxRevError extends Error {
  constructor(readonly current: InboxItem) {
    super(`the item changed after that rev: it is at ${current.rev}`);
    this.name = "StaleInboxRevError";
  }
}

const SOURCES: readonly InboxSource[] = ["tickets", "prs", "slack", "drafts", "bases", "mcp"];

/** What to read: a source; the tickets only if their rows changed; or nothing, when what is kept changed in place. */
type Read = InboxSource | "tickets if changed" | "nothing";

/** What a message of the stream may have changed here. A message that is not listed changes nothing; the inbox's own are not. */
const POKED: Readonly<Record<string, readonly Read[]>> = {
  "task.updated": ["tickets if changed"], "task.deleted": ["tickets if changed"], "task.event": ["tickets if changed"], "budget.alert": ["tickets"], "budgets.changed": ["tickets"], "jira.changed": ["tickets if changed"],
  "github.prs": ["prs"], "slack.items": ["slack"], "slack.changed": ["slack"],
  "tickets.changed": ["drafts"], "compliance.changed": ["drafts"], "repos.changed": ["bases"], "credentials.changed": ["mcp"],
  "settings.changed": SOURCES,
};

/** The events that are facts of their own: they change no row. */
const FACTS: ReadonlySet<string> = new Set(["jira.moved", "budget.held"]);

/** What the inbox reads of a message of the stream. */
export interface InboxMessage {
  type: string;
  event?: { taskId: string; kind: string; at?: string };
}

/** The refusals of a decision, with the codes `POST /tasks/{id}/decision` answers them with. Built on use, not at load: the classes come through a cycle with the pipeline. */
const refusals = (): ReadonlyArray<readonly [abstract new (...args: never[]) => Error, string]> => [
  [TaskNotFoundError, "not_found"], [TransitionError, "invalid_transition"], [TaskBusyError, "task_busy"], [StaleGateError, "stale_gate"], [ApproverRequiredError, "approver_required"], [SameApproverError, "same_approver"],
  [OutsideApproverRequiredError, "outside_approver_required"], [NotReleaseOwnerError, "not_release_owner"], [CoverageGapsError, "coverage_gaps"], [SplitChangedError, "split_changed"], [SplitNotValidError, "split_not_valid"], [ConfigRebuildError, "config_changed"],
];

const messageOf = (error: unknown): string => (error instanceof Error ? error.message : String(error));

export class Inbox {
  private facts: InboxFacts = noFacts();
  private quiet = false;
  private moves: JiraMove[] = [];
  private signature: string | null = null;
  private readonly ready: Record<InboxSource, boolean> = { tickets: false, prs: false, slack: false, drafts: false, bases: false, mcp: false };
  private readonly failing = new Set<InboxSource>();
  private entries: InboxEntry[] = [];
  private shown: string | null = null;
  private running = false;
  private readonly pokes: Poke<Read>;
  private readonly ticker: Ticker;
  private readonly now: () => Date;

  constructor(private readonly deps: InboxDeps) {
    this.now = deps.now ?? (() => new Date());
    this.pokes = new Poke((sources) => this.read(sources), deps.pokeMs ?? 250, (error) => this.warn(`inbox: ${messageOf(error)}`));
    this.ticker = new Ticker(() => {
      this.pokes.poke(...SOURCES);
      void this.deps.store.prune(this.now()).catch((error: unknown) => this.warn(`inbox: ${messageOf(error)}`));
    }, deps.everyMs ?? MINUTE_MS);
  }

  /** Reads everything, then keeps it read. Notices are made only while it runs. */
  async start(): Promise<void> {
    if (this.running) return;
    this.running = true;
    this.ticker.start();
    await this.refresh();
  }

  async stop(): Promise<void> {
    this.running = false;
    this.ticker.stop();
    await this.pokes.stop();
  }

  /** A message of the stream. */
  poke({ type, event }: InboxMessage): void {
    const reads = POKED[type];
    if (!reads || !this.running) return;
    if (event && type === "task.event") {
      if (FACTS.has(event.kind)) return this.pokes.poke("tickets");
      if (event.at !== undefined) this.heard(event.taskId, event.at);
    }
    this.pokes.poke(...reads);
  }

  /** An event of a ticket is a sign of life: it is laid on what is kept, with nothing read. */
  private heard(taskId: string, at: string): void {
    const found = this.facts.tickets.find((t) => t.task.id === taskId);
    if (!found || (found.lastEventAt !== null && Date.parse(found.lastEventAt) >= Date.parse(at))) return;
    found.lastEventAt = at;
    if (this.entries.some((e) => e.key === `task:${taskId}` && e.split === "stale")) this.pokes.poke("nothing");
  }

  async view(split?: InboxSplit): Promise<InboxView> {
    // The cursor is read first: a change after it is a message the client gets.
    const seq = await this.deps.lastSeq();
    await this.current();
    const items = await this.items();
    return { items: split === undefined ? items : items.filter((item) => item.split === split), counts: inboxCounts(items), seq };
  }

  async patch(key: string, change: { snoozedUntil?: string | null | undefined; done?: boolean | undefined; seen?: boolean | undefined }, ifRev: number): Promise<InboxItem> {
    await this.current();
    const entry = this.entries.find((e) => e.key === key);
    if (!entry) throw new NoInboxItemError(key);
    const stored = (await this.deps.store.marks()).get(key);
    const kept = stored && stored.episode === entry.episode ? stored : { snoozedUntil: null, doneAt: null, seenAt: null };
    const flag = (wanted: boolean | undefined, was: Date | null) => (wanted === undefined ? was : wanted ? (was ?? this.now()) : null);
    const marked = await this.deps.store.mark(
      key,
      {
        episode: entry.episode,
        snoozedUntil: change.snoozedUntil === undefined ? kept.snoozedUntil : change.snoozedUntil === null ? null : new Date(change.snoozedUntil),
        doneAt: flag(change.done, kept.doneAt),
        seenAt: flag(change.seen, kept.seenAt),
      },
      ifRev,
    );
    if (!marked) throw new StaleInboxRevError(itemOf(entry, (await this.deps.store.marks()).get(key)));
    this.say(await this.items());
    return itemOf(entry, marked);
  }

  /** Approves each gate named, one after the other, if it is still the open one and a plain yes answers it. */
  async approveAll(split: InboxSplit, gates: ReadonlyArray<{ taskId: string; gate: string }>): Promise<ApproveAllResult[]> {
    await this.current();
    const waiting = new Map((await this.items()).filter((item) => item.kind === "ticket" && item.split === split).map((item) => [item.taskId, item]));
    const answered = new Set<string>();
    const results: ApproveAllResult[] = [];
    for (const { taskId, gate } of gates) {
      const refuse = (error: string, message: string) => results.push({ taskId, ok: false, error, message });
      const item = waiting.get(taskId);
      if (!item?.gate) refuse("not_in_split", `nothing waits for this ticket in ${split}`);
      else if (item.gate.id !== gate || answered.has(gate)) refuse("stale_gate", "the gate is not the open one");
      else if (!item.gate.together) refuse("not_together", "this gate is read and answered in its ticket");
      else {
        try {
          await this.deps.decide(taskId, gate);
          answered.add(gate);
          results.push({ taskId, ok: true });
        } catch (error) {
          refuse(refusals().find(([type]) => error instanceof type)?.[1] ?? "failed", messageOf(error));
        }
      }
    }
    return results;
  }

  async digest(since: Date | null): Promise<Digest> {
    const from = since ?? (await this.deps.store.digestSeenAt());
    return { since: from?.toISOString() ?? null, groups: digestOf(await this.deps.digestTickets(), from) };
  }

  /** Never later than now: what changes next would be lost. */
  async digestSeen(at: Date): Promise<void> {
    const now = this.now();
    await this.deps.store.digestSeen(at > now ? now : at);
  }

  notices(after: NoticeCursor | null, limit: number): Promise<Notice[]> {
    return this.deps.store.notices(after, limit);
  }

  async noticesSeen(ids: readonly string[]): Promise<void> {
    if ((await this.deps.store.noticesSeen(ids, this.now())) > 0) this.deps.news.notices();
  }

  /** What is kept is read again when nothing keeps it read, and when a poke has not run yet. */
  private current(): Promise<void> {
    return this.running ? this.pokes.flush() : this.refresh();
  }

  private refresh(): Promise<void> {
    this.pokes.poke(...SOURCES);
    return this.pokes.flush();
  }

  private async read(wanted: ReadonlySet<Read>): Promise<void> {
    const { reader } = this.deps;
    const sources = new Set<InboxSource>(SOURCES.filter((source) => wanted.has(source)));
    // Taken before the rows are: a change between the two is seen by the next poke.
    const signature = sources.has("tickets") || wanted.has("tickets if changed") ? await reader.ticketsSignature().catch(() => null) : null;
    if (wanted.has("tickets if changed") && (signature === null || signature !== this.signature)) sources.add("tickets");
    if (sources.size === 0 && !wanted.has("nothing")) return;
    const take = async <T>(source: InboxSource, from: () => Promise<T | null>, keep: (value: T) => void) => {
      if (!sources.has(source)) return;
      try {
        const value = await from();
        if (value !== null) {
          keep(value);
          this.ready[source] = true;
        }
        this.failing.delete(source);
      } catch (error) {
        // What it last said stays. The sentence is the source's own error, never an item's text.
        if (!this.failing.has(source)) this.warn(`inbox: ${source} could not be read: ${messageOf(error)}`);
        this.failing.add(source);
      }
    };
    await Promise.all([
      take("tickets", () => reader.tickets(), ({ tickets, moves }) => ((this.facts.tickets = tickets), (this.moves = moves), (this.signature = signature))),
      take("prs", () => reader.prs(), (prs) => (this.facts.prs = prs)),
      take("slack", () => reader.slack(), ({ items, quiet }) => ((this.facts.slack = items), (this.quiet = quiet))),
      take("drafts", () => reader.drafts(), ({ ticketDrafts, complianceDrafts }) => Object.assign(this.facts, { ticketDrafts, complianceDrafts })),
      take("bases", () => reader.bases(), (bases) => (this.facts.bases = bases)),
      take("mcp", () => reader.mcp(), (mcp) => (this.facts.mcp = mcp)),
    ]);
    const now = this.now();
    const made = await this.settle(now);
    const open = await this.deps.store.conditions();
    const firstSeen = new Map(undated(this.facts).flatMap(({ key, episode }) => {
      const at = open.get(`seen|${key}|${episode}`);
      return at ? [[key, at.toISOString()] as const] : [];
    }));
    this.entries = inboxItems(this.facts, now, firstSeen);
    this.say(await this.items());
    if (made > 0) this.deps.news.notices();
  }

  /** Settles what was read against the conditions that are open. While nothing runs it keeps first sights alone, so a notice is neither made nor spoiled. */
  private async settle(now: Date): Promise<number> {
    const open = await this.deps.store.conditions();
    const seen = (id: string) => id.startsWith("seen|");
    const muted = (await this.deps.settings?.())?.muted ?? [];
    // A source that was never read before, on this database, starts from what it holds.
    const known = await this.deps.store.baseline();
    const first = SOURCES.filter((source) => this.ready[source] && !known.has(source));
    const settled = settle(open, conditionsOf(this.facts, { quiet: this.quiet, now, moves: this.moves }), { ready: this.ready, now, muted, silent: new Set(first) });
    if (!this.running) return this.deps.store.settle({ entered: settled.entered.filter((e) => seen(e.id)), left: settled.left.filter(seen), notices: [], at: now });
    return this.deps.store.settle({ ...settled, at: now, baseline: first });
  }

  private async items(): Promise<InboxItem[]> {
    const marks = await this.deps.store.marks();
    const now = this.now();
    return this.entries.filter((entry) => !hiddenBy(marks.get(entry.key), entry.episode, now)).map((entry) => itemOf(entry, marks.get(entry.key)));
  }

  /** Tells the clients when the list is not the one they were last told of. */
  private say(items: InboxItem[]): void {
    const shown = JSON.stringify(items);
    if (shown === this.shown) return;
    const first = this.shown === null;
    this.shown = shown;
    if (!first || items.length > 0) this.deps.news.inbox();
  }

  private warn(line: string): void {
    (this.deps.warn ?? console.warn)(line);
  }
}

/** An item with a person's marks: those made at the episode it stands at, and the rev whatever they were made at. */
function itemOf({ episode, ...entry }: InboxEntry, mark: InboxMark | undefined): InboxItem {
  const holds = mark?.episode === episode ? mark : null;
  const iso = (at: Date | null | undefined) => at?.toISOString() ?? null;
  return { ...entry, rev: mark?.rev ?? 0, seenAt: iso(holds?.seenAt), snoozedUntil: iso(holds?.snoozedUntil), doneAt: iso(holds?.doneAt) };
}
