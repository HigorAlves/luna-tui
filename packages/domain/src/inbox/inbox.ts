// What needs a person, and why: the Rust board's rules (apps/board/src/{model.rs look_at, inbox.rs, digest.rs}), which the machine now keeps for every
// client, with what waits beside the tickets: PRs, Slack, drafts, and what the machine itself waits for. Pure: no clock, no database, no model.
//
// Where it differs from the board, on purpose:
// - Stale counts from the last event of the ticket, not from `updated_at`, which any edit moves.
// - A state that holds a stage or a gate (`awaiting_ship`, `reviewing_memory`) is in a split only while its gate is open, and a ship watch is idle.
import { GateAuto, type DigestGroup, type InboxAction, type InboxCounts, type InboxItem, InboxSplit, type PrSplit, type PullRequest, RUN_OR_GATE, type SlackItem, type Task, isTerminal } from "@hardness/contracts";

/** A running stage nobody has heard from for this long reads as stale. */
export const STALE_MS = 20 * 60_000;

/** What the rules read of a ticket and what the machine knows beside it. */
export interface TicketFacts {
  task: Pick<Task, "id" | "title" | "state" | "route" | "repoPath" | "waitingOnYou" | "running" | "queued" | "reason" | "sla" | "gate" | "jira" | "record" | "createdAt" | "updatedAt">;
  /** When it entered its state; null on rows from before that was kept. */
  stateSince: string | null;
  /** Its last event; null before the first. */
  lastEventAt: string | null;
  /** What it can be asked now, as the ticket itself says it. */
  actions: InboxAction[];
  /** A budget keeps it in the queue. */
  hold: { why: string; at: string } | null;
}

export interface TicketDraftFacts {
  ticket: string;
  id: string;
  kind: string;
  status: string;
  title: string;
  since: string | null;
  hash: string;
}
export interface ComplianceDraftFacts {
  id: string;
  kind: string;
  status: string;
  title: string;
  summary: string;
  since: string;
  hash: string;
}
/** A base image or a Dockerfile no person approved. `repo` is `owner/name` (the folder's name for one with no GitHub remote), never a path. */
export interface BaseFacts {
  repo: string;
  kind: "base" | "dockerfile";
  /** What an approval names. */
  ref: string;
  path?: string;
  changed?: boolean;
}

export interface InboxFacts {
  tickets: TicketFacts[];
  prs: PullRequest[];
  slack: SlackItem[];
  ticketDrafts: TicketDraftFacts[];
  complianceDrafts: ComplianceDraftFacts[];
  bases: BaseFacts[];
  mcp: Array<{ server: string; loggedIn: boolean }>;
}

export const noFacts = (): InboxFacts => ({ tickets: [], prs: [], slack: [], ticketDrafts: [], complianceDrafts: [], bases: [], mcp: [] });

/** An item before a person's marks are laid over it. `episode` names what it stands at: a mark made on another one does not hold. */
export type InboxEntry = Omit<InboxItem, "rev" | "seenAt" | "snoozedUntil" | "doneAt"> & { episode: string };

// --- Tickets ---------------------------------------------------------------------------------------

export type Look = "escalated" | "needs_you" | "stale" | "working" | "queued" | "paused" | "watching" | "draft" | "done" | "archived";

const lastHeard = (t: TicketFacts): string => t.lastEventAt ?? t.stateSince ?? t.task.createdAt;

export function lookOf(t: TicketFacts, now: Date): Look {
  const { task } = t;
  switch (task.state) {
    case "escalated":
      return "escalated";
    case "paused_rate_limit":
      return "paused";
    case "draft":
      return "draft";
    case "closed":
      return "done";
    case "archived":
      return "archived";
    case "pr_watch":
      return "watching";
  }
  if (task.waitingOnYou) return "needs_you";
  if (task.queued) return "queued";
  // With no gate open it watches its PR for as long as that takes.
  if (task.state === "awaiting_ship") return "watching";
  if (task.running && now.getTime() - Date.parse(lastHeard(t)) > STALE_MS) return "stale";
  return "working";
}

const APPROVE: ReadonlySet<string> = new Set(["awaiting_setup", "awaiting_approval", "awaiting_test_check", "awaiting_design", "awaiting_ship"]);
const REVIEW: ReadonlySet<string> = new Set(["awaiting_answers", "reviewing_memory"]);

/** Which split a ticket belongs to, if it needs a person at all. */
export function ticketSplit(t: TicketFacts, now: Date): "approve" | "review" | "failed" | "stale" | null {
  const { state, waitingOnYou } = t.task;
  if (!RUN_OR_GATE.has(state) || waitingOnYou) {
    if (APPROVE.has(state)) return "approve";
    if (REVIEW.has(state)) return "review";
  }
  if (state === "escalated") return "failed";
  if (state === "paused_rate_limit") return "stale";
  return lookOf(t, now) === "stale" ? "stale" : null;
}

const STATUS: Readonly<Record<string, string>> = {
  draft: "intake",
  setup: "setting up",
  awaiting_setup: "approve setup",
  awaiting_answers: "answer questions",
  awaiting_approval: "approve plan",
  awaiting_test_check: "check tests",
  awaiting_design: "sign off design",
  shipping: "opening PR",
  pr_watch: "watching PR",
  paused_rate_limit: "paused: usage limit",
  ci_watch: "ci",
  test_design: "test design",
};

/** What the ticket is doing, in words: the gate it waits at or the stage that runs. */
export function statusLabel(task: TicketFacts["task"]): string {
  const { state, route, waitingOnYou } = task;
  if (state === "awaiting_ship") return route === "review" ? "post the verdict" : waitingOnYou ? "choose ship" : "watching the PR";
  if (state === "reviewing_memory") return waitingOnYou ? "review memory" : "retro";
  return STATUS[state] ?? state;
}

/** The gates a plain yes answers, so several may be answered together (the board's `committing_kind`): a plan, a split, a ship, a release, a design. */
export function togetherGate(task: TicketFacts["task"]): boolean {
  if (!task.waitingOnYou) return false;
  if (task.state === "awaiting_approval") return task.gate?.requested.outcome === undefined || task.gate.requested.outcome === "split";
  return task.state === "awaiting_ship" || task.state === "awaiting_design";
}

function gateOf(task: TicketFacts["task"]): InboxItem["gate"] {
  if (!task.gate?.id) return null;
  const { auto, autoOff } = task.gate.requested;
  const planned = GateAuto.safeParse(auto);
  return { id: task.gate.id, auto: planned.success ? planned.data : null, autoOff: typeof autoOff === "string" ? autoOff : null, together: togetherGate(task) };
}

const priorityOf = ({ record }: TicketFacts["task"]): InboxItem["priority"] => record?.urgencyDetail?.priority ?? null;
const overdueOf = ({ sla }: TicketFacts["task"]): boolean => [sla?.gate, sla?.stage, sla?.cycle, sla?.jiraDue].some((clock) => clock?.overdue === true);

function ticketEntry(t: TicketFacts, now: Date): InboxEntry | null {
  const split = ticketSplit(t, now);
  if (split === null) return null;
  const { task } = t;
  const stale = split === "stale" && task.state !== "paused_rate_limit";
  const since = stale ? lastHeard(t) : (t.stateSince ?? task.updatedAt);
  return {
    key: `task:${task.id}`, kind: "ticket", taskId: task.id, split, title: task.title,
    why: stale ? `${statusLabel(task)}: nothing heard from it` : (task.reason ?? statusLabel(task)),
    since, overdue: overdueOf(task), priority: priorityOf(task), gate: gateOf(task), actions: t.actions,
    episode: `${split}|${task.gate?.id ?? since}`,
  };
}

const basename = (path: string): string => path.replace(/\/+$/, "").split("/").at(-1) ?? path;

/** What the machine waits for about a ticket, whatever the ticket itself waits for. */
function besideTicket(t: TicketFacts): InboxEntry[] {
  const { task, hold } = t;
  if (isTerminal(task.state)) return [];
  const found: InboxEntry[] = [];
  const base = { taskId: task.id, split: "machine" as const, title: task.title, overdue: false, priority: priorityOf(task), gate: null };
  if (hold && task.queued) {
    const why = task.repoPath ? hold.why.replaceAll(task.repoPath, basename(task.repoPath)) : hold.why;
    found.push({ ...base, key: `budget:${task.id}`, kind: "budget", why, since: hold.at, actions: [allowed("raise")], episode: "held" });
  }
  const blocked = task.jira?.blocked;
  if (blocked) {
    found.push({ ...base, key: `jira:${task.id}`, kind: "jira", title: `${task.jira!.key} ${task.title}`, why: `no transition to "${blocked.wanted}" from "${blocked.current ?? "unknown"}": ${blocked.why}`, since: blocked.at, actions: [allowed("transition")], episode: `${blocked.wanted}|${blocked.current ?? ""}` });
  }
  return found;
}

// --- Beside the tickets ----------------------------------------------------------------------------

const allowed = (id: string): InboxAction => ({ id, allowed: true, reason: null, confirm: null });
const action = (id: string, reason: string | null): InboxAction => ({ id, allowed: reason === null, reason, confirm: null });

const PR_WORDS: Readonly<Partial<Record<PrSplit, string>>> = { review_requested: "Review requested", ready_to_merge: "Ready to merge", ci_failed: "CI failed", changes_requested: "Changes requested" };
/** A PR that waits on you: every split but CI running and Mine. */
export const prNeedsYou = (pr: PullRequest): boolean => PR_WORDS[pr.split] !== undefined;
export const prKey = (pr: Pick<PullRequest, "repo" | "number">): string => `${pr.repo}#${pr.number}`;

function prEntry(pr: PullRequest): InboxEntry | null {
  const why = PR_WORDS[pr.split];
  if (why === undefined) return null;
  const asked = pr.split === "review_requested" ? pr.reviewRequestedAt : null;
  return {
    key: `pr:${prKey(pr)}`, kind: "pr", taskId: pr.task?.id ?? null, split: "pr", title: `${prKey(pr)} ${pr.title}`, why,
    since: asked ?? pr.updatedAt, overdue: false, priority: null, gate: null,
    actions: pr.actions.map((a) => action(a.action, a.reason)),
    episode: `${pr.split}|${pr.split === "review_requested" ? (asked ?? "") : (pr.headSha ?? "")}`,
  };
}

/** A Slack item that waits on you. */
export const slackNeedsYou = (item: SlackItem): boolean => item.split === "needs_reply" || item.split === "decide";
const channelLabel = ({ channel }: SlackItem): string => (channel.kind === "dm" ? "dm" : channel.kind === "mpim" ? "group dm" : `#${channel.name}`);

/** Why a key is off for this item, as the machine would refuse it (the board's `blocker`). */
function slackActions(item: SlackItem): InboxAction[] {
  const priority = item.triage?.priority ?? null;
  const step = (edge: string) => (priority === null ? "not triaged yet" : priority === edge ? `already ${edge}` : null);
  return [
    action("reply", null),
    action("done", item.split === "done" ? "already done" : null),
    action("snooze", null),
    action("ticket", item.linked.taskId !== null ? "already a ticket" : null),
    action("nudge", item.split === "waiting_on_them" ? null : "only while waiting on them"),
    action("raise_priority", step("P0")),
    action("lower_priority", step("P3")),
  ];
}

function slackEntry(item: SlackItem): InboxEntry | null {
  if (!slackNeedsYou(item)) return null;
  return {
    key: `slack:${item.id}`, kind: "slack", taskId: item.linked.taskId, split: item.split === "decide" ? "decide" : "reply",
    title: `${channelLabel(item)} @${item.author.name}`, why: item.triage?.summary || (item.text.split("\n")[0] ?? ""),
    since: item.ts, overdue: item.overdue, priority: item.triage?.priority ?? null, gate: null, actions: slackActions(item),
    episode: `${item.split}|${item.ts}`,
  };
}

const OPEN_DRAFT: ReadonlySet<string> = new Set(["waiting", "edited"]);
const DRAFT_ACTIONS = [allowed("approve"), allowed("edit"), allowed("ignore")];

/** Facts with no time of their own take the one they were first seen at. */
type Timed<T> = Omit<T, "since"> & { since: string | null };

function draftEntries(facts: InboxFacts): Array<Timed<InboxEntry>> {
  const base = { taskId: null, split: "review" as const, overdue: false, priority: null, gate: null, actions: DRAFT_ACTIONS };
  return [
    ...facts.ticketDrafts.filter((d) => OPEN_DRAFT.has(d.status)).map((d) => ({ ...base, key: `ticket_draft:${d.id}`, kind: "ticket_draft" as const, title: `${d.ticket} ${d.title}`, why: `${d.kind.replace(/_/g, " ")} draft`, since: d.since, episode: d.hash })),
    ...facts.complianceDrafts.filter((d) => OPEN_DRAFT.has(d.status)).map((d) => ({ ...base, key: `compliance_draft:${d.id}`, kind: "compliance_draft" as const, title: d.title, why: d.summary || `${d.kind.replace(/_/g, " ")} draft`, since: d.since, episode: d.hash })),
  ];
}

function machineEntries(facts: InboxFacts): Array<Timed<InboxEntry>> {
  const base = { taskId: null, split: "machine" as const, overdue: false, priority: null, gate: null, since: null };
  return [
    ...facts.bases.map((b) => ({ ...base, key: `base:${b.repo}:${b.kind}`, kind: "base" as const, title: b.repo, why: b.kind === "base" ? `${b.ref} waits for approval` : b.changed ? `${b.path ?? "Dockerfile"} changed since approval` : `${b.path ?? "Dockerfile"} waits for approval`, actions: [allowed("approve")], episode: b.ref })),
    ...facts.mcp.filter((m) => !m.loggedIn).map((m) => ({ ...base, key: `mcp:${m.server}`, kind: "mcp" as const, title: m.server, why: "not logged in", actions: [allowed("login")], episode: "logged out" })),
  ];
}

// --- The list --------------------------------------------------------------------------------------

/** Every item, oldest first: the one waiting longest is on top. `firstSeen` gives the items with no time of their own theirs, by key. */
export function inboxItems(facts: InboxFacts, now: Date, firstSeen: ReadonlyMap<string, string> = new Map()): InboxEntry[] {
  const found: Array<Timed<InboxEntry>> = [
    ...facts.tickets.flatMap((t) => [ticketEntry(t, now), ...besideTicket(t)]),
    ...facts.prs.map(prEntry),
    ...facts.slack.map(slackEntry),
    ...draftEntries(facts),
    ...machineEntries(facts),
  ].filter((entry) => entry !== null);
  return found
    .map((entry) => ({ ...entry, since: entry.since ?? firstSeen.get(entry.key) ?? now.toISOString() }))
    .sort((a, b) => Date.parse(a.since) - Date.parse(b.since) || (a.key < b.key ? -1 : 1));
}

/** The items whose own facts say no time, by what their first sight is kept under. */
export const undated = (facts: InboxFacts): Array<{ key: string; episode: string; source: "drafts" | "bases" | "mcp" }> => [
  ...draftEntries(facts).filter((e) => e.since === null).map((e) => ({ key: e.key, episode: e.episode, source: "drafts" as const })),
  ...machineEntries(facts).map((e) => ({ key: e.key, episode: e.episode, source: e.kind === "mcp" ? ("mcp" as const) : ("bases" as const) })),
];

export function inboxCounts(items: ReadonlyArray<{ split: InboxSplit }>): InboxCounts {
  const counts = { all: items.length, ...Object.fromEntries(InboxSplit.options.map((split) => [split, 0])) } as InboxCounts;
  for (const { split } of items) counts[split] += 1;
  return counts;
}

/** What a person did to an item. It holds only while the item stands at the episode it was done at. */
export interface InboxMark {
  episode: string;
  snoozedUntil: Date | null;
  doneAt: Date | null;
  seenAt: Date | null;
  rev: number;
}

/** Whether a mark keeps the item out of the list: done, or snoozed until later. */
export function hiddenBy(mark: InboxMark | undefined, episode: string, now: Date): boolean {
  if (!mark || mark.episode !== episode) return false;
  return mark.doneAt !== null || (mark.snoozedUntil !== null && mark.snoozedUntil.getTime() > now.getTime());
}

// --- The digest ------------------------------------------------------------------------------------

const GROUPS: readonly DigestGroup[] = ["shipped", "escalated", "needs_you", "closed"];

/** Where a ticket's latest change belongs, if it is worth a line. */
function groupOf({ state, waitingOnYou }: Pick<Task, "state" | "waitingOnYou">): DigestGroup | null {
  if (isTerminal(state)) return "closed";
  if (state === "escalated") return "escalated";
  if (state === "awaiting_ship" || state === "shipping" || state === "reviewing_memory") return "shipped";
  return waitingOnYou ? "needs_you" : null;
}

/** The tickets that changed after `since`, by group, newest first within one; with no `since`, every ticket with a group. A group with none is left out. */
export function digestOf(tasks: ReadonlyArray<Pick<Task, "id" | "state" | "waitingOnYou" | "updatedAt">>, since: Date | null): Array<{ group: DigestGroup; taskIds: string[] }> {
  const changed = tasks.filter((t) => since === null || Date.parse(t.updatedAt) > since.getTime()).sort((a, b) => Date.parse(b.updatedAt) - Date.parse(a.updatedAt));
  return GROUPS.map((group) => ({ group, taskIds: changed.filter((t) => groupOf(t) === group).map((t) => t.id) })).filter((g) => g.taskIds.length > 0);
}
