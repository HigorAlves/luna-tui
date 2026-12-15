// The one rule for which review threads are waiting for an answer, used by the ship watch (`answerOwed`) and the address card (`t` on a PR): a thread
// waits when one of the repository's own people wrote in it after our last reply. Only their comments instruct; anyone else's never reach the fix pack.
import type { ThreadsContext } from "@hardness/contracts";

import { type Self, isSelf } from "@hardness/domain/shared";
import { TRUSTED_ASSOCIATIONS, isTrustedBot } from "@hardness/domain/shared";

/** What a stop that only a person can clear asks of them. */
export const BY_HAND = "answer the reviewer by hand on GitHub and resolve the thread, then approve: the comment is not dropped, it is read again";

/** Only these may drive a reply or a fix: GitHub's own word for who the author is to the repo. */
export const TRUSTED = TRUSTED_ASSOCIATIONS;

/** Whether a comment may instruct: ours, one of the repository's people's, or a review bot's that `settings/github` `trustedBots` names. */
export const isTrustedComment = (c: { author: string; association?: string | null }, me: Self, trustedBots: readonly string[] = []): boolean =>
  isSelf(me, c.author) || TRUSTED.has(c.association ?? "") || isTrustedBot(c.author, trustedBots);

type Thread = ThreadsContext["threads"][number];

/** The threads waiting for an answer, each with only the comments that may instruct (ours, the repository's people's and the trusted bots'). */
export function awaitingAnswer<T extends Thread>(threads: readonly T[], me: Self, trustedBots: readonly string[] = []): T[] {
  const mine = (author: string) => isSelf(me, author);
  const trusted = (c: Thread["comments"][number]) => isTrustedComment(c, me, trustedBots);
  return threads.flatMap((t) => {
    const kept = t.comments.filter(trusted);
    const lastMine = kept.findLastIndex((c) => mine(c.author));
    return kept.some((c, i) => i > lastMine && !mine(c.author)) ? [{ ...t, comments: kept }] : [];
  });
}

/** What a stop says about threads an answering round still left without a reply. */
export function noReplyReason(threads: readonly Thread[]): string {
  const each = threads.map((t) => `${t.path ?? "the PR"}${t.line ? `:${t.line}` : ""}: "${t.comments[0]?.body.replace(/\s+/g, " ").slice(0, 120) ?? ""}"`);
  return `${threads.length} review comment${threads.length === 1 ? " has" : "s have"} no reply: ${each.join("; ")}`.slice(0, 2000);
}
