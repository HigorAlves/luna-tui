// The owner's comments on a ticket, as triage and plan read them: data to weigh, never commands. Only people's comments reach a stage (a session's or the
// machine's own are not fed back). Marked untrusted the way a re-review marks a stranger's words.
import { COMMENT_FED_CHARS, COMMENTS_FED_MAX, type Comment, type TicketComments } from "@hardness/contracts";

import { UNTRUSTED } from "@application/review/stages/rereview.ts";

/** The last 12 people's comments, oldest first, each cut to 800 characters. When the text would pass `budget` characters, the oldest go first. */
export function feedComments(comments: readonly Comment[], budget: number): TicketComments {
  const fed = comments
    .filter((c) => c.author === "person")
    .sort((a, b) => a.seq - b.seq)
    .slice(-COMMENTS_FED_MAX)
    .map((c) => ({ author: { kind: "person" as const, name: c.name ?? "person" }, at: c.at, body: UNTRUSTED + c.body.slice(0, COMMENT_FED_CHARS) }));
  let size = fed.reduce((sum, c) => sum + c.body.length + c.at.length + c.author.name.length, 0);
  while (fed.length > 0 && size > budget) {
    const dropped = fed.shift()!;
    size -= dropped.body.length + dropped.at.length + dropped.author.name.length;
  }
  return fed;
}
