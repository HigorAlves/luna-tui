// The publication of committed changes (RFC 0015): a change of a `tasks` row or a planner entity announces
// itself when its transaction commits (the triggers' `luna_stream`), and this reads it and puts it on the
// bus, whoever wrote it. A stream with `since` reads for itself; this is its poke, and a plain stream's
// message. What a route or the pipeline already published under the same number is not said twice, so the
// feed waits a moment before it reads. Runs are announced with their message whole, and are live only.
import type { StreamMessage, Task } from "@hardness/contracts";

import type { StreamChange } from "../../application/task-store.ts";
import type { TaskRow } from "../../domain/task.ts";
import type { Bus } from "./bus.ts";

/** Follows the database's announcements: each payload, and each (re)connection, after which something may have been missed. */
export type Listen = (on: { payload(text: string): void; connected(): void }) => { close(): Promise<void> };

export interface ChangeFeedDeps {
  bus: Bus;
  listen: Listen;
  lastSeq(): Promise<number>;
  changesSince(since: number): Promise<StreamChange[]>;
  serialize(row: TaskRow): Promise<Task>;
  /** How long the writer has to publish its own change first. */
  settleMs?: number;
  /** How long until a failed read is tried again. */
  retryMs?: number;
}

const RUNS: ReadonlySet<unknown> = new Set(["run.started", "run.ended"]);

export class ChangeFeed {
  private cursor = 0;
  private stopped = false;
  private timer: NodeJS.Timeout | undefined;
  private reading: Promise<void> = Promise.resolve();
  private listener: { close(): Promise<void> } | undefined;
  private unsubscribe = () => {};
  /** The highest number published for each task since the last read, by anyone. */
  private readonly published = new Map<string, number>();

  constructor(private readonly deps: ChangeFeedDeps) {}

  async start(): Promise<void> {
    this.cursor = await this.deps.lastSeq();
    this.unsubscribe = this.deps.bus.subscribe((message) => {
      if (message.type !== "task.updated" && message.type !== "task.deleted") return;
      const id = message.type === "task.updated" ? message.task.id : message.id;
      this.published.set(id, Math.max(message.seq, this.published.get(id) ?? 0));
    });
    this.listener = this.deps.listen({ payload: (text) => this.heard(text), connected: () => this.poke(this.deps.settleMs ?? 50) });
  }

  async stop(): Promise<void> {
    this.stopped = true;
    clearTimeout(this.timer);
    this.unsubscribe();
    await this.listener?.close();
    await this.reading;
  }

  private heard(text: string): void {
    let said: unknown;
    try {
      said = JSON.parse(text);
    } catch {
      return;
    }
    const type = (said as { type?: unknown } | null)?.type;
    if (type === "changed") this.poke(this.deps.settleMs ?? 50);
    else if (RUNS.has(type) && !this.stopped) this.deps.bus.publish(said as StreamMessage);
  }

  private poke(ms: number): void {
    if (this.stopped || this.timer) return;
    this.timer = setTimeout(() => {
      this.timer = undefined;
      this.reading = this.reading.then(() => this.read()).catch((error: unknown) => {
        console.error("change feed read failed", error);
        this.poke(this.deps.retryMs ?? 1000);
      });
    }, ms);
    this.timer.unref();
  }

  private async read(): Promise<void> {
    for (const change of await this.deps.changesSince(this.cursor)) {
      if (this.stopped) return;
      await this.publish(change);
      this.cursor = change.seq;
    }
    for (const [id, seq] of this.published) if (seq <= this.cursor) this.published.delete(id);
  }

  private async publish(change: StreamChange): Promise<void> {
    const { seq } = change;
    if ("entity" in change) {
      const { entity, id, value } = change;
      this.deps.bus.publish(value === null ? { type: "entity.deleted", entity, id, seq } : { type: "entity.updated", entity, id, seq, value });
      return;
    }
    const id = "task" in change ? change.task.id : change.deleted;
    if ((this.published.get(id) ?? 0) >= seq) return;
    if ("deleted" in change) return this.deps.bus.publish({ type: "task.deleted", id, seq });
    const task = await this.deps.serialize(change.task);
    // Published while it was serialized, or the feed was stopped.
    if (!this.stopped && (this.published.get(id) ?? 0) < seq) this.deps.bus.publish({ type: "task.updated", task, seq });
  }
}
