// The machine's own scan of bridged MCP calls (RFC 0012, Track C). The stage sends a bridged call through the checks mailbox, and agent code
// can write that mailbox without asking the factory's gate. So the machine scans the arguments before it serves the call, with the same
// pure scan the factory runs. A call that is blocked for the run's policy gets a fixed-word refusal. The caller holds an untrusted card.
import { type StageGuard, type StageInput, scanCall, ticketHostsOf } from "@hardness/contracts";

import type { GuardEntry } from "@application/shared/ports/sandbox.ts";

/** What the stage reads when the machine refuses a bridged call. Fixed words. */
export const BRIDGE_BLOCKED = "The stage guard blocked this call. Do not try another way to do it.";

export interface BridgeGuard {
  /** The refusal for a call, or null when it may go on. A refused call is also recorded in `entries`. */
  screen(request: { server: string; tool: string; args: unknown }): string | null;
  /** The calls the scan found, in order: `blocked` ones in block mode, `flagged` ones in log mode. */
  readonly entries: GuardEntry[];
}

export function bridgeGuard(policy: StageGuard | null, input: StageInput): BridgeGuard | null {
  if (!policy || policy.mode === "off") return null;
  const hosts = ticketHostsOf(input);
  const entries: GuardEntry[] = [];
  return {
    entries,
    screen(request) {
      const scan = scanCall({ tool: "tool", input: request.args ?? {} }, { blockSeverity: policy.blockSeverity, ticketHosts: hosts, taskBranch: null, branchPrefix: "task/", workRoot: "/work", outRoot: "/out", ciTask: false });
      if (scan.verdict !== "blocked") return null;
      const blocking = policy.mode === "block";
      entries.push({
        id: entries.length + 1,
        verdict: blocking ? "blocked" : "flagged",
        tool: `${request.server}.${request.tool}`.slice(0, 64),
        signals: scan.findings,
        reason: blocking ? BRIDGE_BLOCKED : "The stage guard would block this call in block mode.",
        source: "machine",
        judge: "none",
      });
      return blocking ? BRIDGE_BLOCKED : null;
    },
  };
}
