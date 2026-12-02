// The address PR task (`t` on a PR): the same answering round as the ship watch's (`answerOwed`). The threads waiting for an answer (`awaitingAnswer`)
// go to one fix round (`fixRound`): a fresh clone at the PR's head, the addressing pack, the project's checks only when it committed, the push, a reply
// in every thread, and a thread resolved only when `thread_settle` confirms the code fixes it. A thread the round still left without a reply stops for a
// person, named. The CI watch follows, as on every PR card.
import type { StageRunner } from "../ports.ts";
import { messageOf } from "../github.ts";
import { BY_HAND, awaitingAnswer, noReplyReason } from "./review-answers.ts";
import { type FixDeps, escalated, fixRound } from "./ship-fixes.ts";
import { prOf } from "./pr-review.ts";
import { followUp, type FollowedUp } from "./thread-followup.ts";

export { type FollowedUp, followUp };

export function prAddressRunner(deps: FixDeps): StageRunner {
  const { github } = deps;
  return async (context) => {
    const pr = prOf(context);
    if (!pr) return { outcome: "fail", detail: { error: "not a PR task" } };
    let owed;
    let me: string;
    try {
      me = (await github.viewer()).login;
      owed = awaitingAnswer(await github.prThreads(pr.repo, pr.number), me);
    } catch (error) {
      return { outcome: "fail", detail: { error: messageOf(error) } };
    }
    if (owed.length === 0) return { outcome: "fail", detail: { error: `${pr.repo}#${pr.number} has no review thread waiting for an answer` } };
    const count = `${owed.length} review comment${owed.length === 1 ? "" : "s"}`;
    const out = await fixRound(deps, context, { slug: pr.repo, number: pr.number, threads: owed, replyable: owed.map((t) => t.id), scope: "in_place", threadSummary: `answering ${count}`, label: "1", postReplies: true, pack: null });
    if (!out.ok) return out.result;
    // Every thread gets a reply: one still waiting after the round is a person's, named.
    const ids = new Set(owed.map((t) => t.id));
    const left = awaitingAnswer((await github.prThreads(pr.repo, pr.number).catch(() => [])).filter((t) => ids.has(t.id)), me);
    if (left.length > 0) return escalated(noReplyReason(left), "other", { fault: "change", options: [BY_HAND], replied: out.replied, resolved: out.resolved });
    return {
      outcome: "pass",
      detail: { prUrl: pr.url, head: out.head, changed: out.changed, replied: out.replied, resolved: out.resolved, summary: out.summary },
      events: [{ at: new Date().toISOString(), kind: "pr.followed_up", payload: { url: pr.url, replied: out.replied, resolved: out.resolved, skipped: [] } }],
    };
  };
}
