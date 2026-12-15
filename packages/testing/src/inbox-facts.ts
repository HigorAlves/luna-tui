// Tickets, PRs and Slack items as the inbox's rules read them: the Rust board's own fixtures (inbox.rs, notify.rs, digest.rs, slack.rs).
import type { PrSplit, PullRequest, SlackItem, SlackPriority, SlackSplit, TaskState } from "@hardness/contracts";

import { type InboxFacts, type TicketFacts, noFacts } from "@hardness/domain/inbox";

type TaskPart = TicketFacts["task"];

export function ticket(id: string, state: string, over: Partial<TaskPart> & { waiting?: boolean; updated?: string; facts?: Partial<Omit<TicketFacts, "task">> } = {}): TicketFacts {
  const { waiting = false, updated = "2026-10-22T23:24:22.089Z", facts = {}, ...task } = over;
  return {
    task: {
      id,
      title: `t ${id}`,
      state: state as TaskState,
      route: "feature",
      repoPath: null,
      waitingOnYou: waiting,
      running: false,
      queued: false,
      reason: null,
      sla: null,
      gate: waiting ? { id: `gate-${id}`, state: state as TaskState, requested: {} } : null,
      jira: null,
      record: null,
      createdAt: "2026-10-22T20:00:00.000Z",
      updatedAt: updated,
      ...task,
    },
    stateSince: updated,
    lastEventAt: updated,
    actions: [],
    hold: null,
    ...facts,
  };
}

export function pr(split: PrSplit, over: Partial<PullRequest> = {}): PullRequest {
  return {
    repo: "acme/app", number: 12, title: "Export CSV", url: "u", author: "them", mine: false, reviewRequested: true, isDraft: false, headRef: "h", baseRef: "main", fromFork: false,
    reviewDecision: null, mergeable: "MERGEABLE", mergeState: "CLEAN", checks: { state: "none", passed: 0, total: 0, failed: [], all: [] }, unresolvedThreads: 0, split, localPath: null, task: null,
    updatedAt: "2026-10-27T09:00:00Z", createdAt: "2026-10-26T09:00:00Z", reviewRequestedAt: "2026-10-27T08:00:00Z", threadsComplete: true, actions: [], headSha: null, headCommittedAt: null, myReview: null, updatedSinceMyReview: false, nodeId: null, body: null,
    ...over,
  };
}

export function slackItem(id: string, split: SlackSplit, priority: SlackPriority | null, ts: string, over: Partial<SlackItem> = {}): SlackItem {
  return {
    id, kind: "mention", channel: { id: "C0123", name: "payments-oncall", kind: "channel" }, author: { id: "U1", name: "marta", isBot: false },
    text: "@higor checkout is returning 500s since the 14:02 deploy, can you look?", threadTs: "1730112000.0001", context: [], permalink: "p", ts, matched: ["me"], count: 1, replies: 0, youReplied: false,
    seenAt: null, doneAt: null, snoozedUntil: null, reopenedAt: null, dueAt: null, overdue: false,
    triage: priority === null ? null : { priority, category: "blocker", expectsReply: true, summary: "approve rollback", why: "w", draft: null, refs: [], deadline: null, by: "model", triagedAt: "2026-10-28T09:01:00.000Z", overridden: false },
    split, linked: { pr: null, taskId: null },
    ...over,
  };
}

export const facts = (over: Partial<InboxFacts>): InboxFacts => ({ ...noFacts(), ...over });
