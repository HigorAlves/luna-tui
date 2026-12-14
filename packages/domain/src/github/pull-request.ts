// A pull request as the inbox shows it: the GraphQL node the host fetched, mapped to the
// board's shape and placed in one split. Pure: no I/O, so every rule is unit tested.
import type { ChecksState, PrActionState, PrCheck, PrFacts, PrMenuAction, PrReview, PrSplit, PullRequest } from "@hardness/contracts";

export type { PrFacts };

/** How many of each nested list a PR's fields read. A query for one PR can afford a hundred; the bulk one reads hundreds of PRs a call and keeps GitHub's node limit and cost low. */
export interface PrFieldLimits {
  requests: number;
  threads: number;
  contexts: number;
}

/** The fields of a PR the inbox needs, shared by the per-PR query and the bulk one so both map through `fromGraphQl` alike. */
export const prFields = ({ requests, threads, contexts }: PrFieldLimits): string => `id number title body url isDraft createdAt updatedAt baseRefName headRefName
    author{login} authorAssociation headRepository{nameWithOwner} viewerLatestReview{state submittedAt}
    reviewDecision mergeable mergeStateStatus
    reviewRequests(first:${requests}){nodes{requestedReviewer{__typename ... on User{login} ... on Team{slug}}}}
    timelineItems(itemTypes:[REVIEW_REQUESTED_EVENT],last:10){nodes{... on ReviewRequestedEvent{createdAt requestedReviewer{__typename ... on User{login} ... on Team{slug}}}}}
    reviewThreads(first:${threads}){totalCount pageInfo{hasNextPage endCursor} nodes{isResolved}}
    commits(last:1){nodes{commit{oid committedDate statusCheckRollup{state contexts(first:${contexts}){nodes{__typename
      ... on CheckRun{name status conclusion detailsUrl}
      ... on StatusContext{context state targetUrl}}}}}}}`;

/** One GraphQL query per PR: everything the inbox needs about it. Variables: owner, name, number. */
export const PR_QUERY = `query($owner:String!,$name:String!,$number:Int!){
  repository(owner:$owner,name:$name){ pullRequest(number:$number){
    ${prFields({ requests: 50, threads: 100, contexts: 100 })}
  } } }`;

export interface CheckRunNode {
  __typename: "CheckRun";
  name: string;
  status: string;
  conclusion: string | null;
  detailsUrl: string | null;
}

export interface StatusContextNode {
  __typename: "StatusContext";
  context: string;
  state: string;
  targetUrl: string | null;
}

/** The `pullRequest` object `PR_QUERY` answers with. */
export interface PrNode {
  /** The GraphQL node id; absent from older fixtures. */
  id?: string | null;
  number: number;
  title: string;
  /** Absent from older fixtures; the review pack reads it. */
  body?: string | null;
  url: string;
  isDraft: boolean;
  /** Absent from older fixtures. */
  createdAt?: string | null;
  updatedAt: string;
  baseRefName: string;
  headRefName: string;
  author: { login: string } | null;
  /** GitHub's `authorAssociation` of the PR's author; absent from older fixtures. */
  authorAssociation?: string | null;
  /** Null when the fork the head lived in was deleted. */
  headRepository: { nameWithOwner: string } | null;
  reviewDecision: PullRequest["reviewDecision"];
  mergeable: PullRequest["mergeable"];
  /** Absent from older fixtures. */
  mergeStateStatus?: PullRequest["mergeState"] | null;
  /** The latest review by the account that read the PR; absent from older fixtures. */
  viewerLatestReview?: { state: string; submittedAt: string | null } | null;
  reviewRequests: { nodes: Array<{ requestedReviewer: { login?: string; slug?: string } | null }> };
  /** When a review was asked of whom; absent from older fixtures. */
  timelineItems?: { nodes: Array<{ createdAt?: string; requestedReviewer?: { login?: string; slug?: string } | null }> } | null;
  /** `totalCount` is absent from older fixtures, which read as complete. */
  reviewThreads: { totalCount?: number; pageInfo?: { hasNextPage: boolean; endCursor: string | null }; nodes: Array<{ isResolved: boolean }> };
  commits: {
    nodes: Array<{
      commit: { oid?: string | null; committedDate?: string | null; statusCheckRollup: { state: string; contexts: { nodes: Array<CheckRunNode | StatusContextNode> } } | null };
    }>;
  };
}


const RUN_FAILED = new Set(["FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE", "STALE"]);
const STATUS_FAILED = new Set(["FAILURE", "ERROR"]);

type Verdict = "passed" | "failed" | "pending";

function verdictOf(node: CheckRunNode | StatusContextNode): { check: PrCheck; verdict: Verdict } {
  if (node.__typename === "StatusContext") {
    const state = node.state.toUpperCase();
    const verdict: Verdict = state === "SUCCESS" ? "passed" : STATUS_FAILED.has(state) ? "failed" : "pending";
    return { check: { name: node.context, state: node.state, url: node.targetUrl }, verdict };
  }
  const conclusion = (node.conclusion ?? "").toUpperCase();
  const verdict: Verdict =
    node.status.toUpperCase() !== "COMPLETED" ? "pending" : RUN_FAILED.has(conclusion) ? "failed" : "passed";
  return { check: { name: node.name, state: node.conclusion ?? node.status, url: node.detailsUrl }, verdict };
}

/** The checks rolled up: `none` when the PR has no checks at all. */
export function summarizeChecks(nodes: Array<CheckRunNode | StatusContextNode>): PullRequest["checks"] {
  let passed = 0;
  let pending = 0;
  const failed: PrCheck[] = [];
  const all: PrCheck[] = [];
  for (const node of nodes) {
    const { check, verdict } = verdictOf(node);
    all.push(check);
    if (verdict === "passed") passed++;
    else if (verdict === "failed") failed.push(check);
    else pending++;
  }
  const state: ChecksState = nodes.length === 0 ? "none" : failed.length > 0 ? "failure" : pending > 0 ? "pending" : "success";
  return { state, passed, total: nodes.length, failed, all };
}

/** The reader reviewed the PR and a commit came after: a draft or your own PR never counts. */
export function updatedSinceReview(pr: Pick<PrFacts, "myReview" | "mine" | "isDraft" | "headCommittedAt">): boolean {
  if (!pr.myReview || pr.mine || pr.isDraft || !pr.headCommittedAt) return false;
  return Date.parse(pr.headCommittedAt) > Date.parse(pr.myReview.submittedAt);
}

const REVIEW_STATES = new Set<string>(["APPROVED", "CHANGES_REQUESTED", "COMMENTED", "DISMISSED"]);

/** The submitted review of the node; a pending one has no `submittedAt` and does not count. */
function reviewOf(node: PrNode): PrReview | null {
  const r = node.viewerLatestReview;
  return r?.submittedAt && REVIEW_STATES.has(r.state) ? { state: r.state as PrReview["state"], submittedAt: r.submittedAt } : null;
}

/** Maps the node `PR_QUERY` answered for `repo` (`owner/name`) to the inbox's facts about it. */
export function fromGraphQl(node: PrNode, repo: string, me: string, teams: string[]): PrFacts {
  const author = node.author?.login ?? "ghost";
  const teamSet = new Set(teams.map((t) => t.toLowerCase()));
  const isMe = (who: { login?: string; slug?: string } | null | undefined): boolean => {
    if (!who) return false;
    if (who.login) return who.login.toLowerCase() === me.toLowerCase();
    return who.slug !== undefined && teamSet.has(who.slug.toLowerCase());
  };
  const reviewRequested = node.reviewRequests.nodes.some((r) => isMe(r.requestedReviewer));
  const askedAt = (node.timelineItems?.nodes ?? [])
    .filter((e) => e.createdAt && isMe(e.requestedReviewer))
    .map((e) => e.createdAt as string)
    .sort();
  const threads = node.reviewThreads;
  const head = node.headRepository?.nameWithOwner ?? null;
  const mine = author.toLowerCase() === me.toLowerCase();
  const myReview = reviewOf(node);
  const headCommittedAt = node.commits.nodes[0]?.commit.committedDate ?? null;
  return {
    repo,
    number: node.number,
    title: node.title,
    url: node.url,
    author,
    ...(node.authorAssociation ? { authorAssociation: node.authorAssociation } : {}),
    mine,
    reviewRequested,
    isDraft: node.isDraft,
    headRef: node.headRefName,
    baseRef: node.baseRefName,
    fromFork: head === null || head.toLowerCase() !== repo.toLowerCase(),
    reviewDecision: node.reviewDecision ?? null,
    mergeable: node.mergeable ?? "UNKNOWN",
    mergeState: node.mergeStateStatus ?? "UNKNOWN",
    checks: summarizeChecks(node.commits.nodes[0]?.commit.statusCheckRollup?.contexts.nodes ?? []),
    unresolvedThreads: threads.nodes.filter((t) => !t.isResolved).length,
    updatedAt: node.updatedAt,
    createdAt: node.createdAt ?? node.updatedAt,
    reviewRequestedAt: askedAt.at(-1) ?? null,
    threadsComplete: threads.totalCount === undefined || threads.nodes.length >= threads.totalCount,
    headSha: node.commits.nodes[0]?.commit.oid ?? null,
    headCommittedAt,
    myReview,
    updatedSinceMyReview: updatedSinceReview({ myReview, mine, isDraft: node.isDraft, headCommittedAt }),
    nodeId: node.id ?? null,
    body: node.body ?? null,
  };
}

/** GitHub's own answer decides whether the Merge button works: CLEAN, HAS_HOOKS or UNSTABLE (only
 *  checks that are not required are red). Only while GitHub has not said yet does the rule below
 *  stand in: approved (or the repo asks for no review, which GitHub reports as no decision at all),
 *  green (or no checks), mergeable, not a draft, nothing left to resolve. */
export function readyToMerge(pr: PrFacts): boolean {
  if (pr.isDraft) return false;
  if (pr.mergeState === "CLEAN" || pr.mergeState === "HAS_HOOKS") return true;
  // Mergeable with a check that is not required still red or running: red is CI failed, running is not ready yet.
  if (pr.mergeState === "UNSTABLE") return pr.checks.state !== "pending";
  if (pr.mergeState !== "UNKNOWN") return false;
  return (
    (pr.reviewDecision === "APPROVED" || pr.reviewDecision === null) &&
    (pr.checks.state === "success" || pr.checks.state === "none") &&
    pr.mergeable === "MERGEABLE" &&
    !pr.isDraft &&
    pr.unresolvedThreads === 0
  );
}

/**
 * The one split a PR lands in. A teammate's PR is Review requested or nothing; your own
 * runs CI failed > Changes requested > Ready to merge > CI running > Mine.
 */
export function splitOf(pr: PrFacts): PrSplit {
  if (!pr.mine) return pr.reviewRequested ? "review_requested" : "mine";
  if (pr.checks.state === "failure") return "ci_failed";
  // Threads cut short count as open: the ones not read may be.
  if (pr.reviewDecision === "CHANGES_REQUESTED" || threadsMayBeOpen(pr)) return "changes_requested";
  if (readyToMerge(pr)) return "ready_to_merge";
  if (pr.checks.state === "pending") return "ci_running";
  return "mine";
}

/**
 * GitHub answers `UNKNOWN` while it works mergeability out again, which it does whenever the base moves: a PR that was ready stays
 * ready through that while its head, draft state and review decision are the same and nothing else moved it to another split.
 */
export function carriedSplit(pr: Omit<PullRequest, "actions">, before: PullRequest | undefined): PrSplit {
  if (before?.split !== "ready_to_merge" || pr.split !== "mine") return pr.split;
  const working = pr.mergeState === "UNKNOWN" && pr.mergeable !== "CONFLICTING";
  return working && !pr.isDraft && pr.headSha === before.headSha && pr.reviewDecision === before.reviewDecision ? "ready_to_merge" : pr.split;
}

/** The splits that count on the board's badge and raise a notice. */
export const needsMe = (split: PrSplit): boolean => split !== "mine" && split !== "ci_running";

/** Whether the machine can push a fix to this PR's branch: a checkout, and not a fork. */
export const canPush = (pr: Pick<PullRequest, "fromFork" | "localPath">): boolean => !pr.fromFork && pr.localPath !== null;

/** An unresolved thread, or threads not all read. */
export const threadsMayBeOpen = (pr: Pick<PullRequest, "unresolvedThreads" | "threadsComplete">): boolean => pr.unresolvedThreads > 0 || !pr.threadsComplete;

/** The menu's order: the three PR tasks, then Merge and Close. */
export const MENU: readonly PrMenuAction[] = ["ci_fix", "address", "review", "merge", "close"];

/** Why Merge is off, in GitHub's words when it said so: its merge state is the authority. */
function mergeBlocker(pr: Omit<PullRequest, "actions">): string {
  switch (pr.mergeState) {
    case "BLOCKED":
      return "GitHub: blocked, a required review or check is still missing";
    case "BEHIND":
      return "GitHub: the branch is behind its base; update it first";
    case "DIRTY":
      return "GitHub: the branch has conflicts with its base";
    case "DRAFT":
      return "GitHub: still a draft";
    default:
      return pr.checks.state === "failure" ? "a check is red" : pr.checks.state === "pending" ? "checks are still running" : "not ready to merge";
  }
}

/** Whether a task in this state works on its PR here: a card only watching it (`pr_watch`) runs nothing and blocks nothing, nor does a ticket a session holds (`in_session`; the client knows whether its own session is busy). */
export const worksOnPr = (state: string): boolean => state !== "pr_watch" && state !== "in_session";
/** The open task a PR's row shows: one at work before one that only watches or that a session holds, so the row says what a key will do. */
export const firstOnPr = <T extends { state: string }>(open: readonly T[]): T | undefined => open.find((t) => worksOnPr(t.state)) ?? open[0];
const busy = (pr: Omit<PullRequest, "actions">): boolean => pr.task !== null && worksOnPr(pr.task.state);

/**
 * Why an action is off for this PR, or null when it can run: the board's refusals (they mirror the
 * machine's own, so a greyed key never round-trips to a 409), then the notch's: Fix CI wants a red
 * check, Answer threads a thread open or a change asked. `checkedOut` stands in for `localPath`.
 */
function blocker(pr: Omit<PullRequest, "actions">, action: PrMenuAction, checkedOut = pr.localPath !== null): string | null {
  const running = "a task is already running for it";
  if (action === "merge") return pr.split === "ready_to_merge" ? null : mergeBlocker(pr);
  if (action === "close") return !pr.mine ? "closing is for your own PRs" : busy(pr) ? running : null;
  if (busy(pr)) return running;
  // A fork can't be pushed to whether or not it is cloned, so it is said before the checkout.
  if (action !== "review" && pr.fromFork) return "the head is in a fork; nothing can push to it";
  if (!checkedOut) return "no checkout";
  if (action === "review") return pr.mine ? "review is for other people's PRs" : null;
  if (action === "address") {
    if (!pr.mine) return "threads are answered on your own PRs";
    if (pr.unresolvedThreads > 0 || pr.reviewDecision === "CHANGES_REQUESTED") return null;
    // Some were not read: there may be one open, but Answer threads cannot be said to have anything to answer.
    return pr.threadsComplete ? "no unresolved threads" : "not every review thread could be read; check them on GitHub";
  }
  switch (pr.checks.state) {
    case "failure":
      return null;
    case "success":
      return "checks are green";
    case "pending":
      return "checks are still running";
    case "none":
      return "there are no checks";
  }
}

/** Each menu action on the PR and why it can't run, as a client greys it. `noAccount` says why no GitHub account acts on the repository: then nothing can run. */
export function actionsOf(pr: Omit<PullRequest, "actions">, noAccount: string | null = null): PrActionState[] {
  return MENU.map((action) => {
    if (noAccount !== null) return { action, allowed: false, reason: noAccount, needsClone: false };
    const reason = blocker(pr, action);
    const task = action !== "merge" && action !== "close";
    return { action, allowed: reason === null, reason, needsClone: task && reason === "no checkout" && blocker(pr, action, true) === null };
  });
}
