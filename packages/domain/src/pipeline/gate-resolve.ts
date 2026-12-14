// What the machine does with a stop the `gate_resolve` decision answered. Pure: the decision proposes, this code disposes.
//
// The decision may only retry, grant one command for one run, or (in `wide`) send the card back to Plan. A grant names one command of
// CHECK_COMMANDS: never git push, a credential, a host, docker or ssh. A stop the STOPS table keeps for a person stays with a person, and
// the same stop back after a resolution goes to a person, so a resolution is never tried twice.
import { CHECK_COMMANDS } from "@hardness/contracts";

import type { StopKind } from "./gate-auto.ts";

export type AutoResolveMode = "off" | "safe" | "wide";

/** The stops a retry, a grant or a new plan can fix. Every other kind keeps its STOPS answer. */
export const RESOLVABLE_STOPS: ReadonlySet<StopKind> = new Set(["env_broken", "other", "stage_failed", "crash", "loop_guard", "no_progress"]);

const GRANTABLE: ReadonlySet<string> = new Set(CHECK_COMMANDS);

/** The commands of `commands` that a grant may name, each once. */
export type GrantableCommand = (typeof CHECK_COMMANDS)[number];
export const grantable = (commands: readonly string[] | undefined): GrantableCommand[] => [...new Set((commands ?? []).filter((c): c is GrantableCommand => GRANTABLE.has(c)))];

export interface ResolveInput {
  mode: AutoResolveMode;
  kind: StopKind;
  /** The decision's answer (`action`, `command`), or null when it did not run. */
  answer: Record<string, unknown> | null;
  /** The decision's verdict over its bars: only `proceed` is acted on. */
  verdict: "proceed" | "flag" | "ask" | "skipped";
  /** A resolution already answered this same stop (same signature) on the card. */
  resolvedBefore: boolean;
}

export type Resolution = { action: "retry" } | { action: "grant"; commands: string[] } | { action: "replan" } | { action: "person"; why: string };

const choiceOf = (answer: Record<string, unknown> | null, key: string): string | null => {
  const value = (answer?.[key] as { choice?: unknown } | undefined)?.choice;
  return typeof value === "string" ? value : null;
};

const person = (why: string): Resolution => ({ action: "person", why });

export function resolveGate(input: ResolveInput): Resolution {
  if (input.mode === "off") return person("automatic resolving is off (policy.auto_resolve: off)");
  if (!RESOLVABLE_STOPS.has(input.kind)) return person("only a person answers this kind of stop");
  if (input.resolvedBefore) return person("the same stop came back after the machine resolved it: a person looks at why");
  // Every kind here has the table's own automatic answer: an unsure decision keeps it, so the decision never answers less than the machine did before.
  if (input.verdict !== "proceed" || input.answer === null) return { action: "retry" };
  switch (choiceOf(input.answer, "action")) {
    case "retry":
      return { action: "retry" };
    case "grant": {
      const command = choiceOf(input.answer, "command");
      return command !== null && GRANTABLE.has(command) ? { action: "grant", commands: [command] } : person("the decision asked for a command the machine never grants");
    }
    case "replan":
      return input.mode === "wide" ? { action: "replan" } : person("a new plan needs policy.auto_resolve: wide");
    default:
      return person("the decision said a person must decide");
  }
}
