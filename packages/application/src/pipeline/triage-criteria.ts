// Triage's criteria on the task (FI-001): the ticket's, refined until a test can fail them and added to, replace the ticket's list when triage
// sends the card to the plan stage. The planner reads them as `task.criteria`, a data block, never as the machine's own words.
import type { TaskState } from "@hardness/contracts";
import type { PipelineEvent, Step } from "@hardness/domain/tasks";

/** A task's criteria at most: the count and the length a split's origin and the size estimate read (`SplitChild` origin, `size-estimate.ts`). */
export const CRITERIA_MAX = 20;
export const CRITERION_CHARS = 500;

/** The criteria triage's pass stores on the task, or undefined to leave them: only a pass from triage that runs the plan stage next (the plan
 *  outcome or the fast lane), and only a list with at least one non-blank text. A reply or an archive waits at a gate and keeps the ticket's. */
export function triagedCriteria(from: TaskState, event: PipelineEvent, step: Step, detail: Record<string, unknown> | undefined): string[] | undefined {
  if (from !== "triage" || event.type !== "stage_done" || event.outcome !== "pass") return undefined;
  if (event.triage === "conversation" || event.triage === "archive") return undefined;
  if (step.effect.kind !== "run" || step.effect.stage !== "test_design") return undefined;
  const raw = detail?.criteria;
  if (!Array.isArray(raw)) return undefined;
  const texts = raw
    .filter((c): c is string => typeof c === "string")
    .map((c) => c.trim())
    .filter((c) => c.length > 0)
    .slice(0, CRITERIA_MAX)
    .map((c) => c.slice(0, CRITERION_CHARS));
  return texts.length > 0 ? texts : undefined;
}
