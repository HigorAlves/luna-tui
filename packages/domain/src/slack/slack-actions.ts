// What a person may do with an item, and why not: the rules of the board's keys (`blocker` in apps/board/src/slack.rs), said by the machine so
// that no client guesses them. Pure.
import type { SlackAction, SlackActionId, SlackItem } from "@hardness/contracts";

export interface ActionContext {
  /** Why this workspace cannot send (no token, no workspace); null when it can. */
  send: string | null;
  /** A Done or a snooze can be taken back. */
  undo: boolean;
}

export function slackActions(item: Pick<SlackItem, "split" | "linked" | "conversation">, context: ActionContext): SlackAction[] {
  const assessed = item.conversation ? null : "not assessed yet";
  const reasons: Array<[SlackActionId, string | null]> = [
    ["reply", context.send],
    ["nudge", context.send ?? (item.split === "waiting_on_them" ? null : "only while waiting on them")],
    ["done", item.split === "done" ? "already done" : null],
    ["reopen", item.split === "done" ? null : "not done"],
    ["snooze", null],
    ["unsnooze", item.split === "snoozed" ? null : "not snoozed"],
    ["undo", context.undo ? null : "nothing to undo"],
    ["task", item.linked.taskId ? "already a ticket" : null],
    ["priority", null],
    ["kind", assessed],
    ["relation", assessed],
  ];
  return reasons.map(([id, reason]) => ({ id, allowed: reason === null, reason, confirm: null }));
}
