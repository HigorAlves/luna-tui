// `settings/machine` (RFC 0015, B9; projects-contract.md): the machine-wide values a person changes from Luna, applied with no restart. The environment's
// values are copied once as the first ones; after that the database wins. Structural settings are answered read-only in `fixed`, a restart away.
import { z } from "zod";

import { EngineBudgets } from "../engines/engines.ts";

/** A clock: `30m`, `4h`, `3d`, or `off`. */
const Clock = z.string().regex(/^(?:[1-9]\d*[mhd]|off)$/, "a duration like 30m, 4h, 3d, or off");
const Positive = z.number().int().min(1);

export const MachineValues = z.strictObject({
  maxConcurrent: Positive.max(64),
  /** Null: no cap per repository (as `MACHINE_MAX_PER_REPO` unset). */
  maxPerRepo: Positive.max(64).nullable(),
  /** Per-stage caps stay `MACHINE_MAX_PER_STAGE` (stage=n pairs, read-only in `fixed`): one number cannot say them, so only null is taken. */
  maxPerStage: z.null(),
  taskBudgetUsd: z.number().positive().nullable(),
  /** The day's default, under `PUT /budgets/day/{day}`. */
  dayBudgetUsd: z.number().positive().nullable(),
  engineBudgets: EngineBudgets,
  intervals: z.strictObject({
    githubPrsSeconds: Positive,
    /** Null: each repository's `ship.poll_minutes`. */
    shipPollMinutes: Positive.nullable(),
    /** Null: the graph watch is off. */
    graphMinutes: Positive.nullable(),
  }),
  issueIntake: z.strictObject({ repos: z.array(z.string().regex(/^[\w.-]+\/[\w.-]+$/, "a repository like owner/name")).max(200), label: z.string().min(1).max(100), everySeconds: Positive }),
  /** 0 keeps them. */
  retention: z.strictObject({ runsDays: z.number().int().min(0), worktreesDays: z.number().int().min(0) }),
  sla: z.strictObject({ gate: Clock, cycle: Clock }),
});
export type MachineValues = z.infer<typeof MachineValues>;

export const FixedSetting = z.object({ name: z.string(), value: z.string().nullable(), restart: z.literal(true) });
export type FixedSetting = z.infer<typeof FixedSetting>;
