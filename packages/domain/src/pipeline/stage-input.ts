// Builds the /in/stage.json a stage pack reads. The shape is the StageInput contract.
import { type A11yContext, type CapturePlan, type ParityCapture, DesignSpec, type DesignContext, type AccessReviewContext, ReleaseNotesContext, type PostmortemContext, type BreachAssessContext, type BridgedTool, type CapacityContext, type StatusReportContext, QuestionnaireContext, VulnTriageContext, type ChangeExceptionsContext, type ComplianceReviewContext, type DocsDriftContext, type ChatTriageContext, type ForemanContext, type TicketChatContext, type QuestionsContext, type TicketContext, type ConversationContext, CodeMapAnswer, Plan, PlanRisk, type Scenario, criteriaOf, scenarioOf, type CheckContext, type CheckSpec, type DedupContext, type SizeContext, type SplitContext, type IntakeContext, type CiContext, type CoverageSummary, type Effort, type EconomyInput, type EngineId, type EvidenceContext, type Finding, type GraphContext, type IssueContext, type JiraIntakeContext, type Ledger, type PlanContext, type PrLinkContext, type ProposeContext, PACK_LIMITS, SIZE_SCALED_PACKS, sizeScale, type PackId, isReviewHelper, type QaTarget, type ReviewContext, type RunSummary, type ShipContext, type SlackTriageContext, type StageInput, TestCase, type TaskState, type ThreadsContext, type VideoContext } from "@hardness/contracts";
import { isDocsOnly } from "@domain/shared/docs-only.ts";
import { FINDING_CONFIDENCE_BAR } from "@domain/verify/finding-bar.ts";
import { RECIPE_PACKS } from "./recipe.ts";
import { STOPS, cleanReason } from "./gate-auto.ts";
import { grantable } from "./gate-resolve.ts";

export { PACK_LIMITS };

import { cardOf } from "@domain/shared/card-fields.ts";
import { safe } from "@domain/shared/sanitize/safe.ts";
import type { ContextPackId, PackContext } from "@domain/agents/context-packs.ts";
import type { ApprovalRow, TaskRow } from "@domain/tasks/task.ts";

/** The packs that read `context.video`. */
const VIDEO_PACKS: ReadonlySet<PackId> = new Set<PackId>(["video_script", "recording", "video_qa", "video_fix"]);

const MINUTE = 60_000;

/** The machine's own suggestions: the texts of its stop table. */
const TABLE_SUGGESTIONS: ReadonlySet<string> = new Set(Object.values(STOPS).map((s) => s.suggest).filter((s) => s !== ""));

/** The synthetic task's title for a check context sent to a decision pack. */
function checkTitle(check: CheckContext): string {
  if (check.kind === "finding") return `Finding: ${check.finding?.title ?? "?"}`;
  if (check.kind === "e2e") return `E2E failure: attempt ${check.e2e?.attempt ?? "?"}`;
  return check.kind === "red" ? "Red check" : check.kind === "escalation" ? "Escalation reason" : "Scope check";
}

/** The synthetic task's title for an evidence context sent to evidence_format. */
function evidenceTitle(evidence: EvidenceContext): string {
  return evidence.record ? `Evidence format: ${evidence.record.goal}` : "Evidence format";
}

/** The synthetic task's title for a ship context sent to one of Ship's decisions. */
function shipTitle(ship: ShipContext, retroTitle?: string): string {
  if (ship.kind === "event") return `PR event: ${ship.event?.actor ?? "?"} ${ship.event?.kind ?? "?"}`;
  if (ship.kind === "comment") return `Comment on ${ship.comment?.thread.path ?? "the PR"}`;
  if (ship.kind === "fix") return `Fix: ${ship.fix?.threadSummary ?? "?"}`;
  return `Retro: ${retroTitle ?? "task"}`;
}

/** Implementing's turns and time scale with the plan's slice count, up to this many times the pack default. */
export const BUDGET_SCALE_MAX = 4;

/** The budget a stage gets: the pack default, or for implementing the default times the slice count (1..4). */
export function budgetFor(pack: PackId, slices: number): { maxTurns: number; timeoutMs: number } {
  const { maxTurns, timeoutMs } = PACK_LIMITS[pack];
  if (pack !== "implementing") return { maxTurns, timeoutMs };
  const factor = Math.min(BUDGET_SCALE_MAX, Math.max(1, slices));
  return { maxTurns: maxTurns * factor, timeoutMs: timeoutMs * factor };
}

/** A repo's `limits:` entry for one pack (luna.yaml), in the machine's own units. */
export type RepoLimit = { maxTurns?: number; minutes?: number };

/** What a stage's turns and time came to, and why: `size×2` for a card scaled by its size, `luna.yaml` for a repo's own, else `default`. */
export type AppliedLimits = { maxTurns: number; timeoutMs: number; by: string };

/** The lines a card is sized at: the plan's own slices once there is a plan, else the last size record's plan sum, else its estimate when the decision was sure; null with none. */
export function sizeLinesOf(slices: readonly unknown[] | undefined, approvals: readonly ApprovalRow[]): number | null {
  const planned = (slices ?? []).reduce<number>((sum, slice) => {
    const loc = (slice as { est_loc?: unknown } | null)?.est_loc;
    return sum + (typeof loc === "number" && Number.isFinite(loc) ? loc : 0);
  }, 0);
  if (planned > 0) return planned;
  for (const approval of [...approvals].reverse()) {
    if (approval.kind !== "awaiting_approval") continue;
    const size = (approval.requested as { size?: { estLoc?: unknown; planned?: unknown; sure?: unknown } } | null)?.size;
    if (!size || typeof size !== "object") continue;
    if (typeof size.planned === "number" && size.planned > 0) return size.planned;
    if (size.sure === true && typeof size.estLoc === "number") return size.estLoc;
  }
  return null;
}

/** The turns and time a stage runs with. A repo's `limits:` entry wins; else the pack's default, grown by the card's size (and, for implementing, by the plan's slice count: the larger factor of the two). */
/** A fix round that answers a whole review gets the limits of one request once for every `REQUESTS_PER_STEP` requests, at most `REQUEST_STEPS_MAX` times. */
const REQUESTS_PER_STEP = 3;
const REQUEST_STEPS_MAX = 6;

/** The packs whose work grows with the requests of a review: the fix round that answers them, and the planner and test designer of a re-plan that carries them. */
const REQUEST_SCALED: ReadonlySet<PackId> = new Set<PackId>(["addressing", "plan", "test_design"]);

/** The counts of a run's work that its limits can grow with (RFC 0014): the machine reads each from the run's own input. */
export interface Work {
  /** The approved scenarios the run writes tests for, judges or drives in a browser. */
  scenarios?: number;
  /** The card's acceptance criteria. */
  criteria?: number;
  /** The failing checks of the card's pull request. */
  checks?: number;
  /** The files of the change under review. */
  files?: number;
  /** The captures a parity review compares. */
  captures?: number;
}

/**
 * The packs whose work grows, each with the count that measures it, how much of it one step covers and the most steps it earns (`per`, `max`). A step is
 * one more of the pack's own turns and time. A pack not named here keeps its cap: its work is one thread, one slice, one film or one answer, and a
 * run that needs more is a signal, not a size. Implementing is scaled by its plan's slices and the card's size above, and the fix round by its requests.
 */
export const WORK_SCALING: Partial<Record<PackId, { measure: keyof Work; per: number; max: number }>> = {
  plan: { measure: "criteria", per: 8, max: 3 },
  test_design: { measure: "criteria", per: 8, max: 4 },
  build_tests: { measure: "scenarios", per: 8, max: 4 },
  code_map: { measure: "criteria", per: 6, max: 3 },
  verifying: { measure: "scenarios", per: 10, max: 4 },
  e2e: { measure: "scenarios", per: 8, max: 4 },
  a11y_audit: { measure: "scenarios", per: 8, max: 3 },
  design_parity: { measure: "captures", per: 12, max: 3 },
  ci_watch: { measure: "checks", per: 3, max: 4 },
  evidence: { measure: "scenarios", per: 10, max: 3 },
  reviewing: { measure: "files", per: 60, max: 4 },
  review_security: { measure: "files", per: 60, max: 3 },
  review_migration: { measure: "files", per: 60, max: 3 },
  review_iac: { measure: "files", per: 60, max: 3 },
  review_second: { measure: "files", per: 60, max: 3 },
  review_supply: { measure: "files", per: 60, max: 3 },
  review_privacy: { measure: "files", per: 60, max: 3 },
  review_patterns: { measure: "files", per: 60, max: 3 },
};

/**
 * `requests`: how many review requests the run answers (a fix round's threads, a re-plan's requests); only `REQUEST_SCALED` packs read it. `work`: the
 * counts `WORK_SCALING` reads. The largest factor of the work, the requests, the plan's slices and the card's size wins, and `by` names it. `bump`: a retry
 * of a run that ended on its turn cap gets that many steps more than it had, past the bound.
 */
export function limitsFor(opts: { pack: PackId; slices?: readonly unknown[]; approvals: readonly ApprovalRow[]; repo?: Partial<Record<PackId, RepoLimit>>; requests?: number; work?: Work; bump?: number }): AppliedLimits {
  const { pack } = opts;
  const base = PACK_LIMITS[pack];
  const bump = Math.max(0, Math.floor(opts.bump ?? 0));
  const own = opts.repo?.[pack];
  if (own && (own.maxTurns !== undefined || own.minutes !== undefined)) {
    const turns = own.maxTurns ?? base.maxTurns;
    const time = own.minutes !== undefined ? own.minutes * MINUTE : base.timeoutMs;
    return bump > 0 ? { maxTurns: turns * (1 + bump), timeoutMs: time * (1 + bump), by: `retry×${1 + bump}` } : { maxTurns: turns, timeoutMs: time, by: "luna.yaml" };
  }
  // Each way a pack's work can grow, as a factor on its own cap; the largest wins, the first named on a tie.
  const candidates: Array<{ factor: number; by: string }> = [];
  const requestSteps = REQUEST_SCALED.has(pack) ? Math.min(Math.max(Math.ceil((opts.requests ?? 1) / REQUESTS_PER_STEP), 1), REQUEST_STEPS_MAX) : 1;
  if (requestSteps > 1) candidates.push({ factor: requestSteps, by: `requests×${requestSteps}` });
  candidates.push({ factor: pack === "implementing" ? Math.min(BUDGET_SCALE_MAX, Math.max(1, opts.slices?.length ?? 0)) : 1, by: "default" });
  const sizeFactor = SIZE_SCALED_PACKS.has(pack) ? sizeScale(sizeLinesOf(opts.slices, opts.approvals)) : 1;
  if (sizeFactor > 1) candidates.push({ factor: sizeFactor, by: `size×${sizeFactor}` });
  const scaling = WORK_SCALING[pack];
  const count = scaling ? opts.work?.[scaling.measure] : undefined;
  if (scaling && typeof count === "number" && count > 0) {
    const steps = Math.min(scaling.max, Math.max(1, Math.ceil(count / scaling.per)));
    if (steps > 1) candidates.push({ factor: steps, by: `${scaling.measure}×${steps}` });
  }
  const chosen = candidates.reduce((best, c) => (c.factor > best.factor ? c : best));
  const factor = chosen.factor + bump;
  return { maxTurns: base.maxTurns * factor, timeoutMs: base.timeoutMs * factor, by: bump > 0 ? `retry×${factor}` : chosen.by };
}

/** The counts of the work a run is given, from what its input carries: the same facts whoever asks (the input's builder, the pack runner's `limits` event). */
export function workOf(pack: PackId, facts: { approvals: readonly ApprovalRow[]; criteria: readonly unknown[]; ci?: CiContext | null | undefined; review?: ReviewContext | null | undefined; parity?: { captures: readonly unknown[] } | null | undefined; parityPlan?: CapturePlan | null | undefined }): Work {
  const cases = approvedCases([...facts.approvals]);
  const scenarios = pack === "e2e" || pack === "a11y_audit" ? browserCases(cases).length : pack === "verifying" ? withoutBrowserCases(cases).length : cases.length;
  const failing = (facts.ci?.checks ?? []).filter((check) => /fail|error|cancel|timed|action_required/i.test(check.state)).length;
  return {
    scenarios,
    criteria: facts.criteria.length,
    checks: failing,
    files: facts.review?.files.length ?? 0,
    captures: facts.parity?.captures.length ?? facts.parityPlan?.targets.length ?? 0,
  };
}

/** A failed sweep reaches the implementer as at most this many checks, each output cut to this many characters from the end. */
const SWEEP_FAILURES_MAX = 5;
const SWEEP_TAIL_CAP = 5000;
const SWEEP_OWN_MAX = 60;
const SWEEP_OWN_LINE = 400;


const strings = (value: unknown): string[] =>
  Array.isArray(value) ? value.map((item) => String(item)) : [];

export function approvedPlan(approvals: ApprovalRow[]): StageInput["plan"] {
  const approval = approvals.findLast((a) => a.kind === "awaiting_approval" && a.decision === "approved");
  if (!approval) return null;
  const requested = approval.requested;
  const map = CodeMapAnswer.safeParse(requested.map);
  const risk = PlanRisk.safeParse(requested.risk);
  // The planner's migration and flags live only in the gate's v2.2 plan document (`requested.plan`); Build and Verify read them from here.
  const document = (typeof requested.plan === "object" && requested.plan !== null ? requested.plan : {}) as { migration?: unknown; flags?: unknown };
  const flags = strings(document.flags).filter((flag) => flag.trim() !== "");
  const stored = Plan.safeParse(requested.plan);
  return {
    brief: typeof requested.brief === "string" ? requested.brief : "",
    criteria: strings(requested.criteria),
    assumptions: strings(requested.assumptions),
    ...(Array.isArray(requested.slices) ? { slices: requested.slices } : {}),
    ...(typeof requested.rollback === "string" ? { rollback: requested.rollback } : {}),
    ...(typeof document.migration === "string" && document.migration.trim() ? { migration: document.migration } : {}),
    ...(flags.length > 0 ? { flags } : {}),
    ...(map.success ? { map: map.data } : {}),
    ...(risk.success ? { risk: risk.data } : {}),
    // The stored ids of the criteria: a re-plan retires an id and never reuses it, so the position is not the id (FT-012).
    ...(stored.success && stored.data.acceptance_criteria.length > 0 ? { criteria_ids: stored.data.acceptance_criteria } : {}),
  };
}

/** The test cases approved at the last test check; anything malformed is dropped. A case
 *  recorded under schema 2 (`test` for `approach`) is read as today's shape. */
/** What a browser run can judge: the scenarios of layer `e2e`. The site card's e2e graded its unit, diff and build scenarios too, could not observe
 *  them, called the run partial and sent the card back. A plan whose scenarios carry no layer (v1) keeps them all; one with layers and no browser
 *  scenario gives the browser run nothing to grade but the page itself. */
export function browserCases(cases: TestCase[]): TestCase[] {
  const layered = cases.some((c) => (c as { layer?: unknown }).layer);
  return layered ? cases.filter((c) => (c as { layer?: unknown }).layer === "e2e") : cases;
}

/** Every case but the browser ones, for Verify: a scenario of layer e2e is run by the e2e stage in a real browser after Verify, which has none
 *  (the site card's Verify escalated looking for Playwright). A plan with no layers keeps them all. */
export function withoutBrowserCases(cases: TestCase[]): TestCase[] {
  const layered = cases.some((c) => (c as { layer?: unknown }).layer);
  return layered ? cases.filter((c) => (c as { layer?: unknown }).layer !== "e2e") : cases;
}

export function approvedCases(approvals: ApprovalRow[]): TestCase[] {
  // The one approval carries the scenarios now; a legacy test check, when a task has one, wins.
  const approval =
    approvals.findLast((a) => a.kind === "awaiting_test_check" && a.decision === "approved") ??
    approvals.findLast((a) => a.kind === "awaiting_approval" && a.decision === "approved" && Array.isArray(a.requested.cases));
  const cases = approval?.requested.cases;
  if (!Array.isArray(cases)) return [];
  return cases.flatMap((c) => {
    const legacy = c as { approach?: unknown; test?: unknown };
    const parsed = TestCase.safeParse(legacy.approach === undefined && typeof legacy.test === "string" ? { ...c, approach: legacy.test } : c);
    return parsed.success ? [parsed.data] : [];
  });
}

/** The approved cases as scenarios with ids: a case without one (a gate approved before v2.2) takes its position, `S1`... */
export function approvedScenarios(approvals: ApprovalRow[]): Scenario[] {
  const approved = approvals.findLast((a) => a.kind === "awaiting_approval" && a.decision === "approved");
  const criteria = criteriaOf(strings(approved?.requested.criteria));
  const plan = Plan.safeParse(approved?.requested.plan);
  return approvedCases(approvals).map((c, i) => scenarioOf(c, i, plan.success ? plan.data.acceptance_criteria : criteria));
}

/** The design spec the plan gate was approved with (`requested.design.spec`, which the plan stage writes); null when there was none, it did not parse, or no plan gate was approved. */
export function designSpecOf(approvals: ApprovalRow[]): DesignSpec | null {
  const approved = approvals.findLast((a) => a.kind === "awaiting_approval" && a.decision === "approved");
  const spec = DesignSpec.safeParse((approved?.requested.design as { spec?: unknown } | undefined)?.spec);
  return spec.success ? spec.data : null;
}

/** What Intake gathered, as triage reads it: each stranger's text flattened again and capped, every list bounded, attachments as references only. */
export function intakeOf(task: TaskRow): IntakeContext {
  const card = cardOf(task);
  const hints = card.hints ? Object.fromEntries(Object.entries(card.hints).map(([k, v]) => [k, typeof v === "string" ? safe(v).slice(0, 120) : v])) : null;
  return {
    project: card.project ?? null,
    owners: (card.owners ?? []).slice(0, 20),
    reporter: card.reporter ? { id: card.reporter.id, ...(card.reporter.channel ? { channel: card.reporter.channel } : {}), ...(card.reporter.name ? { name: safe(card.reporter.name).slice(0, 120) } : {}) } : null,
    history: (card.history ?? []).slice(0, 50).map((h) => ({ author: h.author ? safe(h.author).slice(0, 60) : null, text: safe(h.text).slice(0, 500) })),
    attachments: (card.attachments ?? []).slice(0, 20).map((a) => ({ name: safe(a.name).slice(0, 120), url: a.url, ...(a.mediaType ? { mediaType: safe(a.mediaType).slice(0, 80) } : {}), ...(a.size !== undefined ? { size: a.size } : {}) })),
    hints: hints && Object.keys(hints).length ? (hints as IntakeContext["hints"]) : null,
    ...(card.related?.length ? { related: card.related.slice(0, 20).map((id) => safe(id).slice(0, 80)) } : {}),
  };
}

export function buildStageInput(opts: {
  task: TaskRow;
  stage: TaskState;
  /** The pack to run when it is not the one the state is named for (the planner runs in test_design). */
  pack?: PackId;
  /** A plan under review: handed to the stage as `context.plan`, and, before any approval, as the plan it reads. */
  plan?: PlanContext | null;
  /** For question_council: the open triage questions, the card and the answers so far. */
  questions?: QuestionsContext | null;
  /** The engine engine-choice picked; absent, the factory runs the pack's default. */
  engine?: EngineId;
  /** The effort a repo's luna.yaml set for the pack; absent, the factory runs the pack's own. */
  effort?: Effort;
  /** The repo's luna.yaml `limits:` by pack; an entry wins over the size scaling. */
  limitsConfig?: Partial<Record<PackId, RepoLimit>>;
  attempt: number;
  approvals: ApprovalRow[];
  priorFindings: Finding[];
  projectContext?: string | null;
  /** Where the task branch forked from the repo; verifying diffs against it. */
  baseCommit?: string | null;
  /** verifying in a fix round: the fix's base commit and what the review asked; the run checks only that fix. */
  fixDelta?: { base: string; request: string };
  /** For ci_watch: the PR, checks and failed-run log the host fetched. */
  ci?: CiContext | null;
  /** The repo's PIPELINE.md holds test_design's cases out of implementing's input, so the
   *  implementer cannot overfit to them; verifying still judges by them. */
  holdoutCases?: boolean;
  /** For implementing: the checks Build's regression sweep saw fail, with the tail of each one's output. */
  sweepFailures?: { name: string; tail: string; own?: string[]; base?: string }[];
  /** For triage, sent round once: the record fields its last answer left out (the machine's own names from recordGaps). */
  triageMissing?: string[];
  /** A retry of a run that ended on its turn cap: how many steps more of limits it gets (RFC 0014). */
  limitsBump?: number;
  /** For implementing: the minutes Build's budget has left; the run's time limit is the smaller of its own and this. */
  budgetMinutes?: number;
  /** For implementing: the tests Build's tests step wrote, one entry per scenario. */
  scenarioTests?: { scenario: string; file: string }[];
  /** build_tests: the scenario ids the machine asks no test for (a command check, a browser scenario); they are left out of the writer's list. */
  noTestScenarios?: string[];
  /** implementing: locked test files a person approved changing. */
  unlockedTests?: string[];
  /** implementing: the commands the gate_resolve decision granted for this one run. Only CHECK_COMMANDS pass. */
  grantedCommands?: string[];
  /** The parts of the same ticket in other repositories this card depends on, with an open PR: implementing and build_tests read them. */
  dependencyChanges?: { repo: string; pr: string; summary: string; diff: string }[];
  /** verifying: the tests commit the machine made, and its files. */
  testsCommit?: { sha: string; files: string[] };
  /** For e2e: the repo's QA targets from luna.yaml. */
  qaTargets?: QaTarget[];
  /** For implementing, verifying, ui_design, addressing and the test designers: the repo's checks from luna.yaml. */
  checks?: CheckSpec[] | null;
  /** For design_spec and ui_design: the card's design reference, composed by the machine. */
  design?: DesignContext | null;
  /** For ui_design: the slice it builds, the files each side owns and the base it starts from; its ledger is seeded with that one slice. */
  helper?: StageInput["context"]["helper"];
  /** For implementing: whether it may hand a UI slice to the ui-designer, and why not (the machine's own composition). */
  delegation?: StageInput["context"]["delegation"];
  /** For a11y_audit: the WCAG level to audit against; AA when absent. */
  a11yLevel?: "AA" | "AAA";
  /** For build_tests: the scenario ids the machine checks itself, so the writer writes no test for them. */
  machineChecks?: string[];
  /** e2e: the captures the browser run is asked to take for the frames its scenarios cite. */
  parityPlan?: CapturePlan;
  /** For design_parity: what the browser run captured, the plan it followed and the approved spec. */
  parity?: { plan: CapturePlan; captures: ParityCapture[]; spec: DesignSpec | null };
  /** The MCP tools the machine bridged for this run (RFC 0013); none by default. */
  bridge?: BridgedTool[];
  /** For reviewing_memory: the last implementing ledger and every earlier run of the task. */
  history?: { ledger: Ledger | null; runs: RunSummary[] } | null;
  /** For reviewing (a PR task): the PR's diff and comments the host fetched. */
  review?: ReviewContext | null;
  /** For compliance_review: the repo's regimes and its wiki's control pages; its diff is `review`. */
  compliance?: ComplianceReviewContext | null;
  /** For docs_drift: the repo, the change's files and the repo's doc files; the worktree is the change. */
  docsDrift?: DocsDriftContext | null;
  /** For addressing (a PR task): the unresolved threads the host fetched. */
  threads?: ThreadsContext | null;
  /** For pr_reply: the thread and the pack the host built; for reviewing_memory: the retro facts. */
  ship?: ShipContext | null;
  /** Where the repo's code graph is in the container and how current it is; null when it has none. */
  graph?: GraphContext | null;
  /** For the video packs: the scenarios, target, narration and the film's measurements. */
  video?: VideoContext | null;
  /** For verifying: the files the code graph says depend on what the change touched. */
  blastRadius?: string[];
  /** For verifying: how much of the change's added lines the repo's lcov report saw run. */
  coverage?: CoverageSummary;
  /** For reviewing_memory: the learned facts the retro may promote (id and text). */
  factCandidates?: Array<{ id: string; text: string }>;
  /** What the token economy hands the run: the loop guard's settings, learned facts, the approved tool mask. Absent with the economy off. */
  economy?: EconomyInput;
  /** The machine answers run slot requests for this run (RFC 0014). */
  runSlots?: boolean;
}): StageInput {
  const { task, stage, attempt, approvals } = opts;
  const pack = opts.pack ?? (stage as PackId);
  // The test designer designs from the criteria and the goal: it is never shown the plan's steps, brief or assumptions. A re-plan's reason
  // reaches it, so it keeps the approved scenarios the reason does not touch.
  const designer = pack === "test_design" || pack === "test_design_fast";
  const designed: PlanContext | null = designer && opts.plan ? { ...(opts.plan.docsOnly ? { docsOnly: true } : {}), record: opts.plan.record, brief: "", criteria: opts.plan.criteria, ...(opts.plan.criteria_ids ? { criteria_ids: opts.plan.criteria_ids } : {}), assumptions: [], slices: [], ...(opts.plan.cases ? { cases: opts.plan.cases } : {}), ...(opts.plan.gaps ? { gaps: opts.plan.gaps } : {}), ...(opts.plan.coverage_notes ? { coverage_notes: opts.plan.coverage_notes } : {}), ...(opts.plan.round !== undefined ? { round: opts.plan.round } : {}), ...(opts.plan.frames ? { frames: opts.plan.frames } : {}), ...(opts.plan.replan ? { replan: opts.plan.replan } : {}), ...(opts.plan.repos ? { repos: opts.plan.repos } : {}) } : null;
  const reviewed = designed ?? opts.plan;
  const underReview = reviewed
    ? { brief: reviewed.brief, criteria: reviewed.criteria, assumptions: reviewed.assumptions, ...(designer ? {} : { slices: reviewed.slices }), ...(reviewed.rollback !== undefined ? { rollback: reviewed.rollback } : {}) }
    : null;
  const approved = approvedPlan(approvals) ?? underReview;
  // The ui-designer reads the approved spec in its plan (`context.plan.designSpec`).
  const spec = pack === "ui_design" ? designSpecOf(approvals) : null;
  const plan = approved && spec ? { ...approved, designSpec: spec } : approved;
  // The test designer is never shown the slices, but its budget still reads their size.
  const sized = opts.plan?.slices ?? plan?.slices;
  const scaled = limitsFor({ pack, ...(sized ? { slices: sized } : {}), approvals, ...(opts.limitsConfig ? { repo: opts.limitsConfig } : {}), requests: Math.max(opts.threads?.threads.length ?? 0, opts.plan?.replan?.requests?.length ?? 0, 1), work: workOf(pack, { approvals, criteria: task.criteria, ci: opts.ci, review: opts.review, parity: opts.parity, parityPlan: opts.parityPlan }), ...(opts.limitsBump ? { bump: opts.limitsBump } : {}) });
  const { maxTurns } = scaled;
  // Build's budget: a run never outlives the minutes the card has left.
  const timeoutMs = opts.budgetMinutes !== undefined && (pack === "implementing" || pack === "build_tests" || pack === "ui_design") ? Math.floor(Math.min(scaled.timeoutMs, Math.max(1, opts.budgetMinutes) * MINUTE)) : scaled.timeoutMs;
  // A budget left in fractions of a minute gives a fraction of a millisecond: the stage input takes whole ones (`invalid stage input: limits.timeoutMs`).
  return {
    schema: 3,
    stage,
    pack,
    ...(opts.engine ? { engine: opts.engine } : {}),
    ...(opts.effort ? { effort: opts.effort } : {}),
    attempt,
    task: {
      id: task.id,
      title: task.title,
      description: task.description,
      criteria: task.criteria,
      repoPath: task.repoPath ?? "",
      branch: task.branch ?? "",
      source: task.source,
      record: task.record,
      classification: task.classification,
      evidence: task.evidence,
    },
    plan,
    decisions: approvals
      .filter((a) => a.decision !== null)
      // An intake gate that carries no answer and no reason tells triage nothing: it would print as an empty decision (FI-011).
      .filter((a) => !(pack === "triage" && !a.reason && Object.keys(a.response?.answers ?? {}).length === 0 && a.kind !== "awaiting_approval" && a.kind !== "escalated"))
      .map((a) => ({
        at: a.kind,
        decision: a.decision as string,
        reason: a.reason,
        answers: (a.response?.answers ?? {}) as Record<string, string>,
        // The machine's own answer to an escalated gate (its suggestion, after a wait) says so; a person's has no mark.
        ...(a.response?.by === "machine" ? { by: "machine" as const } : {}),
        // Why the run stopped: the suggestion alone says "do not repeat what failed" without it.
        ...(a.response?.by === "machine" && a.kind === "escalated" && typeof a.requested?.reason === "string" && cleanReason(a.requested.reason) !== "" ? { stopped: cleanReason(a.requested.reason) } : {}),
        // The machine's answer is its own table's text, not an option a run wrote (NEW-2): only then does the renderer print it as an instruction.
        ...(a.response?.by === "machine" && typeof a.reason === "string" && TABLE_SUGGESTIONS.has(a.reason) ? { fromTable: true } : {}),
      })),
    bridge: opts.bridge ?? [],
    // A note about the review itself (`review_note`) is for the report: Build cannot fix it in the code.
    priorFindings: opts.priorFindings.filter((f) => f.confidence >= FINDING_CONFIDENCE_BAR && f.review_note !== true),
    // The runner reads docs/agents/project-context.md from the worktree itself.
    context: {
      projectContext: opts.projectContext ?? null,
      ...((RECIPE_PACKS as readonly PackId[]).includes(pack) && task.recipe?.text ? { recipe: { name: task.recipe.name.slice(0, 200), text: task.recipe.text.slice(0, 20_000) } } : {}),
      ...(pack === "triage" && task.handoff && (task.handoff.branch || task.handoff.note) ? { handoff: { branch: task.handoff.branch, note: task.handoff.note } } : {}),
      testCases:
        pack === "e2e" || pack === "a11y_audit"
          ? browserCases(approvedCases(approvals))
          : pack === "verifying"
          ? withoutBrowserCases(approvedCases(approvals))
          : pack === "video_script" || pack === "video_fix" || pack === "recording" || ((pack === "implementing" || pack === "ui_design") && !opts.holdoutCases)
          ? approvedCases(approvals)
          : pack === "build_tests"
            ? approvedScenarios(approvals).filter((s) => !s.id || !(opts.noTestScenarios ?? []).includes(s.id))
            : [],
      ...((pack === "implementing" || pack === "ui_design") && opts.scenarioTests?.length ? { scenarioTests: opts.scenarioTests } : {}),
      ...(pack === "implementing" && opts.sweepFailures?.length ? { sweepFailures: opts.sweepFailures.slice(0, SWEEP_FAILURES_MAX).map((f) => ({ name: safe(f.name).slice(0, 60), tail: safe(f.tail.slice(-SWEEP_TAIL_CAP)).slice(-SWEEP_TAIL_CAP), ...(f.own?.length && f.base ? { own: f.own.slice(0, SWEEP_OWN_MAX).map((l) => safe(l).slice(0, SWEEP_OWN_LINE)), base: safe(f.base).slice(0, 12) } : {}) })) } : {}),
      ...(pack === "triage" && opts.triageMissing?.length ? { triage: { missing: opts.triageMissing.slice(0, 20) } } : {}),
      baseCommit: opts.baseCommit ?? null,
      ...(pack === "verifying" && opts.fixDelta ? { fixDelta: opts.fixDelta } : {}),
      ...((pack === "implementing" || pack === "verifying") && plan && isDocsOnly((plan.slices ?? []).flatMap((s) => (s as { touchpoints?: string[] }).touchpoints ?? [])) ? { docsOnly: true } : {}),
      ...(pack === "verifying" && opts.testsCommit ? { testsCommit: opts.testsCommit } : {}),
      ...(pack === "implementing" && opts.unlockedTests?.length ? { unlockedTests: opts.unlockedTests } : {}),
      ...(pack === "implementing" && grantable(opts.grantedCommands).length ? { grantedCommands: grantable(opts.grantedCommands) } : {}),
      ...((pack === "implementing" || pack === "build_tests") && opts.dependencyChanges?.length ? { dependencyChanges: opts.dependencyChanges } : {}),
      // Verify is told the browser scenarios are run after it, so a criterion that names a browser does not send it looking for one.
      ...(pack === "verifying" && approvedCases(approvals).length !== withoutBrowserCases(approvedCases(approvals)).length ? { browserScenarios: approvedCases(approvals).length - withoutBrowserCases(approvedCases(approvals)).length } : {}),
      ...(pack === "triage" ? { intake: intakeOf(task) } : {}),
      ...(task.hints && (pack === "triage" || pack === "plan" || pack === "plan_fast") && task.hints.comments.length > 0 ? { comments: task.hints.comments } : {}),
      ...(task.hints && pack === "triage" && task.hints.labels.length > 0 ? { labels: task.hints.labels } : {}),
      ci: opts.ci ?? null,
      graph: opts.graph ?? null,
      ...(opts.plan ? { plan: { ...(reviewed ?? opts.plan), ...(approvedPlan(approvals) ? { approved: true as const } : {}) } } : {}),
      ...(pack === "a11y_audit" ? { a11y: { level: opts.a11yLevel ?? "AA" } } : {}),
      ...(pack === "build_tests" && opts.machineChecks?.length ? { machineChecks: opts.machineChecks.slice(0, 200).map((id) => safe(id).slice(0, 40)) } : {}),
      ...(pack === "e2e" && opts.parityPlan ? { parityPlan: opts.parityPlan } : {}),
      ...(pack === "design_parity" && opts.parity ? { parity: opts.parity } : {}),
      ...((pack === "design_spec" || pack === "ui_design") && opts.design ? { design: opts.design } : {}),
      ...(pack === "implementing" && opts.delegation ? { delegation: opts.delegation } : {}),
      ...(pack === "ui_design" && opts.helper ? { helper: opts.helper, ledger: { schema: 1 as const, slices: [{ id: opts.helper.slice.id, title: opts.helper.slice.title, status: "pending" as const, commit: null }] } } : {}),
      ...(pack === "question_council" && opts.questions ? { questions: opts.questions } : {}),
      ...(pack === "verifying" && opts.blastRadius?.length ? { blastRadius: opts.blastRadius } : {}),
      ...(pack === "verifying" && opts.coverage ? { coverage: opts.coverage } : {}),
      ...((pack === "e2e" || pack === "a11y_audit" || pack === "recording") && opts.qaTargets ? { qaTargets: opts.qaTargets } : {}),
      ...(VIDEO_PACKS.has(pack) && opts.video ? { video: opts.video } : {}),
      ...((pack === "implementing" || pack === "verifying" || pack === "ui_design" || pack === "addressing" || pack === "test_design" || pack === "test_design_fast") && opts.checks ? { checks: opts.checks } : {}),
      ...((pack === "reviewing" || pack === "compliance_review" || isReviewHelper(pack)) && opts.review ? { review: opts.review } : {}),
      ...(pack === "compliance_review" && opts.compliance ? { compliance: opts.compliance } : {}),
      ...(pack === "docs_drift" && opts.docsDrift ? { docsDrift: opts.docsDrift } : {}),
      ...(pack === "addressing" && opts.threads ? { threads: opts.threads } : {}),
      ...((pack === "pr_reply" || pack === "reviewing_memory") && opts.ship ? { ship: opts.ship } : {}),
      ...(pack === "reviewing_memory" && opts.history ? { ledger: opts.history.ledger, runs: opts.history.runs } : {}),
      // A retry continues the ledger the last attempt left: committed slices are not redone.
      ...(pack === "implementing" && opts.history?.ledger ? { ledger: opts.history.ledger } : {}),
      ...(opts.economy ? { economy: opts.economy } : {}),
      ...(opts.runSlots ? { runSlots: true } : {}),
      ...(pack === "reviewing_memory" && opts.factCandidates?.length ? { factCandidates: opts.factCandidates } : {}),
    },
    limits: { maxTurns, timeoutMs },
    env: { LUNA_FACTORY: "1" },
  };
}

/** The id of the synthetic task every slack_triage input carries: the pack is not a task stage. */
export const SLACK_TRIAGE_TASK_ID = "slack-triage";

/** The /in/stage.json the slack_triage pack reads: no task of its own, no plan, no worktree;
 *  the inbox batch rides in `context.slack` and the answer goes back to the inbox. */
export function buildSlackTriageInput(slack: SlackTriageContext, engine?: EngineId): StageInput {
  const { maxTurns, timeoutMs } = PACK_LIMITS.slack_triage;
  return {
    schema: 3,
    stage: "slack_triage",
    pack: "slack_triage",
    ...(engine ? { engine } : {}),
    attempt: 1,
    task: { id: SLACK_TRIAGE_TASK_ID, title: "Slack triage", description: "", criteria: [], repoPath: "", branch: "", source: null },
    plan: null,
    bridge: [],
    decisions: [],
    priorFindings: [],
    context: { projectContext: null, slack },
    limits: { maxTurns, timeoutMs },
    env: { LUNA_FACTORY: "1" },
  };
}

/** The id of the synthetic task every jira_intake input carries: the pack runs before a ticket exists. */
export const JIRA_INTAKE_TASK_ID = "jira-intake";

/** The /in/stage.json the jira_intake pack reads: the issue in `context.jira`, the repo it would
 *  land in as the (read-only) worktree, no plan, no branch; the answer decides whether a ticket is made. */
export function buildJiraIntakeInput(jira: JiraIntakeContext, engine?: EngineId): StageInput {
  const { maxTurns, timeoutMs } = PACK_LIMITS.jira_intake;
  return {
    schema: 3,
    stage: "jira_intake",
    pack: "jira_intake",
    ...(engine ? { engine } : {}),
    attempt: 1,
    task: { id: JIRA_INTAKE_TASK_ID, title: jira.summary, description: jira.description, criteria: [], repoPath: jira.repoPath ?? "", branch: "", source: null },
    plan: null,
    bridge: [],
    decisions: [],
    priorFindings: [],
    context: { projectContext: null, jira },
    limits: { maxTurns, timeoutMs },
    env: { LUNA_FACTORY: "1" },
  };
}

/** The /in/stage.json a context-only pack reads on data a client sent (`POST /runs`): a synthetic
 *  task named after the pack, no plan, no branch, the context under the pack's own key. The
 *  Slack and Jira packs get exactly the input their own runners build. */
export function buildContextPackInput(pack: ContextPackId, context: PackContext, engine?: EngineId): StageInput {
  if ("slack" in context) return buildSlackTriageInput(context.slack, engine);
  if ("jira" in context) return buildJiraIntakeInput(context.jira, engine);
  const { maxTurns, timeoutMs } = PACK_LIMITS[pack];
  const issue: IssueContext | null = "issue" in context ? context.issue : null;
  const chat: ChatTriageContext | null = "chat" in context ? context.chat : null;
  const foreman: ForemanContext | null = "foreman" in context ? context.foreman : null;
  const design: DesignContext | null = "design" in context ? context.design : null;
  // An on-demand audit names its target: the prompt reads it as the QA targets, and the a11y context keeps only the level.
  const a11yGiven: A11yContext | null = "a11y" in context ? context.a11y : null;
  const a11y: A11yContext | null = a11yGiven ? (({ target: _target, ...rest }) => rest)(a11yGiven) : null;
  const a11yTargets: QaTarget[] = a11yGiven?.target ? [a11yGiven.target] : [];
  const ticketChat: TicketChatContext | null = "ticketChat" in context ? context.ticketChat : null;
  const exceptions: ChangeExceptionsContext | null = "exceptions" in context ? context.exceptions : null;
  const access: AccessReviewContext | null = "access" in context ? context.access : null;
  const breach: BreachAssessContext | null = "breach" in context ? context.breach : null;
  const capacity: CapacityContext | null = "capacity" in context ? context.capacity : null;
  const status: StatusReportContext | null = "status" in context ? context.status : null;
  const postmortem: PostmortemContext | null = "postmortem" in context ? context.postmortem : null;
  const questionnaire: QuestionnaireContext | null = "questionnaire" in context ? context.questionnaire : null;
  const vulns: VulnTriageContext | null = "vulns" in context ? context.vulns : null;
  const release: ReleaseNotesContext | null = "release" in context ? context.release : null;
  const plan: PlanContext | null = "plan" in context ? context.plan : null;
  const check: CheckContext | null = "check" in context ? context.check : null;
  const evidence: EvidenceContext | null = "evidence" in context ? context.evidence : null;
  const ship: ShipContext | null = "ship" in context ? context.ship : null;
  const dedup: DedupContext | null = "dedup" in context ? context.dedup : null;
  const size: SizeContext | null = "size" in context ? context.size : null;
  const split: SplitContext | null = "split" in context ? context.split : null;
  // The ticket and conversation packs: their whole context is the ticket or the thread. Left out, a pack runs blind.
  const ticket: TicketContext | null = "ticket" in context ? context.ticket : null;
  const conversation: ConversationContext | null = "conversation" in context ? context.conversation : null;
  const prLink: PrLinkContext | null = "prLink" in context ? context.prLink : null;
  const propose: ProposeContext | null = "propose" in context ? context.propose : null;
  return {
    schema: 3,
    stage: pack,
    pack,
    ...(engine ? { engine } : {}),
    attempt: 1,
    task: { id: pack.replace(/_/g, "-"), title: (ticket ? `${ticket.key}: ${ticket.title}` : null) ?? (conversation ? "Conversation" : null) ?? (prLink ? prLink.pr.title : null) ?? (propose ? `Facts of ${propose.repo}` : null) ?? (foreman ? "Foreman" : null) ?? (design ? "Design spec" : null) ?? (a11y ? "Accessibility audit" : null) ?? (ticketChat ? `Ticket chat: ${ticketChat.repo.name}` : null) ?? (exceptions ? `Change exceptions of ${exceptions.repo}, ${exceptions.period}` : null) ?? (access ? `Access review of ${access.org}, ${access.period}` : null) ?? (breach ? `Incident: ${breach.title}` : null) ?? (capacity ? `Capacity of ${capacity.week}` : null) ?? (status ? `Status of ${status.week}` : null) ?? (postmortem ? `Postmortem: ${postmortem.incident.title}` : null) ?? (questionnaire ? `Questionnaire for ${questionnaire.repo}` : null) ?? (vulns ? `Vulnerability alert of ${vulns.repo}` : null) ?? (release ? `Release notes of ${release.repo} ${release.tag}` : null) ?? issue?.title ?? dedup?.title ?? size?.title ?? split?.origin.title ?? plan?.brief.split("\n")[0] ?? (check ? checkTitle(check) : evidence ? evidenceTitle(evidence) : ship ? shipTitle(ship) : "Chat triage"), description: issue?.description ?? "", criteria: [], repoPath: "", branch: "", source: null },
    plan: null,
    bridge: [],
    decisions: [],
    priorFindings: [],
    context: { projectContext: null, ...(issue ? { issue } : {}), ...(chat ? { chat } : {}), ...(foreman ? { foreman } : {}), ...(design ? { design } : {}), ...(a11y ? { a11y } : {}), ...(a11yTargets.length ? { qaTargets: a11yTargets } : {}), ...(ticketChat ? { ticketChat } : {}), ...(exceptions ? { exceptions } : {}), ...(access ? { access } : {}), ...(breach ? { breach } : {}), ...(capacity ? { capacity } : {}), ...(status ? { status } : {}), ...(postmortem ? { postmortem } : {}), ...(questionnaire ? { questionnaire } : {}), ...(vulns ? { vulns } : {}), ...(release ? { release } : {}), ...(plan ? { plan } : {}), ...(check ? { check } : {}), ...(evidence ? { evidence } : {}), ...(ship ? { ship } : {}), ...(dedup ? { dedup } : {}), ...(size ? { size } : {}), ...(split ? { split } : {}), ...(ticket ? { ticket } : {}), ...(conversation ? { conversation } : {}), ...(prLink ? { prLink } : {}), ...(propose ? { propose } : {}) },
    limits: { maxTurns, timeoutMs },
    env: { LUNA_FACTORY: "1" },
  };
}
