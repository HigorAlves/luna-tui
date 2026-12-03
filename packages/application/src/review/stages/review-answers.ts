// The one rule for which review threads are waiting for an answer, used by the ship watch (`answerOwed`) and the address card (`t` on a PR): a thread
// waits when one of the repository's own people wrote in it after our last reply. Only their comments instruct; anyone else's never reach the fix pack.
import type { ThreadsContext } from "@hardness/contracts";

import { type Self, isSelf } from "@hardness/domain/shared";
import { TRUSTED_ASSOCIATIONS } from "@hardness/domain/shared";

/** What a stop that only a person can clear asks of them. */
export const BY_HAND = "answer the reviewer by hand on GitHub and resolve the thread, then approve: the comment is not dropped, it is read again";

/** Only these may drive a reply or a fix: GitHub's own word for who the author is to the repo. */
export const TRUSTED = TRUSTED_ASSOCIATIONS;

/** Whether a comment may instruct: ours, or one of the repository's people's. */
export const isTrustedComment = (c: { author: string; association?: string | null }, me: Self): boolean => isSelf(me, c.author) || TRUSTED.has(c.association ?? "");

type Thread = ThreadsContext["threads"][number];

/** The threads waiting for an answer, each with only the comments that may instruct (ours and the repository's people's). */
export function awaitingAnswer<T extends Thread>(threads: readonly T[], me: Self): T[] {
  const mine = (author: string) => isSelf(me, author);
  const trusted = (c: Thread["comments"][number]) => isTrustedComment(c, me);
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
