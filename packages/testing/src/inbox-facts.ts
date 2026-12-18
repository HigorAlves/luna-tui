// Tickets and PRs as the inbox's rules read them: the fixtures the inbox's tests share.
import type { PrSplit, PullRequest, TaskState } from "@hardness/contracts";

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

export const facts = (over: Partial<InboxFacts>): InboxFacts => ({ ...noFacts(), ...over });
