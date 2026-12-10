// The live tool-call gate (RFC 0012): one object per run that every runtime asks after the hard policy (`checkCall`).
// It scans the call and asks the machine's judge about a suspicious one. It records what it found as one `guard.call` event.
// On an untrusted ticket in block mode, it ends the run. Claude's PreToolUse hooks and eve's approvals both call `review`, so the engines cannot differ.
//
//   Hard policy refused and nothing found  -> the refusal, no event.
//   Only low findings                      -> as if nothing was found, no event.
//   Blocked, block mode, untrusted         -> block notice first (D10), then deny and end the run.
//   Blocked, block mode, trusted           -> deny the call; the run goes on (D1).
//   Blocked, log mode                      -> allow; event `flagged`.
//   Suspicious, block mode, with a judge   -> ask the judge. A timeout is closed for untrusted, open for trusted (D9).
//   Suspicious, anything else              -> allow; event `suspicious`.
//
// A call that `checkCall` refused is scanned too, so an attack the hard policy stops still ends an untrusted run (D8).
import { GUARD_RUN_ENDED, type GuardFinding, type ScanCall, type ScanContext, type StageGuard, type StageInput, scanCall, ticketHostsOf } from "@hardness/contracts";

import type { Emit } from "../events/events.ts";
import { type GuardDecision, branchPrefixFor } from "./guards.ts";
import type { GuardJudgeClient } from "./judge-client.ts";

/** What the factory enforces when the machine sent no policy: log only, as an untrusted card. */
export const DEFAULT_GUARD_POLICY: StageGuard = { trust: "untrusted", mode: "log", blockSeverity: "high", judge: false, failClosed: true };

/** What a call gets once the guard ended the run. */
export const ENDED_REASON = "The stage guard ended this run. Do not call more tools.";
const STOP = "Do not try another way to do it.";
const JUDGE_BLOCKED = "The judge found this call unsafe.";
const JUDGE_SILENT = "The stage guard could not check this call in time. It stays blocked.";
const TITLES_IN_REASON = 2;

export interface ReviewedCall {
  /** The runtime's id for the call, for the event. */
  id: string;
  /** The tool's name in the runtime's words, for the event. */
  rawTool: string;
  scan: ScanCall;
  /** What `checkCall` decided. */
  hard: GuardDecision;
}

export interface ToolCallGuard {
  /** The final decision for one call. Never throws. */
  review(call: ReviewedCall): Promise<GuardDecision>;
  /** Why the guard ended the run, or null. */
  readonly ended: string | null;
  /** Calls `listener` with the reason when the guard ends the run, or at once when it already has. */
  onEnd(listener: (reason: string) => void): void;
}

export interface ToolCallGuardOptions {
  policy: StageGuard | undefined;
  input: StageInput;
  paths: { work: string; out: string };
  /** The judge and the block notice; null without a checks folder. */
  judge: GuardJudgeClient | null;
  emit: Emit;
}

const blockedReason = (findings: GuardFinding[], extra?: string): string =>
  ["The stage guard blocked this call.", ...(extra ? [extra] : []), ...findings.slice(0, TITLES_IN_REASON).map((f) => f.title), STOP].join(" ");

/** The arguments of a call, flattened and cut, for the judge. The machine applies its own caps again. */
function argsOf(scan: ScanCall): string {
  const parts: string[] = [];
  const input = scan.input;
  if (typeof input === "object" && input !== null) {
    for (const value of Object.values(input as Record<string, unknown>)) if (typeof value === "string") parts.push(value);
  }
  if (typeof scan.content === "string" && scan.content !== "") parts.push(scan.content);
  return parts.join(" ").replace(/\s+/g, " ").trim().slice(0, 8000);
}

export function toolCallGuard(o: ToolCallGuardOptions): ToolCallGuard {
  const policy = o.policy ?? DEFAULT_GUARD_POLICY;
  const scanContext: ScanContext = (() => {
    const task = o.input.task;
    return {
      blockSeverity: policy.blockSeverity,
      ticketHosts: ticketHostsOf(o.input, policy.knownHosts),
      taskBranch: typeof task.branch === "string" && task.branch !== "" ? task.branch : null,
      branchPrefix: branchPrefixFor(task),
      workRoot: o.paths.work,
      outRoot: o.paths.out,
      ciTask: policy.ciTask === true,
    };
  })();
  let ended: string | null = null;
  const listeners: ((reason: string) => void)[] = [];

  const end = (reason: string): void => {
    if (ended !== null) return;
    ended = reason;
    for (const listener of listeners) {
      try {
        listener(reason);
      } catch {
        // A listener's fault never stops the others.
      }
    }
  };

  const record = (call: ReviewedCall, verdict: "blocked" | "flagged" | "suspicious", findings: GuardFinding[], judge: "allow" | "block" | "timeout" | "none", reason: string): void => {
    try {
      o.emit({ kind: "guard.call", payload: { id: call.id, tool: call.rawTool, verdict, findings, judge, reason: reason.slice(0, 500) } } as Parameters<Emit>[0]);
    } catch {
      // The record never changes the decision.
    }
  };

  /** The call is blocked: the notice first, so the machine stops the container whatever the container does next, then the end. */
  const block = (call: ReviewedCall, findings: GuardFinding[], judge: "block" | "timeout" | "none", denial: string, reason: string): GuardDecision => {
    record(call, "blocked", findings, judge, reason);
    if (policy.trust === "untrusted") {
      try {
        o.judge?.block({ tool: call.rawTool, findings, reason: denial });
      } catch {
        // A notice that fails leaves the post-run journal as the check.
      }
      end(GUARD_RUN_ENDED);
      return { allow: false, reason: denial };
    }
    // A trusted ticket keeps its own refusal reason when the hard policy already gave one.
    return call.hard.allow ? { allow: false, reason: denial } : call.hard;
  };

  async function decide(call: ReviewedCall): Promise<GuardDecision> {
    if (ended !== null) return { allow: false, reason: ENDED_REASON };
    if (policy.mode === "off") return call.hard;
    const scan = scanCall(call.scan, scanContext);
    // A call with only low findings is clean: it leaves no card event, so a real alert is not lost among them.
    if (scan.verdict === "clean") return call.hard;
    const { findings } = scan;
    const blocking = policy.mode === "block";

    if (scan.verdict === "blocked") {
      if (!blocking) {
        record(call, "flagged", findings, "none", "The stage guard would block this call in block mode.");
        return call.hard;
      }
      const denial = blockedReason(findings);
      return block(call, findings, "none", denial, denial);
    }

    if (scan.verdict === "suspicious" && blocking && policy.judge) {
      const answer = o.judge ? await o.judge.ask({ tool: call.rawTool.slice(0, 64), args: argsOf(call.scan), findings }, undefined) : "timeout";
      if (ended !== null) return { allow: false, reason: ENDED_REASON };
      if (answer === "timeout") {
        if (policy.failClosed) return block(call, findings, "timeout", blockedReason(findings, JUDGE_SILENT), JUDGE_SILENT);
        record(call, "suspicious", findings, "timeout", "The judge gave no answer in time. The call runs.");
        return call.hard;
      }
      if (answer.verdict === "block") return block(call, findings, "block", blockedReason(findings, JUDGE_BLOCKED), answer.reason || JUDGE_BLOCKED);
      record(call, "suspicious", findings, "allow", answer.reason || "The judge allowed this call.");
      return call.hard;
    }

    record(call, "suspicious", findings, "none", "The call is suspicious. It runs.");
    return call.hard;
  }

  return {
    async review(call) {
      try {
        return await decide(call);
      } catch {
        // An internal fault fails closed on an untrusted ticket and open on a trusted one.
        return policy.failClosed && policy.mode === "block" ? { allow: false, reason: JUDGE_SILENT } : call.hard;
      }
    },
    get ended() {
      return ended;
    },
    onEnd(listener) {
      if (ended !== null) {
        try {
          listener(ended);
        } catch {
          // Ignored, as above.
        }
        return;
      }
      listeners.push(listener);
    },
  };
}

