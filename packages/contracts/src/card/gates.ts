// What an escalated gate says about itself (`approvals.requested` of kind `escalated`), as one typed contract: the board renders these names, and
// every place that parks a card fills them. All optional: a gate written before this contract carries none of them.
import { z } from "zod";

/** Whose problem a stop is: the change, the base branch, the environment (network, disk, the sandbox), the harness itself, or not known. */
export const GateFault = z.enum(["change", "base", "environment", "harness", "unknown"]);
export type GateFault = z.infer<typeof GateFault>;

/**
 * When the machine will answer the gate by itself. `at` is the ISO time it will; `action` is whether it applies `options[0]` ("suggestion") or simply
 * runs the stage again ("retry"); `attempt` is which automatic answer this would be for this stop and `of` the ceiling; `held` is a person asking the
 * gate to wait, which stops every automatic answer until they take it back.
 */
export const GateAuto = z.object({
  at: z.string(),
  action: z.enum(["suggestion", "retry"]),
  attempt: z.number().int().min(1),
  of: z.number().int().min(1),
  held: z.boolean().optional(),
  /** The instruction the machine will answer with: an option that does not repeat what already failed on this card. Absent on rows older than it. */
  suggestion: z.string().optional(),
});
export type GateAuto = z.infer<typeof GateAuto>;

/** What the gate_resolve decision did at a stop: ran it again, granted commands for one run, sent the card back to Plan, or left it to a person (why). */
export const GateResolve = z.object({
  action: z.enum(["retry", "grant", "replan", "person"]),
  commands: z.array(z.string()).optional(),
  why: z.string().optional(),
});
export type GateResolve = z.infer<typeof GateResolve>;

/**
 * The fields of an escalation's gate. `options[0]` is the machine's suggestion, an instruction the next run can act on by itself; it is empty only when
 * nothing but a person can help. `auto: null` (or absent) means the gate waits for a person, and `autoOff` says why in a few words.
 */
export const GatePayload = z.object({
  /** One or two plain sentences: what stopped and why. No raw tool output. */
  reason: z.string().optional(),
  options: z.array(z.string()).optional(),
  fault: GateFault.optional(),
  /** The single most telling failing line, when there is one. */
  failing: z.string().optional(),
  /** What the machine already tried before it stopped. */
  tried: z.array(z.string()).optional(),
  auto: GateAuto.nullable().optional(),
  autoOff: z.string().optional(),
  /** What the gate_resolve decision did with this stop. On an open gate it is only ever `person`, with why: the gate waits for one. */
  resolve: GateResolve.optional(),
});
export type GatePayload = z.infer<typeof GatePayload>;

/** `POST /tasks/:id/gate/hold`: a person asks the open escalated gate to wait (`true`) or to go back to the clock (`false`). */
export const GateHoldInput = z.object({ hold: z.boolean() });
export type GateHoldInput = z.infer<typeof GateHoldInput>;

/** `POST /tasks/:id/budget` (RFC 0014): exempt the card from the machine's ceiling, or give it a ceiling of its own (`null` takes its own away). */
export const BudgetInput = z.union([z.object({ exempt: z.boolean() }).strict(), z.object({ ceilingUsd: z.number().positive().max(100_000).nullable() }).strict()]);
export type BudgetInput = z.infer<typeof BudgetInput>;
