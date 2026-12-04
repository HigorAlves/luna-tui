// The persistence port the Slack inbox depends on: items with their triage and your read
// state (they must survive a restart), the watches you save, and one row per triage run so
// the Floor can show what triage costs. Postgres implements it in
// packages/adapters/src/persistence/slack/slack-store.ts; the poller's tests use an in-memory one.
import type { SlackPriority, SlackTriageRun, SlackWatch, SlackWatchInput, SlackWatchPatch } from "@hardness/contracts";

import type { SlackItemRow } from "@hardness/domain/slack";

/** What metrics need from one item. */
export interface SlackMetricRow {
  /** The message's time; the reply is measured from here. */
  ts: string;
  /** When the machine stored it; the window is cut here. */
  arrivedAt: string;
  repliedAt: string | null;
  priority: SlackPriority | null;
  expectsReply: boolean;
}

/** One slack_triage run as recorded; the store assigns the id. */
export type SlackTriageRunInput = Omit<SlackTriageRun, "id">;

/** One workspace's rows, or every workspace's by id, as the store was made. */
export interface SlackStore {
  /** Every open item, plus the ones done after `doneSince`. */
  items(doneSince: Date): Promise<SlackItemRow[]>;
  item(id: string): Promise<SlackItemRow | null>;
  /** The thread at this root. With no workspace named (a card from before): the old-form row, or the one workspace's that has it; null when several do. */
  thread(ref: { workspace: string | null; channel: string; root: string }): Promise<SlackItemRow | null>;
  /** Inserts or replaces by id. */
  save(rows: SlackItemRow[]): Promise<void>;
  /** The item whose `linked.taskId` is this card: the conversation a card came from. */
  itemByTask(taskId: string): Promise<SlackItemRow | null>;
  /** The items whose conversation relates to this backlog item. */
  itemsLinkedTo(backlogId: string): Promise<SlackItemRow[]>;
  /** The latest Slack ts the store holds, for the first poll after a restart. */
  latestTs(): Promise<string | null>;
  /** Deletes items done before `doneBefore` and, when given, triage runs started before `runsBefore`. */
  prune(doneBefore: Date, runsBefore: Date | null): Promise<{ items: number; runs: number }>;
  metricRows(since: Date): Promise<SlackMetricRow[]>;

  watches(): Promise<SlackWatch[]>;
  addWatch(input: SlackWatchInput & { label: string; builtin?: boolean }): Promise<SlackWatch>;
  patchWatch(id: string, patch: SlackWatchPatch): Promise<SlackWatch | null>;
  deleteWatch(id: string): Promise<void>;

  recordTriageRun(run: SlackTriageRunInput): Promise<SlackTriageRun>;
  /** Runs started at or after `since`, newest first. */
  triageRuns(since: Date): Promise<SlackTriageRun[]>;
}
