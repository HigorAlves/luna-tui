// What changed in the PR inbox between two polls, and one line of what waits on you: what a client
// says out loud (Luna's buddy, a notice). The machine notices; a client decides when to say it.
// Pure: two snapshots in, the activity out. Ported from Luna's GitHubActivity.
import type { PrActivity, PrActivityKind, PrSnapshot, PullRequest } from "@hardness/contracts";

const key = (pr: Pick<PullRequest, "repo" | "number">): string => `${pr.repo.toLowerCase()}#${pr.number}`;

/** Asked of you and not your own: a team you are in being asked to review your PR is no ask of you. */
const asksYourReview = (pr: PullRequest): boolean => pr.split === "review_requested";

/**
 * The PRs whose checks went red and have not settled green since: pending, no checks yet or red again in between is the same
 * failure. A PR that left the list is forgotten.
 */
export function redAfter(red: ReadonlySet<string>, prs: readonly PullRequest[]): Set<string> {
  return new Set(prs.filter((pr) => pr.checks.state === "failure" || (pr.checks.state !== "success" && red.has(key(pr)))).map(key));
}

/**
 * What changed from `before` to `after`, stamped `at`. `red` is `redAfter` up to `before`; `unread` names the PRs not read
 * once since the first poll, which are no news when they turn up. The first poll (`before` never polled) has
 * nothing to compare with: the digest sums it up instead of one line per open PR. A PR first seen
 * now raises only a review asked of you; the rest need a before to change from.
 */
export function activityOf(before: PrSnapshot, after: PrSnapshot, at: string, red: ReadonlySet<string> = new Set(), unread: ReadonlySet<string> = new Set()): PrActivity[] {
  if (before.polledAt === null) return [];
  const was = new Map(before.prs.map((pr) => [key(pr), pr]));
  const out: PrActivity[] = [];
  const say = (kind: PrActivityKind, pr: PullRequest) => out.push({ kind, repo: pr.repo, number: pr.number, title: pr.title, url: pr.url, at });
  for (const pr of after.prs) {
    const then = was.get(key(pr));
    if (!then && unread.has(key(pr))) continue;
    if (asksYourReview(pr) && !(then && asksYourReview(then))) say("review_requested", pr);
    if (!then || !pr.mine) continue;
    const ready = pr.split === "ready_to_merge";
    const wasRed = red.has(key(pr)) || then.checks.state === "failure";
    if (pr.checks.state === "failure" && !wasRed) say("checks_failed", pr);
    else if (pr.checks.state === "success" && wasRed && !ready) say("checks_passed", pr);
    if (ready && then.split !== "ready_to_merge") say("ready_to_merge", pr);
    if (pr.reviewDecision === "CHANGES_REQUESTED" && then.reviewDecision !== "CHANGES_REQUESTED") say("changes_requested", pr);
  }
  return out;
}

/** One line of what waits on you; null when nothing does. */
export function digestOf(snapshot: PrSnapshot): string | null {
  const reviews = snapshot.prs.filter(asksYourReview).length;
  const failing = snapshot.prs.filter((pr) => pr.mine && pr.checks.state === "failure").length;
  const ready = snapshot.prs.filter((pr) => pr.mine && pr.split === "ready_to_merge").length;
  const parts: string[] = [];
  if (reviews > 0) parts.push(reviews === 1 ? "1 PR is waiting for your review" : `${reviews} PRs are waiting for your review`);
  if (failing > 0) parts.push(failing === 1 ? "1 of your PRs has failing checks" : `${failing} of your PRs have failing checks`);
  if (ready > 0) parts.push(ready === 1 ? "1 is ready to merge" : `${ready} are ready to merge`);
  return parts.length > 0 ? parts.join(" · ") : null;
}
