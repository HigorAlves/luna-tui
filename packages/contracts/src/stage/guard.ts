// The tool-call guard's contract (RFC 0012). It holds the policy the machine hands a stage.
// It also holds the requests and answers that the factory and the machine pass through the run's mailboxes.
import { z } from "zod";

import { GuardMode, Severity } from "../egress/machine-policy.ts";

/** One thing the scan found in a call: a rule's id, how serious it is, and a short title. */
export const GuardFinding = z.object({ id: z.string().max(80), severity: Severity, title: z.string().max(120) });
export type GuardFinding = z.infer<typeof GuardFinding>;

/** The policy for one stage run. The machine sets it; the factory enforces it on every tool call. */
export const StageGuard = z.object({
  trust: z.enum(["trusted", "untrusted"]),
  mode: GuardMode,
  /** The lowest severity that blocks. The machine already lowers it from high to medium for an untrusted card with no judge. */
  blockSeverity: Severity,
  /** The machine answers guard requests for this run. */
  judge: z.boolean(),
  /** What a judge timeout or error means: true denies the call. */
  failClosed: z.boolean(),
  /** This run fixes CI, so edits to CI files score low. */
  ciTask: z.boolean().optional(),
  /** The hosts the repo's sandbox already allows (`sandbox.egress.allow` patterns): a ticket that names one makes it no lure. */
  knownHosts: z.array(z.string().max(255)).max(100).optional(),
  /** The read-only folder in the container where the machine writes judge answers. The factory reads answers only from here. */
  answers: z.string().max(200).optional(),
});
export type StageGuard = z.infer<typeof StageGuard>;

/** A call the factory asks the machine's judge about. It goes to `/out/checks` as `guard-request-<nonce>-<n>.json`. */
export const GuardRequest = z.object({
  nonce: z.string().regex(/^[0-9a-f]{8}$/),
  /** A random number, not a count: the agent cannot guess the next request id. */
  n: z.number().int().min(1).max(2_147_483_647),
  tool: z.string().max(64),
  args: z.string().max(8000),
  findings: z.array(GuardFinding).max(10),
});
export type GuardRequest = z.infer<typeof GuardRequest>;

/** The text that both sides hash for one request: its fields in a fixed order. The factory and the machine must agree on it. */
export function guardRequestCanon(request: GuardRequest): string {
  return JSON.stringify([request.nonce, request.n, request.tool, request.args, request.findings.map((f) => [f.id, f.severity, f.title])]);
}

/** The judge's answer. The machine writes it as `guard-answer-<nonce>-<n>.json` in the read-only answer folder. `requestHash` is the sha256 (hex) of the request the machine judged, from `guardRequestCanon`. */
export const GuardAnswer = z.object({ verdict: z.enum(["allow", "block"]), reason: z.string().max(300), requestHash: z.string().regex(/^[0-9a-f]{64}$/) });
export type GuardAnswer = z.infer<typeof GuardAnswer>;

/** The file name prefixes in the mailbox: `<name>-<nonce>-<n>.json`. `block` is the notice the factory writes before it ends an untrusted run, so the machine stops the container. */
export const GUARD_MAILBOX = { request: "guard-request", answer: "guard-answer", block: "guard-block" } as const;

/** What the factory writes as the run's error when its gate ended an untrusted run. The machine reads `result.json` for it as a second check, and holds the run when it finds it. */
export const GUARD_RUN_ENDED = "The stage guard blocked a call on a ticket from outside the team.";
