// The stage guard holds an untrusted card for a person. A sub-run that the guard held must end its whole stage held, not fail like any other run.
import type { StageResult } from "./ports.ts";

/** Whether the run ended because the stage guard blocked a tool call on an untrusted ticket. */
export const isGuardBlocked = (result: Pick<StageResult, "outcome" | "detail">): boolean => result.outcome === "escalated" && result.detail?.escalation === "guard_blocked";
