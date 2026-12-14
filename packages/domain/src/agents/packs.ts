// What `GET /packs` says about each pack: the registry's own fields, and the task states it runs
// in, as the stage runners in bootstrap/stages.ts use it. Pure.
import { PACKS, type Pack, type PackId, type PackInfo, type TaskState } from "@hardness/contracts";

/** Packs that do not run in the task state of their own name. */
const RUNS_IN: Partial<Record<PackId, TaskState[]>> = {
  // The plan stage: the planner runs first, then test design, both in the test_design state.
  plan: ["test_design"],
  plan_fast: ["test_design"],
  // The plan stage opens with the code map, read from the repo's graph.
  code_map: ["test_design"],
  test_design_fast: ["test_design"],
  // The plan council runs after plan_check, inside the plan stage.
  council_security: ["test_design"],
  council_second: ["test_design"],
  // The question council runs inside triage, before a person is asked.
  question_council: ["triage"],
  // Build's tests step runs inside the implementing stage, before the implementer.
  build_tests: ["implementing"],
  // The inboxes' packs and the decision pack callers run on demand: no task, so no task state.
  slack_triage: [],
  jira_intake: [],
  triage_signals: [],
  // Decisions on a plan context, run on demand by the plan stage.
  risk_score: [],
  coverage_check: [],
  plan_check: [],
  // Decisions on the Build stage's work, run on demand by the build watch.
  red_check: [],
  scope_check: [],
  // A decision on why Build escalated, run on demand by the pipeline.
  escalation_reason: [],
  // A decision on what to do with a stop the machine may answer, run on demand by the pipeline.
  gate_resolve: [],
  // Decisions on Verify's work, run on demand by the verify and e2e stages.
  finding_classify: [],
  // A decision on a helper's review finding, run on demand by the PR review.
  finding_confirm: [],
  // A decision on one of our review threads, run on demand by a PR re-review.
  thread_settle: [],
  // A decision on a review finding against a comment already on the PR, run on demand by the PR review.
  already_raised: [],
  // A decision on the activity after our review, run on demand by a PR re-review.
  rereview_worth: [],
  // A decision on a PR's risk, run on demand by a PR review.
  pr_risk: [],
  // A decision on one acceptance criterion against a PR's diff, run on demand by a PR review.
  criteria_met: [],
  // A decision on a PR's diff against the PR's own description, run on demand by a PR review.
  description_met: [],
  e2e_failure_cause: [],
  ci_failure_class: [],
  frame_privacy: [],
  // A decision on the evidence context, run on demand by the evidence stage.
  evidence_format: [],
  // Decisions on change size, run on demand by the plan stage, the Ticket Machine and the split loop.
  size_estimate: [],
  split_check: [],
  decompose: [],
  // The video pipeline runs inside evidence, sub-run by sub-run; `evidence` stays first in PACKS so the state still picks it.
  video_script: ["evidence"],
  recording: ["evidence"],
  video_qa: ["evidence"],
  video_fix: ["evidence"],
  // Ship's decisions, run on demand by the ship monitor and the retro.
  event_class: [],
  comment_intent: [],
  fix_scope: [],
  evidence_valid: [],
  worth_learning: [],
  intake_dedup: [],
  ticket_validity: [],
  ticket_safety: [],
  ticket_assess: [],
  conversation_assess: [],
  conversation_relation: [],
  pr_link: [],
  conversation_reply: [],
  ticket_recommend: [],
  ticket_reply: [],
  // The loop guard's judge and its redirect writer, run on demand by the build watch.
  loop_judge: [],
  guard_judge: [],
  loop_redirect: [],
  // The fact proposer, run on demand when a card closes.
  fact_propose: [],
  // Drafts an answer inside the shipping stage's monitor; `reviewing_memory` stays first in PACKS so the state still picks it.
  pr_reply: ["awaiting_ship"],
  eval_judge: [],
  chat_triage: [],
  // The foreman, run on demand by POST /foreman.
  foreman: [],
  // The design-spec writer, a sub-run of the plan stage and on demand (POST /design/spec); never a stage of its own.
  design_spec: [],
  // The accessibility auditor, a sub-run of the e2e stage and on demand (POST /design/audit); the e2e stage's own pack stays `e2e`.
  a11y_audit: [],
  // The parity reviewer, a sub-run of the e2e stage after a passing browser run; never a stage of its own.
  design_parity: [],
  // The implementer's writable helper, started and picked by the machine from the implementing stage (RFC 0013, phase 5); never a stage of its own.
  ui_design: [],
  // The ticket planner, run on demand by POST /ticket-chat.
  ticket_chat: [],
  // Change management's exception explainer, run on demand by the compliance job.
  change_exceptions: [],
  // The compliance lead, run by the PR review and by Verify as a sub-run when the repo declares a regime; never a stage of its own.
  compliance_review: [],
  // The dedicated passes of a PR review, run by the PR review as sub-runs beside `reviewing` on every PR; never a stage of their own.
  review_security: [],
  review_migration: [],
  review_iac: [],
  review_second: [],
  review_supply: [],
  review_privacy: [],
  review_patterns: [],
  // The quarterly access review, run on demand by the access review job.
  access_review: [],
  // The incident job asks it when an incident starts and when it resolves.
  breach_assess: [],
  // The weekly status job asks it before it writes the report.
  capacity_check: [],
  // The weekly status report, run on demand by its job.
  status_report: [],
  // Writes the postmortem when an incident resolves.
  postmortem: [],
  // The docs-drift note, run by Verify as a sub-run when the repo has docs; advisory and never a stage of its own.
  docs_drift: [],
  // The questionnaire drafter, run on demand by the questionnaire job.
  questionnaire: [],
  // The vulnerability triage, run on demand by the vulns job: one call for each new alert.
  vuln_triage: [],
  // The release writer, run on demand by POST /compliance/release-notes.
  release_notes: [],
};

/** The task states in which the pipeline runs the pack. */
export function packStates(id: PackId): TaskState[] {
  return RUNS_IN[id] ?? [id as TaskState];
}

/** The pack the pipeline runs in a task state, or null for a stage that runs none (delivering). */
export function packForState(state: TaskState): PackId | null {
  return (Object.keys(PACKS) as PackId[]).find((id) => packStates(id).includes(state)) ?? null;
}

/** Packs that advise a stage and never decide its outcome: a council reads the work, and the stage's own pack decides. */
const COUNCIL_PACKS: readonly PackId[] = ["council_security", "council_second", "question_council"];

/** The agent pack a task state's stage runs and escalations can be told apart for: the one agent pack that runs in the state, else null.
 *  Councils and decision packs are left out of the count: they never decide the stage's outcome (triage has `question_council` inside it).
 *  A state that several deciding agent packs run in (test_design: the planner, the test designer, the code map) records one stage run for all of them. */
export function soleAgentPackForState(state: TaskState): PackId | null {
  const agents = (Object.keys(PACKS) as PackId[]).filter((id) => PACKS[id].kind !== "decision" && !COUNCIL_PACKS.includes(id) && packStates(id).includes(state));
  return agents.length === 1 ? agents[0]! : null;
}

export function packInfo(pack: Pack): PackInfo {
  return {
    id: pack.id,
    agent: pack.kind === "decision" ? null : pack.agent,
    kind: pack.kind,
    engines: pack.engines,
    effort: pack.kind === "decision" ? null : pack.effort,
    writable: pack.writable,
    maxTurns: pack.maxTurns,
    timeoutMs: pack.timeoutMs,
    states: packStates(pack.id),
  };
}
