// Budgets a person sets (RFC 0015): a project's and the day's. A ticket's is its card's ceiling (RFC 0014) and a repository's its luna.yaml's; both are only read here.
import { z } from "zod";

export const BudgetScope = z.enum(["ticket", "project", "day", "repo"]);
export type BudgetScope = z.infer<typeof BudgetScope>;

/** `total` is everything the ticket spent; `month` the calendar month; `day` the trailing 24 hours. */
export const BudgetWindow = z.enum(["total", "month", "day"]);
export type BudgetWindow = z.infer<typeof BudgetWindow>;

export const Budget = z.object({
  scope: BudgetScope,
  /** A task id, a project id, `today`, or a repository. */
  id: z.string(),
  /** Null: no ceiling. */
  limitUsd: z.number().nullable(),
  spentUsd: z.number(),
  window: BudgetWindow,
  /** Only on a `ticket` row: whether its ceiling is lifted, and what approves at its gate added (`Task.budget`). */
  exempt: z.boolean().optional(),
  grantedUsd: z.number().optional(),
  /** For `If-Match`: 0 until a person set one. Null on a row that is only a view, a ticket's or a repository's. */
  rev: z.number().int().nullable(),
});
export type Budget = z.infer<typeof Budget>;

/** Why a ticket is paused: what it would spend is over a ceiling. */
export const TaskHold = z.object({ kind: z.literal("budget"), scope: BudgetScope, spentUsd: z.number(), limitUsd: z.number() });
export type TaskHold = z.infer<typeof TaskHold>;

const usd = z.number().min(0).max(1_000_000);
export const SetBudgetInput = z.strictObject({ limitUsd: usd.nullable() });
export type SetBudgetInput = z.infer<typeof SetBudgetInput>;
export const RaiseBudgetInput = z.strictObject({ limitUsd: usd });
export type RaiseBudgetInput = z.infer<typeof RaiseBudgetInput>;
