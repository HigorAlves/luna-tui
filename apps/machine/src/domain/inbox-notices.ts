// What is worth telling a person, and once. A condition is something a ticket, a PR or a Slack item is in (it needs you, it is overdue). The open ones
// are kept in the database; a reading of everything is settled against them: one that was not open is entered and may be a notice, one that is gone is
// left, and one that stays says nothing (the board's rules, apps/board/src/notify.rs). A notice also carries the episode, the moment the item entered
// the condition, and is unique by it: a machine that lost count still says nothing twice. Pure.
import type { Notice, NoticeKind, SlackItem } from "@hardness/contracts";

import { type InboxFacts, type TicketFacts, lookOf, prKey, prNeedsYou, slackNeedsYou, undated } from "./inbox.ts";

export type InboxSource = "tickets" | "prs" | "slack" | "drafts" | "bases" | "mcp";

export interface Condition {
  id: string;
  source: InboxSource;
  /** Null: kept for when the item was first seen, never said. */
  notice: { kind: NoticeKind; ref: Notice["ref"]; episode: string | null; prefix?: string } | null;
  /** Kept track of and not said (quiet hours, a priority too low). */
  silent: boolean;
}

/** The open conditions by id, and when each was entered. */
export type Open = ReadonlyMap<string, Date>;

export interface NewNotice {
  kind: NoticeKind;
  ref: Notice["ref"];
  episode: string;
}

export interface Settled {
  entered: Array<{ id: string; at: Date }>;
  left: string[];
  notices: NewNotice[];
}

function ticketConditions(t: TicketFacts, now: Date): Condition[] {
  const { task } = t;
  const found: Condition[] = [];
  const say = (kind: NoticeKind, episode: string) => found.push({ id: `${kind}|${task.id}|${episode}`, source: "tickets", notice: { kind, ref: { entity: "task", id: task.id }, episode }, silent: false });
  const look = lookOf(t, now);
  const moment = task.gate?.id ?? t.stateSince ?? "";
  if (look === "needs_you") say("needs_you", moment);
  if (look === "escalated") say("escalated", moment);
  if (look === "paused") say("paused", t.stateSince ?? "");
  if (task.sla?.gate?.overdue) say("gate_overdue", task.sla.gate.since);
  if (task.sla?.stage?.overdue) say("stage_overdue", `${task.sla.stage.stage}|${t.stateSince ?? ""}`);
  return found;
}

/** Highest first: of what an item newly is in one reading, one is said. */
function slackConditions(item: SlackItem, quiet: boolean): Condition[] {
  const priority = item.triage?.priority ?? null;
  const muted = quiet && priority !== "P0";
  const of = (variant: string, episode: string | null, silent: boolean): Condition => ({ id: `slack|${item.id}|${variant}`, source: "slack", notice: { kind: "slack", ref: { entity: "slack", id: item.id }, episode, prefix: variant.split("|")[0]! }, silent });
  return [
    ...(item.reopenedAt !== null ? [of(`reopened|${item.reopenedAt}`, item.reopenedAt, muted)] : []),
    ...(item.overdue ? [of("overdue", null, muted)] : []),
    ...(slackNeedsYou(item) ? [of(item.split, null, muted || (priority !== "P0" && priority !== "P1"))] : []),
  ];
}

/** An issue of a ticket that someone moved in Jira: the event it was logged by. */
export interface JiraMove {
  taskId: string;
  eventId: string;
}

export function conditionsOf(facts: InboxFacts, { quiet, now, moves }: { quiet: boolean; now: Date; moves: readonly JiraMove[] }): Condition[] {
  return [
    ...facts.tickets.flatMap((t) => ticketConditions(t, now)),
    ...moves.map(({ taskId, eventId }): Condition => ({ id: `jira_moved|${taskId}|${eventId}`, source: "tickets", notice: { kind: "jira_moved", ref: { entity: "task", id: taskId }, episode: eventId }, silent: false })),
    ...facts.prs.filter(prNeedsYou).map((pr): Condition => ({ id: `pr|${prKey(pr)}|${pr.split}`, source: "prs", notice: { kind: "pr", ref: { entity: "pr", id: prKey(pr) }, episode: null, prefix: pr.split }, silent: false })),
    ...facts.slack.flatMap((item) => slackConditions(item, quiet)),
    ...undated(facts).map(({ key, episode, source }): Condition => ({ id: `seen|${key}|${episode}`, source, notice: null, silent: true })),
  ];
}

/** Which source a kept condition came from. */
const sourceOf = (id: string): InboxSource => {
  if (id.startsWith("pr|")) return "prs";
  if (id.startsWith("slack|")) return "slack";
  if (id.startsWith("seen|mcp:")) return "mcp";
  if (id.startsWith("seen|base:")) return "bases";
  return id.startsWith("seen|") ? "drafts" : "tickets";
};

export interface SettleOptions {
  /** A source that has not been read yet (false) enters and leaves nothing. */
  ready: Readonly<Record<InboxSource, boolean>>;
  now: Date;
  muted: readonly NoticeKind[];
  /** The sources read for the first time ever: what they hold is taken as said. */
  silent: ReadonlySet<InboxSource>;
}

/** Settles a reading against the open conditions. */
export function settle(open: Open, conditions: readonly Condition[], { ready, now, muted, silent: first }: SettleOptions): Settled {
  const current = new Map(conditions.filter((c) => ready[c.source]).map((c) => [c.id, c]));
  const entered = [...current.values()].filter((c) => !open.has(c.id));
  const said = new Set<string>();
  const notices: NewNotice[] = [];
  for (const { source, notice, silent } of entered) {
    if (!notice) continue;
    if (source === "slack") {
      if (said.has(notice.ref.id)) continue;
      said.add(notice.ref.id);
    }
    if (silent || first.has(source) || muted.includes(notice.kind)) continue;
    const moment = notice.episode ?? now.toISOString();
    notices.push({ kind: notice.kind, ref: notice.ref, episode: notice.prefix ? `${notice.prefix}|${moment}` : moment });
  }
  return { entered: entered.map((c) => ({ id: c.id, at: now })), left: [...open.keys()].filter((id) => ready[sourceOf(id)] && !current.has(id)), notices };
}
