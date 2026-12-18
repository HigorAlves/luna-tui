// The scoreboard's fixed rules: the time-to-PR targets, the stages that are waits, and why a run failed.

/** Minutes from a task's first run to its open PR, by size. XL and unknown sizes have no target. */
export const PR_TARGET_MINUTES: Readonly<Record<string, number>> = { S: 30, M: 120, L: 240 };

export const prTargetMinutes = (size: string | null): number | null => (size === null ? null : (PR_TARGET_MINUTES[size] ?? null));

/** Stages that wait on a person or a system; their time is not work. */
export const SCOREBOARD_SKIPPED_STAGES: ReadonlySet<string> = new Set(["awaiting_ship", "evidence"]);

export type FailureCause = "sweep" | "scope" | "uncommitted" | "check_command" | "git" | "max_turns" | "schema" | "model_call" | "aborted" | "escalated" | "review_findings" | "other";

/** The first matching rule wins; an aborted run is `aborted` whatever its error says. */
export function failureCause(run: { status: string; outcome: string | null; error: string | null; stage?: string }): FailureCause {
  if (run.status === "aborted") return "aborted";
  const error = run.error ?? "";
  // Verify fails with no error text when its review found blockers: the findings are the reason, and they go back to Build.
  if (error === "" && run.outcome === "fail" && run.stage === "verifying") return "review_findings";
  if (error === "") return run.outcome === "escalated" ? "escalated" : "other";
  if (error.startsWith("the regression sweep failed:")) return "sweep";
  if (error.startsWith("scope check failed:")) return "scope";
  if (error.startsWith("implementer left uncommitted changes") || error.startsWith("verifying left uncommitted changes")) return "uncommitted";
  if (/^`[^`]*` failed:/.test(error)) return "check_command";
  if (error.startsWith("git ")) return "git";
  if (error.includes("maximum number of turns")) return "max_turns";
  if (error.includes("OUTPUT_SCHEMA_NOT_FULFILLED") || error.startsWith("answer off the") || error.startsWith("no structured output")) return "schema";
  if (error.includes("MODEL_CALL_FAILED")) return "model_call";
  return "other";
}
