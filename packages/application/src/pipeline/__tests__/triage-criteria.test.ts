import { describe, expect, it } from "vitest";

import { NO_RETRIES, type PipelineEvent, transition } from "@hardness/domain/tasks";
import type { TaskState } from "@hardness/contracts";

import { CRITERIA_MAX, CRITERION_CHARS, triagedCriteria } from "../triage-criteria.ts";

type Snapshot = Parameters<typeof transition>[0];
const at = (state: TaskState): Snapshot => ({ state, retries: NO_RETRIES, resumeTo: null, route: "feature" }) as unknown as Snapshot;

/** What `apply` hands the helper: the state before, the event, the step the transition took, and the stage's detail. */
function stored(event: PipelineEvent, detail: Record<string, unknown> | undefined, from: TaskState = "triage") {
  const task = at(from);
  return triagedCriteria(from, event, transition(task, event), detail);
}

const refined = ["A bad password shows `Wrong password` under the field", "Five failed tries lock the account for 15 minutes"];

describe("triagedCriteria (FI-001)", () => {
  it("stores triage's criteria when it passes with the plan outcome", () => {
    expect(stored({ type: "stage_done", outcome: "pass", triage: "plan" }, { outcome: "plan", criteria: refined })).toEqual(refined);
  });

  it("stores them on the fast lane, and when the outcome is absent (it means plan)", () => {
    expect(stored({ type: "stage_done", outcome: "pass", triage: "fast_lane" }, { criteria: refined })).toEqual(refined);
    expect(stored({ type: "stage_done", outcome: "pass" }, { criteria: refined })).toEqual(refined);
  });

  it("leaves the ticket's criteria on a reply or an archive", () => {
    expect(stored({ type: "stage_done", outcome: "pass", triage: "conversation" }, { criteria: refined })).toBeUndefined();
    expect(stored({ type: "stage_done", outcome: "pass", triage: "archive" }, { criteria: refined })).toBeUndefined();
  });

  it("leaves them when triage did not pass, or the step is not triage's", () => {
    expect(stored({ type: "stage_done", outcome: "fail" }, { criteria: refined })).toBeUndefined();
    expect(stored({ type: "stage_done", outcome: "pass" }, { criteria: refined }, "test_design")).toBeUndefined();
  });

  it("replaces only with a non-empty list of texts", () => {
    const pass: PipelineEvent = { type: "stage_done", outcome: "pass", triage: "plan" };
    expect(stored(pass, { criteria: [] })).toBeUndefined();
    expect(stored(pass, { criteria: ["  ", "", 3, null] })).toBeUndefined();
    expect(stored(pass, {})).toBeUndefined();
    expect(stored(pass, undefined)).toBeUndefined();
    expect(stored(pass, { criteria: "one" })).toBeUndefined();
    expect(stored(pass, { criteria: [" kept ", 7, ""] })).toEqual(["kept"]);
  });

  it("caps the count and the length to the task's criteria limits", () => {
    const many = Array.from({ length: CRITERIA_MAX + 5 }, (_, i) => `criterion ${i + 1}`);
    const out = stored({ type: "stage_done", outcome: "pass", triage: "plan" }, { criteria: [...many.slice(0, 1).map(() => "x".repeat(CRITERION_CHARS + 100)), ...many] })!;
    expect(out).toHaveLength(CRITERIA_MAX);
    expect(out[0]).toHaveLength(CRITERION_CHARS);
    expect(out.at(-1)).toBe(`criterion ${CRITERIA_MAX - 1}`);
  });
});
