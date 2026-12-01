// What the planner tells the stream after a commit (RFC 0014, "Messages"). The stream's area carries them; until it does, nothing is sent.
import type { BudgetScope, PlannerItem, StreamEntity } from "@hardness/contracts";

import { type PlannerRow, type Removed, toItem } from "./planner-store.ts";

export type PlannerMessage =
  | { type: "entity.updated"; entity: StreamEntity; id: string; seq: number; value: PlannerItem }
  | { type: "entity.deleted"; entity: StreamEntity; id: string; seq: number }
  | { type: "budgets.changed"; scope: BudgetScope; id: string };

export interface PlannerNews {
  send(message: PlannerMessage): void;
  /** The ticket as it is now, as `task.updated`. */
  task(taskId: string): Promise<void>;
}

export const silent = (): PlannerNews => ({ send: () => {}, task: async () => {} });

export const updated = (row: PlannerRow): PlannerMessage => ({ type: "entity.updated", entity: row.entity, id: row.id, seq: row.seq, value: toItem(row) });

/** What a delete changed: the entity, then what named it. */
export async function tellRemoved(news: PlannerNews, removed: Removed): Promise<void> {
  news.send({ type: "entity.deleted", entity: removed.row.entity, id: removed.row.id, seq: removed.seq });
  for (const row of removed.rows) news.send(updated(row));
  for (const task of removed.tasks) await news.task(task);
}
