// The `task_plan` table: a ticket's planner fields, 1:1 with its `tasks` row. Plain SQL, so nothing here moves the task's `updated_at`.
// Lock order, everywhere: the project, then the task's row, then (by the triggers) the advisory lock of the change sequence.
import { NO_PLAN, type PlanField, type PlanFields, type PlanFieldsInput } from "@hardness/contracts";

import type { Tx } from "@hardness/application/tasks";
import { Refusal } from "@hardness/application/tickets";

export interface PlanRowSql {
  task_id: string;
  project_id: string | null;
  labels: string[];
  due_at: Date | null;
  manual_priority: PlanFields["manualPriority"];
  estimate_minutes: number | null;
  day: string | null;
  day_order: number | null;
  start_minute: number | null;
  sort_order: number | null;
  recurrence_id: string | null;
  event_ref: string | null;
  recipe_id: string | null;
  actual_seconds: number;
  rolled_count: number;
  last_roll: PlanFields["lastRoll"];
}

const COLUMN: Record<PlanField, string> = {
  projectId: "project_id", labels: "labels", dueAt: "due_at", manualPriority: "manual_priority", estimateMinutes: "estimate_minutes", day: "day", dayOrder: "day_order",
  startMinute: "start_minute", order: "sort_order", recurrenceId: "recurrence_id", eventRef: "event_ref", recipeId: "recipe_id",
};

export const planOfRow = (row: PlanRowSql): PlanFields => ({
  projectId: row.project_id, labels: row.labels, dueAt: row.due_at ? new Date(row.due_at).toISOString() : null, manualPriority: row.manual_priority, estimateMinutes: row.estimate_minutes,
  day: row.day, dayOrder: row.day_order, startMinute: row.start_minute, order: row.sort_order, recurrenceId: row.recurrence_id, eventRef: row.event_ref, recipeId: row.recipe_id,
  actualSeconds: row.actual_seconds, rolledCount: row.rolled_count, lastRoll: row.last_roll,
});

/** The fields given, and only them; a null clears one. The task's row is locked by the caller, or new in its transaction. */
export async function writePlan(tx: Tx, taskId: string, fields: PlanFieldsInput): Promise<void> {
  const given = (Object.keys(COLUMN) as PlanField[]).filter((field) => fields[field] !== undefined);
  if (given.length === 0) return;
  const values = given.map((field) => {
    const value = fields[field] ?? NO_PLAN[field];
    return field === "labels" ? JSON.stringify([...new Set(value as string[])]) : value;
  });
  await tx.query(`update task_plan set ${given.map((field, i) => `${COLUMN[field]} = $${i + 2}`).join(", ")} where task_id = $1`, [taskId, ...values]);
}

/** Holds the project as it is to the end of the transaction, before any task's row is. An archived project takes no new ticket. */
export async function lockProject(tx: Tx, projectId: string): Promise<void> {
  const [row] = (await tx.query("select value->>'archived' as archived from planner_items where entity = 'project' and id = $1 and deleted_at is null for share", [projectId])) as Array<{ archived: string }>;
  if (!row) throw new Refusal(400, "unknown_project", `there is no project ${projectId}`);
  if (row.archived === "true") throw new Refusal(409, "project_archived", `project ${projectId} is archived`);
}

/** Every entity the fields name, held to the end of the transaction: one that is deleted meanwhile waits, and takes the new name off again. Before any
 *  task's row, and in the order a delete takes them (a recipe, then the projects that name it); several tickets' fields are taken together for that. */
export async function lockNamed(tx: Tx, ...fields: PlanFieldsInput[]): Promise<void> {
  const ids = (of: (given: PlanFieldsInput) => ReadonlyArray<string | null | undefined>): string[] => [...new Set(fields.flatMap((given) => of(given).filter((id): id is string => typeof id === "string")))].sort();
  const all = (entity: string, of: Parameters<typeof ids>[0]) => ids(of).map((id): [string, string] => [entity, id]);
  for (const [entity, id] of [...all("recipe", (f) => [f.recipeId]), ...all("project", (f) => [f.projectId]), ...all("label", (f) => f.labels ?? []), ...all("recurrence", (f) => [f.recurrenceId])]) {
    if (entity === "project") {
      await lockProject(tx, id);
      continue;
    }
    const found = (await tx.query("select 1 from planner_items where entity = $1 and id = $2 and deleted_at is null for share", [entity, id])) as unknown[];
    if (found.length === 0) throw new Refusal(400, `unknown_${entity}`, `there is no ${entity} ${id}`);
  }
}

/** Holds the project's counter: a transaction that makes several tickets takes every counter it needs, in one order, before its first write. */
export async function lockCounter(tx: Tx, projectId: string): Promise<void> {
  await tx.query('insert into project_counters (project_id, "last") values ($1, 0) on conflict (project_id) do update set "last" = project_counters."last"', [projectId]);
}

/** The project's next number; a number is never given again, whatever happens to its ticket. The counter's row is locked until the transaction ends. */
export async function nextNumber(tx: Tx, projectId: string): Promise<number> {
  const [row] = (await tx.query(
    'insert into project_counters (project_id, "last") values ($1, 1) on conflict (project_id) do update set "last" = project_counters."last" + 1 returning "last"',
    [projectId],
  )) as Array<{ last: number }>;
  return row!.last;
}
