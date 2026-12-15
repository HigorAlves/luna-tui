// The context-only packs: those that run in no task state (packStates), so a client may run one
// on data it sends (`POST /runs`). Each reads one key of the stage input's context, with that
// key's schema. A context-only pack that is not for clients is on NOT_ON_DEMAND instead. Pure.
import { A11yContext, DesignContext, AccessReviewContext, ReleaseNotesContext, PostmortemContext, BreachAssessContext, CapacityContext, StatusReportContext, QuestionnaireContext, VulnTriageContext, ChangeExceptionsContext, ChatTriageContext, CheckContext, ConversationContext, DedupContext, ForemanContext, TicketChatContext, TicketContext, IssueContext, JiraIntakeContext, EvidenceContext, type PackId, PlanContext, PrLinkContext, ProposeContext, ShipContext, SizeContext, SlackTriageContext, SplitContext } from "@hardness/contracts";
import { z } from "zod";

import { packStates } from "./packs.ts";

export const CONTEXT_OF = {
  slack_triage: { key: "slack", schema: SlackTriageContext },
  jira_intake: { key: "jira", schema: JiraIntakeContext },
  triage_signals: { key: "issue", schema: IssueContext },
  chat_triage: { key: "chat", schema: ChatTriageContext },
  foreman: { key: "foreman", schema: ForemanContext },
  design_spec: { key: "design", schema: DesignContext },
  a11y_audit: { key: "a11y", schema: A11yContext },
  ticket_chat: { key: "ticketChat", schema: TicketChatContext },
  change_exceptions: { key: "exceptions", schema: ChangeExceptionsContext },
  access_review: { key: "access", schema: AccessReviewContext },
  breach_assess: { key: "breach", schema: BreachAssessContext },
  capacity_check: { key: "capacity", schema: CapacityContext },
  status_report: { key: "status", schema: StatusReportContext },
  postmortem: { key: "postmortem", schema: PostmortemContext },
  questionnaire: { key: "questionnaire", schema: QuestionnaireContext },
  vuln_triage: { key: "vulns", schema: VulnTriageContext },
  release_notes: { key: "release", schema: ReleaseNotesContext },
  risk_score: { key: "plan", schema: PlanContext },
  coverage_check: { key: "plan", schema: PlanContext },
  plan_check: { key: "plan", schema: PlanContext },
  red_check: { key: "check", schema: CheckContext },
  scope_check: { key: "check", schema: CheckContext },
  escalation_reason: { key: "check", schema: CheckContext },
  gate_resolve: { key: "check", schema: CheckContext },
  finding_classify: { key: "check", schema: CheckContext },
  finding_confirm: { key: "check", schema: CheckContext },
  thread_settle: { key: "check", schema: CheckContext },
  already_raised: { key: "check", schema: CheckContext },
  rereview_worth: { key: "check", schema: CheckContext },
  pr_risk: { key: "check", schema: CheckContext },
  criteria_met: { key: "check", schema: CheckContext },
  description_met: { key: "check", schema: CheckContext },
  e2e_failure_cause: { key: "check", schema: CheckContext },
  ci_failure_class: { key: "check", schema: CheckContext },
  frame_privacy: { key: "check", schema: CheckContext },
  loop_judge: { key: "check", schema: CheckContext },
  guard_judge: { key: "check", schema: CheckContext },
  loop_redirect: { key: "check", schema: CheckContext },
  fact_propose: { key: "propose", schema: ProposeContext },
  evidence_format: { key: "evidence", schema: EvidenceContext },
  size_estimate: { key: "size", schema: SizeContext },
  split_check: { key: "split", schema: SplitContext },
  decompose: { key: "split", schema: SplitContext },
  event_class: { key: "ship", schema: ShipContext },
  comment_intent: { key: "ship", schema: ShipContext },
  fix_scope: { key: "ship", schema: ShipContext },
  evidence_valid: { key: "ship", schema: ShipContext },
  worth_learning: { key: "ship", schema: ShipContext },
  intake_dedup: { key: "dedup", schema: DedupContext },
  ticket_validity: { key: "ticket", schema: TicketContext },
  ticket_safety: { key: "ticket", schema: TicketContext },
  ticket_assess: { key: "ticket", schema: TicketContext },
  ticket_recommend: { key: "ticket", schema: TicketContext },
  ticket_reply: { key: "ticket", schema: TicketContext },
  conversation_assess: { key: "conversation", schema: ConversationContext },
  conversation_relation: { key: "conversation", schema: ConversationContext },
  conversation_reply: { key: "conversation", schema: ConversationContext },
  pr_link: { key: "prLink", schema: PrLinkContext },
} as const;

export type ContextPackId = keyof typeof CONTEXT_OF;

/** Context-only packs `POST /runs` never runs: eval_judge grades eval cases for the evals runner only; compliance_review, the four review_* passes and docs_drift read a change in a worktree or a PR's diff; design_parity reads captures a browser run left in a mount; ui_design is the implementer's helper, started by the machine with its own brief. */
export const NOT_ON_DEMAND: readonly PackId[] = ["eval_judge", "compliance_review", "review_security", "review_migration", "review_iac", "review_second", "review_supply", "review_privacy", "review_patterns", "docs_drift", "design_parity", "ui_design"];

/** What a context-only pack reads: its one key of the stage input's context. */
export type PackContext =
  | { slack: SlackTriageContext }
  | { jira: JiraIntakeContext }
  | { issue: IssueContext }
  | { chat: ChatTriageContext }
  | { foreman: ForemanContext }
  | { design: DesignContext }
  | { a11y: A11yContext }
  | { ticketChat: TicketChatContext }
  | { exceptions: ChangeExceptionsContext }
  | { access: AccessReviewContext }
  | { breach: BreachAssessContext }
  | { capacity: CapacityContext }
  | { status: StatusReportContext }
  | { postmortem: PostmortemContext }
  | { questionnaire: QuestionnaireContext }
  | { vulns: VulnTriageContext }
  | { release: ReleaseNotesContext }
  | { plan: PlanContext }
  | { check: CheckContext }
  | { evidence: EvidenceContext }
  | { ship: ShipContext }
  | { dedup: DedupContext }
  | { size: SizeContext }
  | { split: SplitContext }
  | { ticket: TicketContext }
  | { conversation: ConversationContext }
  | { prLink: PrLinkContext }
  | { propose: ProposeContext };

/** Whether a client may run the pack on data it sends: it runs in no task state, has a context a
 *  client can send, and is not on the deny list. */
export function isContextPack(id: PackId): id is ContextPackId {
  return packStates(id).length === 0 && !NOT_ON_DEMAND.includes(id) && id in CONTEXT_OF;
}

/** The context a client sends for `pack`: an object with the pack's key and nothing else. */
export function contextSchema(pack: ContextPackId): z.ZodType<PackContext> {
  const { key, schema } = CONTEXT_OF[pack];
  return z.strictObject({ [key]: schema }) as unknown as z.ZodType<PackContext>;
}
