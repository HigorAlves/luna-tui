// What the board's rules read of a task row and its open gate.
import type { TaskGate, TaskHold } from "@hardness/contracts";

import type { BoardFacts } from "./board-moves.ts";
import { cardOf } from "@domain/shared/card-fields.ts";
import type { TaskRow } from "./task.ts";

export const boardFactsOf = (row: TaskRow, gate: TaskGate | null, hold: TaskHold | null = null): BoardFacts => ({
  state: row.state,
  route: row.route,
  resumeTo: row.resumeTo,
  queued: row.queued,
  handoffPending: row.handoff?.pending === true,
  session: row.session ?? null,
  gate,
  worktree: row.worktreePath !== null,
  branch: row.branch !== null,
  merged: cardOf(row).mergedInto !== undefined,
  hold,
  notch: row.source?.kind === "notch",
});
