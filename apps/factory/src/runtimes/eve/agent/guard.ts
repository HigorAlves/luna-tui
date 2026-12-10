// The core guards (apps/factory/src/core/guards/guards.ts) as eve tool approvals: a refused call never starts and the model
// reads the reason (the spike's finding; eve's hooks fire only after the fact). The policy is the
// stage's, passed by the runner in LUNA_EVE_GUARD; without one every guarded call is refused.
import type { ApprovalStatus } from "eve/tools/approval";

import { type GuardContext, type GuardedCall, checkCall } from "../../../core/guards/guards.ts";
import { GUARD_JUDGE_WAIT_MS } from "../../../core/guards/judge-client.ts";
import { bridge } from "./bridge.ts";

function policy(): GuardContext {
  try {
    return JSON.parse(process.env.LUNA_EVE_GUARD ?? "") as GuardContext;
  } catch {
    return { writable: false, commands: [], workRoot: "/nonexistent", outRoot: "/nonexistent", roots: { scratch: "/nonexistent" } };
  }
}

/** How a native subagent's policy differs from the stage's: its child run is read-only, with its own commands. */
export type Narrowing = Pick<GuardContext, "writable" | "commands">;

/** Why one call may not run, or null; a native subagent's call is checked against the stage's policy narrowed to its own. */
export function refusal(tool: GuardedCall["tool"], input: unknown, narrow?: Narrowing): string | null {
  const decision = checkCall({ tool, input }, { ...policy(), ...narrow });
  return decision.allow ? null : decision.reason;
}

/** What the runner's gate needs to name one call: eve's call id, the tool's own name, and what a write adds. The id is the same on a replay or a recheck, so the runner answers once. */
export interface CallInfo {
  id: string;
  rawTool: string;
}

const GUARD_FAULT = "The stage guard could not check this call. It stays blocked.";
/** The bridge call waits for the judge's whole wait and a margin. */
const GUARD_BRIDGE_MS = GUARD_JUDGE_WAIT_MS + 5_000;

/** Whether the runner's tool-call gate (RFC 0012) is on for this run, and whether a fault in it lets the call through (a trusted ticket). */
const gateOn = (): boolean => process.env.LUNA_EVE_GUARD_ON === "1";
const gateOpen = (): boolean => process.env.LUNA_EVE_GUARD_OPEN === "1";

const denied = (reason: string): ApprovalStatus => ({ type: "denied", reason });

/** The approval for one call: run it, or refuse it with the reason. The hard policy decides first. With the runner's gate on, its decision goes to
 *  the gate over the bridge. The approval may be async: eve awaits it with no time limit and passes `abortSignal` for the turn's end.
 *  The gate's answer is final. A call the hard policy refused is still sent, so an attack it stops still ends an untrusted run. */
export async function approve(tool: GuardedCall["tool"], input: unknown, narrow?: Narrowing, call?: CallInfo): Promise<ApprovalStatus> {
  const reason = refusal(tool, input, narrow);
  if (!call || !gateOn()) return reason === null ? "not-applicable" : denied(reason);
  try {
    const content = tool === "write" && typeof (input as { content?: unknown } | undefined)?.content === "string" ? (input as { content: string }).content : undefined;
    const answer = (await bridge("guard", { id: call.id, rawTool: call.rawTool, tool, input, ...(content !== undefined && { content }), hard: reason === null ? { allow: true } : { allow: false, reason } }, GUARD_BRIDGE_MS)) as { allow?: unknown; reason?: unknown } | null;
    if (typeof answer?.allow !== "boolean") throw new Error("the gate's answer is not a decision");
    if (answer.allow) return reason === null ? "not-applicable" : denied(reason);
    return denied(typeof answer.reason === "string" && answer.reason !== "" ? answer.reason : GUARD_FAULT);
  } catch {
    // A fault in the bridge: the hard policy's refusal stands; otherwise a trusted ticket goes on and an untrusted one stops.
    if (reason !== null) return denied(reason);
    return gateOpen() ? "not-applicable" : denied(GUARD_FAULT);
  }
}

/** eve's file tools name their target `filePath`; the guards read `path`. A write's `content` goes to the scan. */
export const fileInput = (input: unknown): { path: unknown; content: unknown } => ({ path: (input as { filePath?: unknown } | undefined)?.filePath, content: (input as { content?: unknown } | undefined)?.content });

/** eve's glob and grep search a folder `path` (the workspace when absent). Glob's `pattern` is a file pattern. Grep's `pattern` is the text it looks for (`search`), and its
 *  `glob` the files it looks in. */
export const searchInput = (input: unknown, tool: "glob" | "grep"): { path: unknown; pattern: unknown; search?: unknown } => {
  const fields = (input ?? {}) as { path?: unknown; pattern?: unknown; glob?: unknown };
  return tool === "grep" ? { path: fields.path ?? ".", pattern: fields.glob, search: fields.pattern } : { path: fields.path ?? ".", pattern: fields.pattern };
};
