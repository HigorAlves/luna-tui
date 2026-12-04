// A person's ceilings for a project and for the day (RFC 0015), as the pipeline and the routes read them. The environment's stand where nothing is stored.
// A ticket's own is on its card (`packages/domain/src/pipeline/task-budget.ts`, RFC 0014) and has no other writer.
import type { BudgetScope } from "@hardness/contracts";

export interface StoredBudget {
  scope: Exclude<BudgetScope, "repo" | "ticket">;
  id: string;
  limitUsd: number | null;
  rev: number;
}

export interface BudgetStore {
  get(scope: StoredBudget["scope"], id: string): Promise<StoredBudget | null>;
  list(): Promise<StoredBudget[]>;
  /** Sets or (null) clears a ceiling; `rev` is the one the edit was made on. A stale one is refused with the stored budget. */
  set(scope: StoredBudget["scope"], id: string, limitUsd: number | null, rev: number | null): Promise<StoredBudget>;
  /** The planner project of a task. */
  projectOf(taskId: string): Promise<string | null>;
  /** The projects of these tasks. */
  projectsOf(taskIds: readonly string[]): Promise<Map<string, string>>;
  /** What the stage runs of a project's tickets have cost since then, in USD. */
  projectSpendSinceUsd(projectId: string, since: Date): Promise<number>;
}

/** The day's budget has one id. */
export const TODAY = "today";
