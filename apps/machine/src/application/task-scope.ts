// Which card the code running now is working for, and whether it reads Slack text. The pipeline opens a scope around a stage run and around the
// escalation decision; a decision pack called inside it carries the card's id (`ownCalls`), so the card's repository decides what is kept of the call
// (`learning.records`, `context`, `traces`), its record names the card, and the prune keeps it while the card is open. A call made
// outside any scope (intake, a ticket, a conversation) names no card, and the machine's own defaults apply.
import { AsyncLocalStorage } from "node:async_hooks";

interface Scope {
  taskId?: string;
  slackText: boolean;
}

const scope = new AsyncLocalStorage<Scope>();

/** Runs `work` for the card `taskId`. */
export const withTask = <T>(taskId: string, work: () => T): T => scope.run({ taskId, slackText: false }, work);

/** The card the running code works for, or undefined. */
export const currentTask = (): string | undefined => scope.getStore()?.taskId;

/** The card this scope works for came from Slack: every pack it asks from here on reads Slack text. Outside a scope it does nothing. */
export const holdSlackText = (): void => {
  const held = scope.getStore();
  if (held) held.slackText = true;
};

/** Runs `work` as code that reads Slack text, in the scope it already has. */
export const withSlackText = <T>(work: () => T): T => scope.run({ ...scope.getStore(), slackText: true }, work);

/** Whether the running code reads Slack text. */
export const readsSlackText = (): boolean => scope.getStore()?.slackText ?? false;
