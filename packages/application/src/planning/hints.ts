// What triage and plan read of a ticket's planner side (information only): the people's comments on it, the labels that exist, and whether a person
// has set its hours or labels. Built per stage run and put on the row the stage is handed; never stored.
import { COMMENTS_BLOCK_CAP, type PlanFields } from "@hardness/contracts";

import type { TaskHints } from "@hardness/domain/tasks";
import type { PlannerStore } from "@application/tickets/planner-store.ts";
import { toComment } from "@application/tickets/planner-store.ts";
import { feedComments } from "./stages/ticket-comments.ts";

/** What a stage input holds of the labels (its schema's cap): more would fail the run, so the rest are left out. */
const MAX_LABELS = 200;

export interface HintSource {
  of(taskId: string): Promise<TaskHints>;
}

export class TicketHints implements HintSource {
  constructor(
    private readonly planner: Pick<PlannerStore, "list">,
    private readonly planOf: (taskId: string) => Promise<PlanFields | null>,
  ) {}

  async of(taskId: string): Promise<TaskHints> {
    const [comments, labels, plan] = await Promise.all([this.planner.list("comment", taskId), this.planner.list("label"), this.planOf(taskId)]);
    return {
      comments: feedComments(comments.rows.map(toComment), COMMENTS_BLOCK_CAP),
      labels: labels.rows.flatMap((row) => (typeof row.value.name === "string" ? [{ id: row.id, name: row.value.name }] : [])).slice(0, MAX_LABELS),
      set: { estimateMinutes: plan?.estimateMinutes != null, labels: (plan?.labels.length ?? 0) > 0 },
    };
  }
}
