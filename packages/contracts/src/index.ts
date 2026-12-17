// Types shared by the machine and the board. HTTP and SSE shapes are in ./api.ts.
import { z } from "zod";

import type { Column } from "./card/columns.ts";
import type { SessionStage } from "./card/session.ts";

export * from "./api/api.ts";
export * from "./api/stream.ts";
export * from "./stage/stage.ts";
export * from "./stage/stage-files.ts";
export * from "./card/session.ts";
export * from "./planner/planner.ts";
export * from "./planner/budgets.ts";
export * from "./plan/coverage.ts";
export * from "./plan/plan-check.ts";
export * from "./plan/plan.ts";
export * from "./plan/split.ts";
export * from "./plan/size.ts";
export * from "./plan/entry-contract.ts";
export * from "./card/card.ts";
export * from "./card/backlog.ts";
export * from "./ticket/ticket.ts";
export * from "./ticket/context-complete.ts";
export * from "./stage/finding.ts";
export * from "./stage/reports.ts";
export * from "./card/card-events.ts";
export * from "./stage/scoring.ts";
export * from "./config/config-v22.ts";
export * from "./card/gates.ts";
export * from "./api/inbox.ts";
export * from "./api/ops.ts";
export * from "./egress/egress.ts";
export * from "./egress/machine-policy.ts";
export * from "./stage/events.ts";
export * from "./stage/guard.ts";
export * from "./guard/index.ts";
export * from "./packs/foreman.ts";
export * from "./ticket/ticket-chat.ts";
export * from "./design/design-parity.ts";
export * from "./design/design-report.ts";
export * from "./packs/packs.ts";
export * from "./models.ts";
export * from "./engines/engines.ts";
export * from "./packs/access.ts";
export * from "./packs/mcp.ts";
export * from "./economy/economy.ts";
export * from "./economy/cost.ts";
export * from "./economy/economy-vocabulary.ts";
export * from "./decisions/questions.ts";
export * from "./decisions/decisions.ts";
export { DECISION_ALLOWED, DECISION_DEFAULTS, DecisionDefault, DecisionDefaults, decisionEngines } from "./decisions/decision-defaults.ts";
export * from "./github/github.ts";
export * from "./slack/conversation.ts";
export * from "./slack/slack.ts";
export * from "./slack/slack-settings.ts";
export * from "./jira/jira.ts";
export * from "./jira/jira-settings.ts";
export * from "./compliance/compliance.ts";
export * from "./compliance/compliance-review.ts";
export * from "./compliance/docs-drift.ts";
export * from "./design/design.ts";
export * from "./design/design-spec.ts";
export * from "./design/a11y.ts";
export * from "./settings/settings.ts";

export * from "./card/columns.ts";

/** Every state a task can be in, from the stage graph in docs/architecture.md. */
export const TaskState = z.enum([
  "draft",
  "setup",
  "awaiting_setup",
  "triage",
  "awaiting_answers",
  "awaiting_approval",
  "test_design",
  "awaiting_test_check",
  "implementing",
  "escalated",
  "paused_rate_limit",
  "verifying",
  "e2e",
  // The design sign-off: a person looks at the frame beside the build (RFC 0013). Stops only when parity leaves something open.
  "awaiting_design",
  "delivering",
  "ci_watch",
  "evidence",
  "awaiting_ship",
  "shipping",
  "reviewing_memory",
  "closed",
  // Ended without shipping or closing: a duplicate, an SLA that ran out, a ticket not for an agent.
  "archived",
  // PR tasks: a code review of someone's PR, and addressing the review threads on yours.
  "reviewing",
  "addressing",
  // A PR task's last state: the PR is posted or fixed, and the card waits in Ship until it is merged or closed (the watch loop moves it).
  "pr_watch",
  // A session on someone's Mac holds the ticket (RFC 0015): no stage runs and no gate is open, so it is in none of the sets below.
  "in_session",
]);
export type TaskState = z.infer<typeof TaskState>;

/** The board column each task state is shown in: the one table; the board and the docs follow it. PR-task states keep their place. */
export const COLUMN_OF: Record<TaskState, Column> = {
  draft: "Intake",
  setup: "Intake",
  awaiting_setup: "Intake",
  triage: "Triage",
  awaiting_answers: "Triage",
  awaiting_approval: "Plan",
  test_design: "Plan",
  awaiting_test_check: "Plan",
  implementing: "Build",
  escalated: "Build",
  paused_rate_limit: "Build",
  verifying: "Verify",
  e2e: "Verify",
  awaiting_design: "Verify",
  delivering: "Verify",
  ci_watch: "Verify",
  evidence: "Evidence",
  awaiting_ship: "Ship",
  shipping: "Ship",
  reviewing_memory: "Ship",
  closed: "Done",
  archived: "Done",
  reviewing: "Verify",
  addressing: "Build",
  pr_watch: "Ship",
  in_session: "Build",
};

/** The column a card is shown in. A ticket a session holds is where the session says its stage is. A card that escalated, or paused on a rate limit, stays where its stage lives (the stage it resumes at), so a failed
 *  delivery or a conflict at the ship watch is not shown as Build work. With no resume stage recorded it takes its state's own column. */
export function columnOf(state: TaskState, resumeTo: TaskState | null | undefined, session?: { stage: SessionStage | null } | null): Column {
  if (state === "in_session") return session?.stage ?? COLUMN_OF.in_session;
  if ((state === "escalated" || state === "paused_rate_limit") && resumeTo && resumeTo !== "escalated" && resumeTo !== "paused_rate_limit") return COLUMN_OF[resumeTo];
  return COLUMN_OF[state];
}

/** States a task ends in: nothing moves it again. */
export const TERMINAL: ReadonlySet<TaskState> = new Set(["closed", "archived"]);
export const isTerminal = (state: TaskState): boolean => TERMINAL.has(state);

/** States where an agent or script is running a stage. */
export const RUNNING: ReadonlySet<TaskState> = new Set([
  "setup",
  "triage",
  "test_design",
  "implementing",
  "verifying",
  "e2e",
  "delivering",
  "ci_watch",
  "evidence",
  "shipping",
  "reviewing",
  "addressing",
]);

/** States where the pipeline waits for the user. The board shows these as "needs you". */
export const WAITING_ON_USER: ReadonlySet<TaskState> = new Set([
  "awaiting_setup",
  "awaiting_answers",
  "awaiting_approval",
  "awaiting_test_check",
  "awaiting_design",
  "awaiting_ship",
  "reviewing_memory",
  "escalated",
]);

/** States where a stage can run and, at another moment, a gate can be open: an open approval decides which it is. */
export const RUN_OR_GATE: ReadonlySet<TaskState> = new Set(["awaiting_ship", "reviewing_memory"]);

/** Whether a card in `state` waits on a person: a `RUN_OR_GATE` state only with an open gate. */
export const waitsOnPerson = (state: TaskState, gateOpen: boolean): boolean => (RUN_OR_GATE.has(state) ? gateOpen : WAITING_ON_USER.has(state));
export { JiraSiteText, jiraSiteOf } from "./jira/jira-site.ts";
export * from "./planner/projects.ts";
export * from "./settings/machine-settings.ts";
export * from "./verify/select-checks.ts";
export * from "./verify/failing-tests.ts";
