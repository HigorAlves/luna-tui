// `in_session` in the transition table: every state against every session event, and every other event against `in_session`.
import { TaskRoute, TaskState } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { LocalSessionError, NO_RETRIES, type PipelineEvent, SESSION_EVENTS, type Snapshot, TransitionError, transition } from "../transition.ts";

const at = (state: TaskState, over: Partial<Snapshot> = {}): Snapshot => ({ state, retries: { ...NO_RETRIES, total: 2 }, resumeTo: state === "paused_rate_limit" || state === "escalated" ? "implementing" : null, route: "feature", ...over });
const tried = (task: Snapshot, event: PipelineEvent): string => {
  try {
    const step = transition(task, event);
    return `${step.state}/${step.effect.kind}`;
  } catch (error) {
    if (error instanceof LocalSessionError) return error.code;
    if (error instanceof TransitionError) return "invalid_transition";
    throw error;
  }
};

/** One of each event the pipeline knows, the session's included: adding one without saying what it does here fails to compile. */
const EVENTS: { [K in PipelineEvent["type"]]: Extract<PipelineEvent, { type: K }> } = {
  start: { type: "start" },
  needs_context: { type: "needs_context" },
  context_given: { type: "context_given" },
  merged: { type: "merged" },
  stage_done: { type: "stage_done", outcome: "pass" },
  archive: { type: "archive", reason: "duplicate" },
  answered: { type: "answered" },
  replied: { type: "replied" },
  approved: { type: "approved" },
  sent_back: { type: "sent_back" },
  rate_limited: { type: "rate_limited" },
  window_reset: { type: "window_reset" },
  abort: { type: "abort" },
  pr_watch: { type: "pr_watch", what: "merged" },
  stop: { type: "stop" },
  crash: { type: "crash", error: "x" },
  over_budget: { type: "over_budget", reason: "x" },
  restore: { type: "restore" },
  session_taken: { type: "session_taken" },
  session_released: { type: "session_released" },
  session_finished: { type: "session_finished" },
  session_merged: { type: "session_merged" },
};

const FROM_IN_SESSION: Record<PipelineEvent["type"], string> = {
  session_released: "draft/move",
  session_finished: "closed/done",
  session_merged: "closed/done",
  start: "local_session",
  archive: "local_session",
  merged: "local_session",
  restore: "invalid_transition",
  session_taken: "invalid_transition",
  needs_context: "invalid_transition",
  context_given: "invalid_transition",
  stage_done: "invalid_transition",
  answered: "invalid_transition",
  replied: "invalid_transition",
  approved: "invalid_transition",
  sent_back: "invalid_transition",
  rate_limited: "invalid_transition",
  window_reset: "invalid_transition",
  abort: "invalid_transition",
  pr_watch: "invalid_transition",
  stop: "invalid_transition",
  crash: "invalid_transition",
  over_budget: "invalid_transition",
};

describe("a ticket a session holds, against every event", () => {
  it.each(Object.keys(EVENTS) as PipelineEvent["type"][])("%s", (type) => {
    for (const route of TaskRoute.options) expect(tried(at("in_session", { route }), EVENTS[type]), route).toBe(FROM_IN_SESSION[type]);
  });

  it("keeps the retries and names why a merge closed it", () => {
    expect(transition(at("in_session"), { type: "session_released" })).toMatchObject({ retries: { total: 2 }, resumeTo: null });
    expect(transition(at("in_session"), { type: "session_merged" }).reason).toBe("the PR was merged");
    expect(transition(at("in_session"), { type: "session_finished" }).reason).toBeUndefined();
  });

  it("is not moved by a stage's outcome, whatever it was", () => {
    for (const outcome of ["pass", "fail", "needs_input", "test_change", "escalated"] as const) expect(tried(at("in_session"), { type: "stage_done", outcome })).toBe("invalid_transition");
  });
});

describe("the session's events, against every state", () => {
  // The in_session state is covered by the table above.
  it("refuses every session event on every state but a feature draft's session_taken", () => {
    for (const state of TaskState.options.filter((s) => s !== "in_session")) {
      for (const route of TaskRoute.options) {
        for (const type of SESSION_EVENTS) {
          const got = tried(at(state, { route }), EVENTS[type]);
          expect(got, `${state}: ${type} on ${route}`).toBe(type === "session_taken" && state === "draft" && route === "feature" ? "in_session/move" : "invalid_transition");
        }
      }
    }
  });
});
