// Slack text is cleared 30 days after an item is done (RFC 0015, Privacy), in each place that holds it: the item, its drafts, what Intake
// copied onto a card, a card's gates, events, runs and session once it ended, questionnaires, incidents, the truth files under `ground-truth/conversation/`, the decision records of the conversation packs and the folders of
// failed triage runs. An item that is never done keeps its text; a workspace whose credential was removed counts as done from then. What is
// no text (ids, outcomes, answers, labels) stays. Nothing here is logged but counts. It runs whether the area is enabled or not.
import { lstat, readFile, readdir } from "node:fs/promises";
import { join } from "node:path";

import type { PackId } from "@hardness/contracts";

import { KEEP_DONE_MS } from "@hardness/domain/slack";
import { slackItemId, slackRef } from "@hardness/domain/slack";
import { clearedText } from "@hardness/domain/slack";
import type { ComplianceDrafts } from "@application/compliance/compliance-drafts.ts";
import type { DecisionLog } from "@application/agents/decision-log.ts";
import { writeTruthFile } from "@application/agents/ground-truth.ts";
import { Fence, type Pass, isFenced } from "@application/ops/fence.ts";
import type { IncidentJob } from "@application/compliance/incidents.ts";
import { clearCardFiles, clearQuestionnaires } from "./slack-retention-files.ts";
import { messageOf } from "./slack.ts";
import { sweepSlackTriageRuns } from "@application/ops/sweep.ts";
import { Ticker } from "@application/inbox/ticker.ts";

/** An item and the decision records its conversation names. */
export interface RetainedItem {
  id: string;
  records: string[];
}

export interface SlackRetentionStore {
  /** The items done before `cutoff`, and those of a workspace removed before it. */
  due(cutoff: Date): Promise<RetainedItem[]>;
  /** Every other item. */
  kept(cutoff: Date): Promise<RetainedItem[]>;
  /** Clears the text of the drafts on these threads, and of those older than `cutoff` whose item is gone; answers how many. */
  clearDrafts(ids: string[], cutoff: Date): Promise<number>;
  /** Clears the thread history that Intake copied onto the cards that came from these items, and onto those that ended before `cutoff` and whose item is gone; answers how many. */
  clearCards(ids: string[], cutoff: Date): Promise<number>;
  /** Deletes the items that are still due; answers how many. */
  deleteItems(ids: string[], cutoff: Date): Promise<number>;
  /** The cards that came from Slack, ended before `cutoff` and were not cleared, whose thread is not kept; at most `limit`. */
  endedCards(cutoff: Date, limit: number): Promise<Array<{ taskId: string; runIds: string[]; records: string[] }>>;
  /** Clears the text of the card's gates and events with `clear`. Throws when the card has not ended any more. */
  clearCard(taskId: string, clear: <T>(value: T) => T): Promise<void>;
  /** The card is cleared: it is not looked at again. */
  markCard(taskId: string, at: Date): Promise<void>;
  /** Deletes the rows of triage runs started before a time (what a run cost; no text). */
  pruneRuns(before: Date): Promise<number>;
}

export interface SlackRetentionOptions {
  store: SlackRetentionStore;
  decisions: Pick<DecisionLog, "list" | "clearContext" | "clearAll" | "packs" | "unreadable">;
  stateDir: string;
  /** The compliance drafts, for the questionnaires from Slack; absent, none is cleared. */
  drafts?: Pick<ComplianceDrafts, "list" | "clear">;
  /** The incidents, for what a Slack message said; absent, none is cleared. */
  incidents?: Pick<IncidentJob, "clearSlack">;
  /** `MACHINE_RETENTION_DAYS`: how long the cost rows of triage runs are kept; 0 or unset keeps them. */
  retentionDays?: number;
  now?: () => Date;
}

export interface RetentionResult {
  items: number;
  drafts: number;
  cards: number;
  truthFiles: number;
  records: number;
  runs: number;
  /** Cards that came from Slack, cleared of it 30 days after they ended. */
  endedCards: number;
  questionnaires: number;
  incidents: number;
  /** Records of the conversation packs that no one can read, so none clears them. */
  unreadable: number;
}

/** The decision packs whose context is a Slack conversation. */
const CONVERSATION_PACKS: PackId[] = ["conversation_assess", "conversation_relation"];
const KEEP_DAYS = KEEP_DONE_MS / 86_400_000;
/** Cards cleared in one run: the first run after an upgrade may find years of them. */
const CARDS_PER_RUN = 50;
const EVERY_MS = 6 * 3_600_000;
/** The keys of a truth file that hold what was written. */
const TEXT_KEYS = ["machine", "person"] as const;

/** An item's id, and the id it had before several workspaces. */
const formsOf = (id: string): string[] => {
  const ref = slackRef(id);
  return ref?.workspace ? [id, slackItemId(null, ref.channel, ref.root)] : [id];
};

export class SlackRetention {
  private readonly clock = new Ticker(() => void this.run().catch((error: unknown) => isFenced(error) || console.warn(`slack retention: ${messageOf(error)}`)), EVERY_MS);
  private unreadableSaid = 0;
  private running: Promise<RetentionResult> | null = null;
  private readonly fence = new Fence();
  private readonly inFlight = new Set<Promise<unknown>>();

  constructor(private readonly options: SlackRetentionOptions) {}

  start(): void {
    this.renew();
    void this.run().catch((error: unknown) => isFenced(error) || console.warn(`slack retention: ${messageOf(error)}`));
    this.clock.start();
  }

  stop(): void {
    this.clock.stop();
    this.renew();
  }

  /** Ends the run under way: it clears nothing further, and the next one does not wait for it. */
  private renew(): void {
    this.fence.renew();
    this.running = null;
  }

  /** Resolves once the runs under way have ended. */
  async settled(): Promise<void> {
    await Promise.allSettled([...this.inFlight]);
  }

  run(): Promise<RetentionResult> {
    if (!this.running) {
      const run: Promise<RetentionResult> = this.once(this.fence.pass()).finally(() => {
        this.inFlight.delete(run);
        if (this.running === run) this.running = null;
      });
      this.running = run;
      this.inFlight.add(run);
    }
    return this.running;
  }

  private async once(pass: Pass): Promise<RetentionResult> {
    const { stateDir } = this.options;
    const store = pass.guard(this.options.store);
    const decisions = pass.guard(this.options.decisions);
    const now = this.options.now?.() ?? new Date();
    const cutoff = new Date(now.getTime() - KEEP_DONE_MS);
    const due = await store.due(cutoff);
    const kept = await store.kept(cutoff);
    const ids = due.map((item) => item.id);
    let failed = false;
    const step = async (name: string, work: () => Promise<number>): Promise<number> => {
      pass.check();
      try {
        return await work();
      } catch (error) {
        pass.check();
        failed = true;
        console.warn(`slack retention: ${name}: ${messageOf(error)}`);
        return 0;
      }
    };
    const drafts = await step("drafts", () => store.clearDrafts(ids, cutoff));
    const cards = await step("cards", () => store.clearCards(ids, cutoff));
    const truthFiles = await step("truth files", () => this.clearTruth(due, kept, cutoff, now, pass));
    const records = await step("decision records", () => this.clearRecords(due, kept, cutoff, decisions));
    const runs = await step("triage runs", () => sweepSlackTriageRuns(stateDir, KEEP_DAYS, now));
    const days = this.options.retentionDays ?? 0;
    if (days > 0) await step("triage run rows", () => store.pruneRuns(new Date(now.getTime() - days * 86_400_000)));
    // The item goes last: while one copy of its text could not be cleared, it stays, and the next run finds it again.
    const items = failed || ids.length === 0 ? 0 : await step("items", () => store.deleteItems(ids, cutoff));
    // These are found by their own card, draft or incident, not through an item, so one that fails holds no item back.
    const held = new Set(kept.flatMap((item) => formsOf(item.id)));
    const endedCards = await step("cards", () => this.clearEnded(cutoff, now, pass, store, decisions));
    const compliance = this.options.drafts ? pass.guard(this.options.drafts) : undefined;
    const job = this.options.incidents ? pass.guard(this.options.incidents) : undefined;
    const questionnaires = compliance ? await step("questionnaires", () => clearQuestionnaires(stateDir, compliance, (thread) => formsOf(thread).some((form) => held.has(form)), cutoff)) : 0;
    const incidents = job ? await step("incidents", () => job.clearSlack(cutoff)) : 0;
    const unreadable = await step("decision records", () => this.countUnreadable());
    const result = { items, drafts, cards, truthFiles, records, runs, endedCards, questionnaires, incidents, unreadable };
    const { unreadable: _count, ...cleared } = result;
    if (Object.values(cleared).some((n) => n > 0)) console.log(`slack retention: cleared ${Object.entries(cleared).filter(([, n]) => n > 0).map(([what, n]) => `${what} ${n}`).join(", ")}`);
    return result;
  }

  private async clearEnded(cutoff: Date, now: Date, pass: Pass, store: SlackRetentionStore, decisions: SlackRetentionOptions["decisions"]): Promise<number> {
    const { stateDir } = this.options;
    const cards = await store.endedCards(cutoff, CARDS_PER_RUN);
    if (cards.length === 0) return 0;
    // Each card's records, by the card they name and by the one its duplicate check left.
    const byCard = new Map<string, Array<{ pack: PackId; id: string }>>();
    const byRecord = new Map(cards.flatMap((card) => card.records.map((id) => [id, card.taskId] as const)));
    for (const pack of await decisions.packs()) {
      for (const record of await decisions.list(pack)) {
        const task = record.taskId ?? byRecord.get(record.id);
        if (task) byCard.set(task, [...(byCard.get(task) ?? []), { pack, id: record.id }]);
      }
    }
    let cleared = 0;
    for (const { taskId, runIds } of cards) {
      try {
        await store.clearCard(taskId, clearedText);
        pass.check();
        await clearCardFiles(stateDir, taskId, runIds);
        for (const { pack, id } of byCard.get(taskId) ?? []) await decisions.clearAll(pack, id);
        await store.markCard(taskId, now);
        cleared++;
      } catch (error) {
        pass.check();
        console.warn(`slack retention: card ${taskId}: ${messageOf(error)}`);
      }
    }
    return cleared;
  }

  private async countUnreadable(): Promise<number> {
    let count = 0;
    for (const pack of CONVERSATION_PACKS) count += await this.options.decisions.unreadable(pack);
    if (count > 0 && count !== this.unreadableSaid) console.warn(`slack retention: ${count} decision record(s) of the conversation packs cannot be read, so what they hold is not cleared: look under decisions/ in the state folder`);
    this.unreadableSaid = count;
    return count;
  }

  /** The truth files of due items, and those older than the cutoff whose item is not kept: the text out of them, the rest as it was. */
  private async clearTruth(due: RetainedItem[], kept: RetainedItem[], cutoff: Date, now: Date, pass: Pass): Promise<number> {
    const held = new Set(kept.flatMap((item) => formsOf(item.id)));
    const going = new Set(due.flatMap((item) => formsOf(item.id)));
    const dir = join(this.options.stateDir, "ground-truth", "conversation");
    let cleared = 0;
    for (const name of await readdir(dir).catch(() => [] as string[])) {
      const path = join(dir, name);
      if (!name.endsWith(".json") || !(await lstat(path).catch(() => null))?.isFile()) continue;
      // A file that is no JSON is skipped, and its parse error is never said: the message quotes the text.
      const body = await readFile(path, "utf8").then((text) => JSON.parse(text) as Record<string, unknown>).catch(() => null);
      if (body === null || !TEXT_KEYS.some((key) => typeof body[key] === "string")) continue;
      const thread = String(body.thread ?? "");
      const old = typeof body.at !== "string" || !(new Date(body.at).getTime() >= cutoff.getTime());
      if (!going.has(thread) && (held.has(thread) || !old)) continue;
      const rest = Object.fromEntries(Object.entries(body).filter(([key]) => !(TEXT_KEYS as readonly string[]).includes(key)));
      pass.check();
      await writeTruthFile(this.options.stateDir, "conversation", name, { ...rest, cleared: now.toISOString() });
      cleared++;
    }
    return cleared;
  }

  /** The records of due items, and those older than the cutoff that no kept item names (a later assessment replaced them): their context masked. */
  private async clearRecords(due: RetainedItem[], kept: RetainedItem[], cutoff: Date, decisions: SlackRetentionOptions["decisions"]): Promise<number> {
    const held = new Set(kept.flatMap((item) => item.records));
    const going = new Set(due.flatMap((item) => item.records));
    let cleared = 0;
    for (const pack of CONVERSATION_PACKS) {
      for (const record of await decisions.list(pack)) {
        if (!going.has(record.id) && (held.has(record.id) || new Date(record.at).getTime() >= cutoff.getTime())) continue;
        if (await decisions.clearContext(pack, record.id)) cleared++;
      }
    }
    return cleared;
  }
}
