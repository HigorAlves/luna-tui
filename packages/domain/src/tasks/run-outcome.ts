// How a finished stage run reads on a chart: passed, stopped to ask a person, or failed.
import type { RunOutcome } from "@hardness/contracts";

/** Null for a run that has not finished (running, paused, aborted). */
export function runOutcomeOf(status: string, outcome: string | null): RunOutcome | null {
  if (status === "passed") return outcome === "needs_input" ? "needs_you" : "passed";
  if (status === "failed") return outcome === "escalated" ? "needs_you" : "failed";
  return null;
}
