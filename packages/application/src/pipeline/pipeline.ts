// Applies engine transitions to Postgres and runs stages. Every transition happens in a
// transaction that locks the task row, so two requests cannot move one task at once, and
// a rejected event leaves no trace. Stages run in a background loop per task, so requests
// return as soon as the transition is stored.
import { foldLanded, landedOutOfMap } from "@hardness/domain/build";
import { looksLikeTestPath } from "@hardness/domain/shared";
import { trustOf } from "@hardness/domain/shared";
import { cardFactsOf, certainRepeat } from "@hardness/domain/tasks";
import { z } from "zod";

import { Ledger, type ArchiveReason, type BuildProgress, type BuildReport, type BudgetAlert, type CredentialOwner, EscalationReason, type EditPlanInput, CodeMapAnswer, type EngineId, type Finding, type JiraLink, PACKS, TERMINAL, type PackId, Plan, Scenario, type Criterion, FACTORY_DEFAULTS, SplitChild, coverageOf, criteriaOf, limitOrErrorWord, sizeLimits, type PlanRisk, type PlanStep, RUNNING, type Risk, TriageOutcome, WAITING_ON_USER, type RequestedAction, type ReviewEdits, type Slots, type StageEngines, type StageRunCase, type Task, type TaskClassification, type TaskReports, type TaskRefs, type TaskCardFacts, type TaskRoute, type TaskSource, type CardSource, type TaskState, type TestCase, type VerifyReport, type EvidencePack, type TriageRecord, type TriageSuggestion, type SuggestedField, credentialOwner, maxRisk, reviseCriteria, stepOf, stepsOfAnswer, stronger, RUN_OR_GATE, designSettings, severityOf } from "@hardness/contracts";

import type { ShipGateProbe } from "@application/ship/ship-gate-probe.ts";
import { type BudgetStore, TODAY } from "@application/tickets/budget-store.ts";
import type { ChangeLog } from "@application/tasks/changes.ts";
import type { HintSource } from "@application/planning/hints.ts";
import type { RecipeSource } from "./recipes.ts";
import { recipeStages, recipeText } from "@hardness/domain/pipeline";
import { Refusal } from "@application/tickets/refusal.ts";
import { HeldSafetyError } from "@application/tickets/ticket-refusals.ts";
import type { BatchRow, NewTaskRow, StreamChange, TaskStore, TaskTx } from "@application/tasks/task-store.ts";
import type { ApprovalRow, Decision, EventRow, StageRunRow, TaskRow } from "@hardness/domain/tasks";
import { ApproverRequiredError, CoverageGapsError, IdempotencyConflictError, InvalidEscalationReasonError, NoEscalationToCorrectError, NoCasesToEditError, NoPlanToEditError, NoQuestionsToPostError, OutsideApproverRequiredError, PlanApprovedError, QuestionsCarrySecretError, RecordNotEditableError, RejectNotAllowedError, ReviewEditError, RepoPathLockedError, SameApproverError, SourceImmutableError, StageStartedError, StaleGateError, TaskBusyError, TaskMovedError, TaskNotFoundError, runErrorText, wellFormedText, runFacts, runSummary, sameSource, FindingNotFoundError, NoEvidenceError, NotReleaseOwnerError, WorktreeUnpushedError } from "@hardness/domain/tasks";
import { type LunaConfig, NO_PLAN, NO_REFS, PLAN_FIELDS, type PlanFields, type PlanFieldsInput, type TaskHold } from "@hardness/contracts";
import { type BudgetInput, type CardFields, type TaskBudget, type ContextMissing, type DedupContext, type ReviewLinks, contextComplete } from "@hardness/contracts";
import { type ContextDeps, contextSetup, correctionsOf } from "./context-setup.ts";
import { type DedupAnswer, checkDuplicates } from "@application/github/intake-dedup.ts";
import type { Candidate } from "@hardness/domain/shared";
import { type DepFact, holdText, restackMove, schedulable } from "@hardness/domain/pipeline";
import { type CardFieldsInput, MAX_FOLLOWERS, MAX_LINKS, appendSource, cardFieldsOf, cardOf, channelOf, mergeFields, stackFieldsOf, unmergeFields, withDemand } from "@hardness/domain/shared";
import { approvedPlan, childRepoOf, inferChildRepos, splitFacts, splitOutline, validateChildRepos } from "@hardness/domain/pipeline";
import { namesSlack } from "@hardness/domain/slack";
import { canSeeKept, contextAsk, mergedNotice, questionsComment } from "@hardness/domain/pipeline";
import { type RerouteCandidate, answerNamesRepository, homeFromTriage, rerouteChoice, triageVerdicts } from "@hardness/domain/planning";
import { RerouteChoiceError } from "@hardness/domain/tasks";
import { packForState, packStates } from "@hardness/domain/agents";
import { LocalSessionError, type PipelineEvent, type Step, TransitionError, transition } from "@hardness/domain/tasks";
import type { GitPort } from "@application/shared/ports/git.ts";
import type { SandboxPort } from "@application/shared/ports/sandbox.ts";
import { releaseWorktree } from "./worktree-release.ts";
import type { Credentials } from "@application/shared/ports/credentials.ts";
import { followTestsCommit } from "@application/shared/latest-default.ts";
import { type RunSpan, type Telemetry, noTelemetry } from "@application/agents/telemetry.ts";
import { type DecisionTruth, QUESTIONS_OF, escalationResumedTruth, findingTruth, planTruth, sizeTruth, triageConfirmTruth, triageEditTruth, triageOutcomeTruth, worthLearningTruth } from "@application/agents/decision-truth.ts";
import { limitCandidates } from "@hardness/domain/agents";
import { type ConfigChange, DECLINE_DAYS, type ProposalInput, choicesOf, editedByHand, renderProposal } from "@hardness/domain/projects";
import type { EngineBudgetWatch } from "@application/agents/engine-gates.ts";
import { pickEngine } from "@application/agents/engine.ts";
import type { TaskUsage } from "@application/tasks/task-store.ts";
import { type CloseDeps, closeTask } from "./close-task.ts";
import { blockerSetKey, verifyProgress } from "@hardness/domain/pipeline";
import { type Waiver, waiverHash } from "@hardness/domain/e2e";
import { type RetroOutputs, acceptedMisses, appendAddedFinding, appendDismissedFinding, retroTruthOf, writeRetroTruth } from "./retro-outputs.ts";
import { EMITTABLE, type StageContext, type StageResult, type StageRunner } from "@application/shared/ports.ts";
import { shippedEvent } from "@application/ship/ship-loop.ts";
import { buildProgressOf, buildReportOf, prFactsOf, verifyReportOf } from "./reports.ts";
import { stageFactRows } from "./stage-facts.ts";
import { createHash, randomUUID } from "node:crypto";
import { basename, isAbsolute, join, normalize } from "node:path";

import { PolicyParseError, type Policy } from "@hardness/domain/projects";
import { PolicyStore } from "@application/projects/policy.ts";
import { ProjectSettings, valuesOfText } from "@application/projects/project-settings.ts";
import { renderLunaConfig } from "@hardness/domain/projects";

import { type CommitFact, type PriorityTruthEntry, truthName } from "@application/agents/ground-truth.ts";
import { safe } from "@hardness/domain/shared";
import { strongerVerdict } from "@hardness/domain/pipeline";
import { type BuildLimits, budgetRowsOf, buildBudget, rateLimitWaitMs, scaledBuildLimits } from "@hardness/domain/build";
import { type DesignBudget, designBudget } from "@hardness/domain/e2e";
import { DECIDED_REASONS, type DecidedEscalation, decideEscalation } from "./stages/escalation.ts";
import { type Economy, type Propose, noEconomy } from "@application/economy/economy.ts";
import { NO_PROGRESS } from "@hardness/domain/build";
import { applyCeilingInput, grantOf, limitOf, viewOf } from "@hardness/domain/pipeline";
import { type LoopStop, loopStop } from "@hardness/domain/economy";
import { type Decide, judgeCheck } from "@application/verify/stages/check-decide.ts";
import { unmetCaseFindings, verifyItemsOf } from "@application/verify/stages/verify-items.ts";
import { holdSlackText, withSlackText, withTask } from "./task-scope.ts";
import { buildEntryOf } from "@hardness/domain/pipeline";
import { replanOf } from "@hardness/domain/pipeline";
import { type LockedTest, onlyTestsOf } from "@hardness/domain/planning";
import { approvedScenarios } from "@hardness/domain/pipeline";
import { controlPlaneFiles } from "@hardness/domain/pipeline";
import { NoGateToHoldError, RESOLVABLE_STOPS, type Resolution, type StopFacts, autoAnswerRecord, autoPlan, clockOf, machineAnswers, openGate, resolveGate, stopKindOf, stopSignature, suggestionOf } from "@hardness/domain/pipeline";
export { NoGateToHoldError };
import { TRANSIENT_BACKOFF_MS, TRANSIENT_RETRIES, transientCause, transientError } from "@hardness/domain/pipeline";
import { wait } from "@hardness/domain/pipeline";
import { type OwnersFound, type OwnersState, applyRiskOverride, approvalRule, outsideSatisfied, ownersStateOf, ruleFiles, sameName } from "@hardness/domain/pipeline";
import { detectLink, jiraOf, sameLink } from "@hardness/domain/jira";
import { siteName } from "@hardness/domain/shared";
import { requireFresh } from "@hardness/domain/tasks";
import { triagedCriteria } from "./triage-criteria.ts";
import { canonicalJson } from "@hardness/domain/shared";
export { canonicalJson };

export { ApproverRequiredError, CoverageGapsError, RerouteChoiceError, FindingNotFoundError, NoEvidenceError, IdempotencyConflictError, InvalidEscalationReasonError, NoEscalationToCorrectError, NoCasesToEditError, NoPlanToEditError, NoQuestionsToPostError, NotReleaseOwnerError, OutsideApproverRequiredError, PlanApprovedError, QuestionsCarrySecretError, RecordNotEditableError, RejectNotAllowedError, ReviewEditError, RepoPathLockedError, SameApproverError, SourceImmutableError, StageStartedError, StaleGateError, TaskBusyError, TaskMovedError, TaskNotFoundError, WorktreeUnpushedError } from "@hardness/domain/tasks";

/** A reset time as epoch seconds: the runner writes a number; older runners wrote a string (epoch or ISO). */
export function resetSeconds(value: unknown): number | null {
  if (typeof value === "number" && Number.isFinite(value)) return value;
  if (typeof value !== "string" || value.trim() === "") return null;
  if (/^\d+(\.\d+)?$/.test(value.trim())) return Number(value);
  const parsed = Date.parse(value);
  return Number.isNaN(parsed) ? null : Math.floor(parsed / 1000);
}

/** The entry contract's fields a work order may carry; part of its hash only when it carries them, so a key stored before still matches. */
const CARD_ORDER_KEYS = ["sources", "reporter", "hints", "originMachine", "attachments", "project", "owners", "followers", "links", "id", "repo", ...PLAN_FIELDS] as const;

/** A work order's hash: its fields with every default filled (`description: ""`, `criteria: []`,
 *  `repoPath: null`, `source: null`, `stages: {}`, a source's absent fields as null) and `start`
 *  left out, so an equivalent retry is the same order. */
export function orderHash(order: NewTask & Record<string, unknown>): string {
  const source = order.source ? Object.fromEntries(Object.entries(order.source).filter(([, value]) => value !== null && value !== undefined)) : null;
  const entry = Object.fromEntries(CARD_ORDER_KEYS.filter((key) => order[key] !== undefined).map((key) => [key, order[key]]));
  const canonical = {
    ...entry,
    title: order.title,
    description: order.description ?? "",
    criteria: order.criteria ?? [],
    repoPath: order.repoPath ?? null,
    source,
    stages: order.stages ?? {},
  };
  return createHash("sha256").update(canonicalJson(canonical)).digest("hex");
}

/** What a task snapshot says about its last stage run and its gate. */
export type TaskGlance = Pick<Task, "lastRun" | "gate" | "hold"> & { plan: PlanFields; refs: TaskRefs; card: TaskCardFacts };

/** The ticket key that a source stands for, for the message of a refusal. */
/** Set by the routes that take a work order from a client: a tracker source in it is then screened here. An intake screened its own tickets before it called. */
export interface FromClient {
  client?: boolean;
}

const heldKeyOf = (source: TaskSource | null | undefined): string => (source?.kind === "github" ? `${source.repo}#${source.number}` : source?.kind === "jira" ? source.key : "the ticket");

/** The card is not waiting at Intake's context gate, so there is nothing to give it. */
export class NoContextGateError extends Error {
  constructor(id: string, state: string) {
    super(`task ${id} is ${state}: it is not waiting for context`);
    this.name = "NoContextGateError";
  }
}

/** The gate was opened for one way of splitting (cards or tickets) and the approval would now do the other: the person read something else. */
/** A card asked to be restored is not one archived because its PR closed, or GitHub does not say its PR is open. */
export class NotRestorableError extends Error {
  constructor(id: string, why: string) {
    super(`task ${id} cannot be restored: ${why}`);
    this.name = "NotRestorableError";
  }
}

/** A card asked to look at its PR again is not watching one: it runs, waits on a person, or has ended. */
export class NotWatchingError extends Error {
  constructor(id: string, state: string) {
    super(`task ${id} is ${state}, not watching its PR`);
    this.name = "NotWatchingError";
  }
}

export class SplitChangedError extends Error {
  constructor(id: string, was: string, now: string) {
    super(`task ${id}: the split was proposed to make ${was}, and an approval would now make ${now}: read it again`);
    this.name = "SplitChangedError";
  }
}

/** An automatic approval (a clock, a retry) reached a split gate: only a person's tap approves one. */
export class SplitAutoApprovalError extends Error {
  constructor(id: string) {
    super(`task ${id} waits at a split gate: only a person approves a split`);
    this.name = "SplitAutoApprovalError";
  }
}

/** A person approved a gate whose split does not pass the checks as they are now (or that carries none): send it back, reject it, or keep the card whole. */
export class SplitNotValidError extends Error {
  constructor(id: string) {
    super(`task ${id} has no valid split to approve: send it back with a comment, reject it, or keep the card whole`);
    this.name = "SplitNotValidError";
  }
}

/** The plan gate's two split outcomes: a proposal a person reads, or the reason there is none. */
/** A size bucket for a child's estimate, as a hint for triage (weighed, never trusted). */
const sizeBucketOf = (estLoc: number): string => (estLoc <= 100 ? "XS" : estLoc <= 400 ? "S" : estLoc <= 1000 ? "M" : estLoc <= 2000 ? "L" : "XL");

/** Whether the browser run's design block (`detail.design`) says the parity review leaves something for a person. */
const designGateFires = (design: unknown): boolean => {
  const gate = (design as { gate?: { fires?: unknown } } | null | undefined)?.gate;
  return gate?.fires === true;
};

const isSplitOutcome = (outcome: unknown): outcome is "split" | "split_failed" => outcome === "split" || outcome === "split_failed";

/** What the duplicate check needs from outside: the one decision call, and the backlog (to list its items and to bump one). */
export interface DedupPort {
  decide(context: DedupContext): Promise<{ answer: DedupAnswer; recordId?: string }>;
  backlog?: { list(): Promise<Array<{ id: string; title: string; text: string; repo: string | null; sources: object[] }>>; bump(id: string): Promise<void>; unbump(id: string): Promise<void> };
}

/** A person's answer at the dedup gate named no listed candidate, or the wrong number of them. */
export class DedupAnswerError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "DedupAnswerError";
  }
}

/** A person named a repository the machine does not know (or not as an absolute, normalised path). */
export class UnknownRepositoryError extends Error {
  constructor(repoPath: string) {
    super(`the machine does not know a repository at ${JSON.stringify(repoPath.slice(0, 80))}: pick one it knows`);
    this.name = "UnknownRepositoryError";
  }
}

/** What happens to a task mid-stage when the machine stops: back to the queue, or escalated for a person to resume. */
export type RestartPolicy = "requeue" | "escalate";

/** A config proposal cannot be approved: the repo's luna.yaml changed since the card was made, and the changes do not apply to the new text. */
export class ConfigRebuildError extends Error {
  constructor(detail: string) {
    super(`luna.yaml changed since this proposal was made and the changes no longer apply to it (${detail}): fix the file or reject the card`);
    this.name = "ConfigRebuildError";
  }
}

/** The states before Build: a card here has no workspace and no PR, so merging it loses nothing. */
const BEFORE_BUILD: ReadonlySet<TaskState> = new Set<TaskState>(["draft", "setup", "awaiting_setup", "triage", "awaiting_answers", "test_design", "awaiting_approval", "awaiting_test_check"]);

/** A merge or an undo the card's state does not allow. */
export class MergeError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "MergeError";
  }
}

export interface NewTask extends Omit<CardFieldsInput, "source">, PlanFieldsInput {
  /** The client's choice of id. */
  id?: string;
  /** `host/owner/name`; its checkout is found when no `repoPath` is given. */
  repo?: string | null;
  title: string;
  description?: string;
  criteria?: string[];
  repoPath?: string | null;
  source?: TaskSource | null;
  /** Defaults to `feature`. A PR task also names the PR's branch and its prepared worktree. */
  route?: TaskRoute;
  branch?: string | null;
  worktreePath?: string | null;
  /** The Jira issue to link from the start; absent, a key in the title or description links by itself. */
  jira?: JiraLink | null;
  /** A card made from a ticket is linked only to its own source: no Jira key is looked for in the text a stranger wrote. (`jira: null` means "not given", so it cannot say this.) */
  noJiraDetection?: boolean;
  /** The task's own engine per pack (the work order's `stages`); checked against the packs by the caller. */
  stages?: StageEngines;
  /** What triage_signals said about the issue, when intake ran it. */
  classification?: TaskClassification | null;
  record?: TriageRecord | null;
  evidence?: EvidencePack | null;
  /** The machine's alone (a split's approval sets it; `POST /tasks` has no such field): what stacks this card on others. */
  stack?: { audience?: ReturnType<typeof cardOf>["audience"]; splitFrom?: string; splitPart?: { n: number; of: number }; dependsOn?: string[]; startWhenReady?: boolean; riskFloor?: "low" | "medium" | "high" };
}

/** What the pipeline asks of git: the workspace's state, its removal, the PR head sync, the diff and the revert. */
export type PipelineGit = Pick<GitPort, "isClone" | "syncPrHead" | "unpushedCommits" | "branchDiffStat" | "removeWorktree" | "revertCommit" | "removeCardSiblings"> & Partial<Pick<GitPort, "branchBase" | "isAncestor" | "headCommit" | "cardAnchor">>;

export interface PipelineOptions {
  /** The diff of a PR the machine opened for a card, read from GitHub by the card's checkout and the PR's number (the GitHub port's `prDiff`). A part of a ticket in
   *  another repository reads its dependency's change through it. Absent, the part sees the dependency's PR and summary only. */
  dependencyDiff?: (repoPath: string, number: number) => Promise<string>;
  /** The second line of the ticket safety screen. It answers true when the safety screen holds the ticket behind a source, so the pipeline makes no card from it. It answers `site_required` for a bare Jira key that two sites hold. */
  sourceHeld?: (source: TaskSource | null) => Promise<boolean | "site_required">;
  /** True when a person released the ticket behind a source from the safety hold. The pipeline stores every card made from it with `safetyReleased` on its source, so the card runs untrusted, whatever made it. */
  sourceReleased?: (source: TaskSource | null) => Promise<boolean>;
  /**
   * The safety screen on the text of a work order. The pipeline imports nothing of the tickets feature, so the wiring hands it this function.
   * The pipeline asks it for a Luna Notch ticket, for a session's ticket, and for a tracker source that a client sent. It does not ask for an operator's own ticket.
   * Without it, the pipeline screens nothing.
   */
  screenText?: (text: { key: string; title: string; description: string }) => Promise<{ verdict: "safe" | "suspicious" | "unsafe" }>;
  /** The task store; main passes the Postgres one (with the stream's change log), a test passes the same over its database. */
  store: TaskStore;
  /** The git port: the workspace's state and removal, the PR head sync, the diff stat and the revert. */
  git: PipelineGit;
  /** The sandbox port: whether a stage container still runs, and removing one. */
  sandbox: Pick<SandboxPort, "containerRunning" | "removeContainer">;
  /** Moves a watching card's workspace to its PR's head as it is now, before a person loops it back from the board; tests inject a fake, the default runs git. */
  syncPrHead?: (repoPath: string, headRef: string, path: string) => Promise<void>;
  /** Bringing back a card archived as `pr_closed` whose PR is open (`restore`): what GitHub says of the PR (`open` only when it is open and not merged), and
   *  the card's workspace made again at the PR's head (its branch fetched from origin, never started from the default branch). Absent, nothing is restored. */
  restoreCard?: {
    prOpen: (pr: { slugOf: string; number: number } | { repoPath: string; number: number }) => Promise<boolean>;
    seed: (task: TaskRow) => Promise<{ path: string; branch: string }>;
  };
  /** A card that came from a ticket the tracker port knows is split into child tickets, never child cards (slice 11 wires it): `knows` answers where the card's ticket lives, `create` makes the children there once a person approved. */
  splitTickets?: {
    knows(task: TaskRow): Promise<{ tool: string; key: string } | null>;
    create(task: TaskRow, children: SplitChild[], gateId: string, floor: "low" | "medium" | "high"): Promise<{ keys: string[] }>;
  };
  /** The stream's log of entity changes, for what a deleted task takes with it. */
  changes?: ChangeLog;
  /** A person's budgets over the environment's (RFC 0015), and when a project's month began; absent, only the environment's and luna.yaml's ceilings hold. */
  budgets?: { store: BudgetStore; monthStart(now: Date): Promise<Date> };
  /** The recipe a ticket, or its project, names; absent, none does. */
  recipes?: RecipeSource;
  /** What triage and plan read of the ticket: its comments, the labels that exist, what a person set. Absent, they read none. */
  hints?: HintSource;
  /** The checkout of `host/owner/name`, and the address of a checkout; absent, neither is known. */
  checkoutOf?: (repo: string) => Promise<string | null>;
  repoOf?: (repoPath: string) => Promise<string | null>;
  /** Whether the project of a checkout is on; a held draft of one that is off is not released. Absent, always. */
  repoActive?: (repoPath: string | null) => Promise<boolean>;
  /** The planner project a ticket of `host/owner/name` belongs to (made the first time); null where the repository has none. Absent, a ticket keeps the project its creator gave, if any. */
  projectOf?: (repo: string) => Promise<string | null>;
  /** Looks at an open release question (the ship approval) against GitHub: `merged` closes it as an automatic approval, `{ approvedBy, head }` names the reviewers whose approving review of the PR counts (the first the approver rules allow approves the release), `withdraw` takes it back so the watch asks again, `keep` leaves it. Nothing polls while a person is asked, so `tick` calls it at most once per `shipProbeMs`. */
  shipGateProbe?: ShipGateProbe;
  /** The shortest time between two probes of one card's release question (the repository's poll interval); 0 probes on every tick. */
  shipProbeMs?: number | null;
  /** Ends a card's kept sandbox (its extra folders) when the card is resumed or closed. Never throws into the pipeline. */
  releaseKept?: (taskId: string) => Promise<void>;
  /** Where each stage run is reported as a span; the no-op without a backend. */
  telemetry?: Telemetry;
  /** Called after each event is stored; the API streams these to the board. */
  onEvent?: (event: EventRow) => void;
  /** The Jira site (`https://acme.atlassian.net`), for a machine with one: with it, a `PLAT-123` in a new ticket's text links the issue. Null: no detection. */
  jiraSite?: string | null;
  /** The configured Jira sites, read for each new ticket; over `jiraSite`. With several, only a full address in the text links. */
  jiraSites?: () => readonly string[];
  /** Writes what a person did after an escalation (the commits made on the branch since, names and counts) once they resume the card; answers the file's path. */
  escalationTruth?: (task: TaskRow, approval: ApprovalRow, commits: CommitFact[], corrected: string | null) => Promise<string>;
  /** The commits made on the branch after a time, with each file's name and line counts (no content). */
  commitsSince?: (worktreePath: string, sinceSha: string) => Promise<CommitFact[]>;
  /** The worktree's HEAD now: the escalated gate stores it, and what a person commits after it is ground truth. */
  headOf?: (worktreePath: string) => Promise<string>;
  /** Runs the `escalation_reason` decision on a Build escalation; its `decide` is bound late and read at call time (null: the agent's own word stands). */
  escalationDecide?: { decide: Decide | null };
  /** The wait before each retry of a transient environment failure (`TRANSIENT_BACKOFF_MS`), and the timer that waits it; tests shorten both. */
  transientBackoffMs?: readonly number[];
  transientSleep?: (ms: number, signal: AbortSignal) => Promise<void>;
  /** The token economy: folds each finished stage run into the repository's envelope and ledger; absent, nothing is kept. */
  economy?: Economy;
  /** Runs the fact_propose pack when a card closes; bound late (once PackRuns exists). Absent or null, no card asks for facts. */
  proposer?: { run: Propose | null };
  /** Every repository's settings, in the database (RFC 0015, B9); absent, the policy store's own, else a store in memory. */
  settings?: ProjectSettings;
  /** Whether the repo has settings (a row, imported from its luna.yaml the first time it is seen); a task on one without runs setup first. Tests pass a fake. */
  hasConfig?: (repoPath: string) => boolean | Promise<boolean>;
  /** Resolves a card's repository, project, owners and history by script when it starts; absent, a card starts as it is. */
  contextSetup?: ContextDeps;
  /** Intake's duplicate check; absent, no card is checked. */
  dedup?: DedupPort;
  /** The board's PUBLIC address (`MACHINE_PUBLIC_URL`), for the link a merged duplicate's source is given when its reporter may see the kept card; never the machine's own address. */
  publicBoardUrl?: string;
  /** The repositories the machine knows (the repository map, remembered checkouts): the only ones a person may give the context gate. Absent, none. */
  knownRepos?: () => Promise<string[]>;
  /** Saves the approved settings (the gate's luna.yaml text) as the repository's; no file is written. Tests pass a fake. */
  writeConfig?: (repoPath: string, text: string, route: TaskRow["route"]) => Promise<void>;
  /** Run stages inside the request instead of in the background. Tests use this. */
  inline?: boolean;
  /** Tasks that can be driving a stage at once, across every repo. The rest queue. */
  maxConcurrentTasks?: number;
  /** Running tasks one repo may hold at once; null or absent means no cap. */
  maxPerRepo?: number | null;
  /** Tasks that may drive one stage at once, e.g. `{ implementing: 2 }`; a stage not named has no cap. */
  maxPerStage?: Record<string, number>;
  /** Whether a stage container is still running at boot; tests pass a fake. */
  containerRunning?: (name: string) => Promise<boolean>;
  /** Removes the leftover relay and secrets folders of runs a killed machine left, except the runs in `keep` (their container still runs); recover() awaits it before it re-attaches. Tests pass a fake. */
  sweepRunSecrets?: (keep: ReadonlySet<string>) => Promise<unknown>;
  /** Removes the proxy and the card network of a run by its container's name, once recover() removed that container; main wires the docker one, tests pass a fake (none by default). */
  removeRunNetwork?: (container: string) => Promise<void>;
  /** Stops and removes a container recover() decided not to re-attach to; tests pass a fake. */
  removeContainer?: (name: string) => Promise<void>;
  /** Undoes one commit in a worktree; tests pass a fake. */
  revertCommit?: (worktreePath: string, sha: string) => Promise<void>;
  /** The branch's diff against its base, for the card; tests pass a fake. */
  diffStat?: (worktreePath: string, repoPath: string | null) => Promise<{ added: number; removed: number } | null>;
  /** What the close step needs once a task is approved for good. Without it, nothing is closed on the host. */
  closeDeps?: CloseDeps;
  /** Where a merged card's retro leaves its outputs (decision 25): the truth file's directory, the machine's own facts, the graph's misses file and the Build Report's out-of-map files. */
  retroOutputs?: RetroOutputs;
  /** Who owns paths at the default branch, from CODEOWNERS (the code graph port's `owners`). The outside-approver rule reads only this, never a model's owners; absent, the rule is not enforced and says so. */
  owners?: (repoPath: string, paths: string[]) => Promise<Exclude<OwnersFound, "failed">>;
  /** Keeps the approved plan and what changed before it (ground truth); answers where. A failure is logged and never blocks the approval. */
  groundTruth?: (task: TaskRow, approval: ApprovalRow) => Promise<string>;
  /** Keeps what a person answered at the design sign-off (a waiver, an approval, a send-back) in `ground-truth/design_parity/` (RFC 0013); absent, none is kept. Only read when the repo keeps truth. */
  designTruth?: (task: TaskRow, name: string, body: object) => Promise<string>;
  /** False when the card's repository keeps no ground truth (`learning.truth: false`): no file is written for it. Absent, every card keeps it. */
  truthKept?: (task: TaskRow) => Promise<boolean>;
  /** Keeps a person's priority edit (levels and sub-scores) in `ground-truth/priority/`; absent, none is kept. */
  priorityTruth?: (entry: PriorityTruthEntry) => Promise<unknown>;
  /** Writes a person's thumbs on an Evidence Pack (`ground-truth/evidence/`); absent, the answer is only logged. */
  evidenceFeedback?: (task: TaskRow, pack: EvidencePack, feedback: { useful: boolean; note?: string | undefined }, at: Date) => Promise<string>;
  /** Writes onto a decision's record what a person's decision at a gate says about it (RFC 0005 wave 7). */
  truth?: DecisionTruth;
  /** Spend ceilings in USD; either unset means no ceiling of that kind. */
  budget?: Budget;
  /** On shutdown: `requeue` (default) parks running tasks for the next boot; `escalate` waits for you. */
  restartPolicy?: RestartPolicy;
  /** Each repo's luna.yaml (its monthly budget, auto-approval, concurrency); defaults when absent. */
  policies?: Pick<PolicyStore, "for">;
  /** Called once per threshold a scope crosses: 80, 90 and 100% of a task's, a repo's month's or the day's ceiling. */
  onAlert?: (alert: BudgetAlert) => void;
  /** The monthly caps per engine: told about every stage run with a cost, to raise their alerts. */
  engineBudgets?: Pick<EngineBudgetWatch, "afterRun">;
  /** Which engines this machine has a credential for: a queued task's next stage is held by the
   *  usage window of the engine it would really run on. Absent, every engine counts as available. */
  credentials?: Pick<Credentials, "check">;
}

export type { BudgetAlert } from "@hardness/contracts";

const ALERT_STEPS: ReadonlyArray<80 | 90 | 100> = [80, 90, 100];

export interface Budget {
  /** Per task, over all its stage runs. Over it, the task escalates before its next stage. */
  taskUsd?: number | null;
  /** Over the trailing 24 hours. Over it, nothing is claimed and running tasks park between stages. */
  dailyUsd?: number | null;
}

const DAY_MS = 24 * 60 * 60_000;
const usd = (value: number) => `$${value.toFixed(2)}`;
/** The first instant of the current calendar month, local time. */
const monthStart = (now = new Date()) => new Date(now.getFullYear(), now.getMonth(), 1);
/** `2026-10`, the repo-month alert key. */
const monthKey = (now = new Date()) => `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, "0")}`;
const dayKey = (now = new Date()) => now.toISOString().slice(0, 10);

interface DecisionRecord {
  decision: Decision;
  /** The gate the person answered, when they named it: checked under the row lock, so another gate is never answered in its place. */
  gate?: string;
  reason?: string;
  response?: Record<string, unknown>;
}

/** Triage's archive reasons as the task's `ArchiveReason` keeps them (the set the board and the API pin). */
const TRIAGE_ARCHIVE: Record<string, ArchiveReason> = { duplicate: "duplicate", out_of_scope: "not_for_agent", not_actionable: "not_for_agent", stale: "rejected" };

interface Extra {
  /** Stage output to keep, e.g. triage questions shown at the next gate. */
  detail?: Record<string, unknown>;
  /** Your answer to the gate the task is waiting at. */
  decision?: DecisionRecord;
  /** States the task must still be in, checked under its row lock: a decision made on a listed row. */
  onlyFrom?: ReadonlySet<TaskState>;
  /** Checked under the row lock against the gate as it is now, before anything moves; throws to refuse. */
  guard?: (open: ApprovalRow | null) => Promise<void>;
  /** A clock answers, and not a person: refused for a ticket a session wrote. */
  clock?: boolean;
  /** Under the row lock, with the move: what else the row takes. It throws to refuse the move. */
  within?: (task: TaskRow, tx: TaskTx) => Promise<Partial<TaskRow> | void>;
  /** Events written in the same transaction as the move, after it: they exist only if the decision went through, and before the next stage reads them. */
  record?: Array<{ kind: string; payload: Record<string, unknown> }>;
}

/** A stage run a restart found still running in its container: drive it from where it is. */
interface Resume {
  runId: string;
  attempt: number;
  container: string;
  inputCommit: string | null;
  engine: EngineId | null;
}

/** Extra wait after a usage window's reset time before trying again. */
const RESUME_MARGIN_MS = 30_000;
/** A running task with no loop younger than this may be between its transition and its slot. */
const ORPHAN_GRACE_MS = 60_000;
/** How long abort() waits for the dying stage to let go of its slot before returning anyway. */
const ABORT_WIND_DOWN_MS = 15_000;
/** Identical consecutive failures of one stage before the stuck detector escalates. */
const STUCK_REPEATS = 3;
/** How long one rate-limit result holds its credential's claims when it names no reset time. */
const LATCH_FALLBACK_MS = 5 * 60_000;

/** Verifying's per-case verdicts from its detail (`cases: [{title, ok}]`), or null when it gave none. */
function casesOf(detail: Record<string, unknown> | undefined): StageRunCase[] | null {
  const cases = detail?.cases;
  if (!Array.isArray(cases)) return null;
  const rows = cases.flatMap((c) => {
    const row = c as { title?: unknown; ok?: unknown };
    return typeof row.title === "string" && typeof row.ok === "boolean" ? [{ title: row.title, ok: row.ok }] : [];
  });
  return rows.length > 0 ? rows : null;
}


/** Stages that only poll GitHub from the host: a restart runs them again. */
const HOST_POLLERS: ReadonlySet<TaskState> = new Set<TaskState>(["ci_watch", "awaiting_ship", "shipping"]);

const objectOf = (value: unknown): Record<string, unknown> | undefined => (value !== null && typeof value === "object" && !Array.isArray(value) ? (value as Record<string, unknown>) : undefined);

/** What a failed run of a retry loop's stage was, for the escalation that names the loop's failures: its kind (the step Verify failed at, `unanswered` for a run
 *  that gave no answer, else the stage) and one line of why. Nothing when the run said nothing about itself. */
function failureOf(stage: TaskState, result: StageResult): { failure: { kind: string; line: string } } | Record<string, never> {
  if (stage !== "verifying" && stage !== "e2e" && stage !== "ci_watch") return {};
  const detail = result.detail ?? {};
  const unanswered = stage === "verifying" && detail.runFailed === true && (result.findings ?? []).length === 0;
  const said = [detail.summary, detail.reason, detail.error, result.findings?.[0]?.title].find((v): v is string => typeof v === "string" && v.trim() !== "");
  if (!said) return {};
  const kind = unanswered ? "unanswered" : typeof detail.step === "string" && detail.step !== "" ? detail.step : stage === "ci_watch" ? "ci" : stage === "verifying" ? "verify" : stage;
  return { failure: { kind, line: said.replace(/\s+/g, " ").trim().slice(0, 120) } };
}

/** Coverage of a revised list of criteria by the scenarios on the gate: the stored report (the shape the plan stage writes), what is open, and the bar.
 *  Null for a gate with no scenarios. A scenario tied by id to a criterion the edit removed is named: it proves nothing now. */
function revisedCoverage(criteria: Criterion[], cases: unknown, previous: Record<string, unknown> | undefined, barOf: number | undefined) {
  if (!Array.isArray(cases) || cases.length === 0) return null;
  const scenarios = cases.flatMap((c) => {
    const parsed = Scenario.safeParse(c);
    return parsed.success ? [parsed.data] : [];
  });
  const untestable = (Array.isArray(previous?.untestable) ? previous.untestable.map(String) : []).filter((u) => criteria.some((c) => c.id === u));
  const report = coverageOf(criteria, scenarios, { untestable });
  const textOf = (id: string) => criteria.find((c) => c.id === id)?.text ?? id;
  const orphans = scenarios.filter((s) => s.criterion_ref && !criteria.some((c) => c.id === s.criterion_ref));
  const open = [
    ...report.gaps.filter((g) => !report.untestable.includes(g)).map((g) => `${g} has no scenario: ${textOf(g)}`),
    ...report.thin.map((g) => `${g} has no edge or failure scenario, and its text has a word that often marks a limit or an error ("${limitOrErrorWord(textOf(g)) ?? "?"}"): ${textOf(g)}`),
    ...orphans.map((s) => `${s.id ?? s.title} is tied to ${s.criterion_ref}, which is no longer a criterion`),
  ];
  const bar = barOf ?? FACTORY_DEFAULTS.plan.coverage_score_min;
  return {
    report,
    bar,
    open,
    stored: { score: report.score, bar, gaps: report.gaps, thin: report.thin, untestable: report.untestable, open, per: report.per.map((p) => ({ id: p.criterion.id, text: p.criterion.text, scenarios: p.scenarios, types: p.types })) },
  };
}

/** The owners a code map names, as the gate keeps it; none for a gate with no map. */
function ownersOf(map: unknown): string[] {
  const owners = (map as { owners?: unknown } | null | undefined)?.owners;
  return Array.isArray(owners) ? owners.map(String) : [];
}

/** The gate's v2.2 Plan after a person's edit: the brief, criteria (ids kept), assumptions, rollback and steps follow, the version rises. */
function revisePlan(current: unknown, after: Record<string, unknown>, steps?: PlanStep[]): Plan | null {
  const parsed = Plan.safeParse(current);
  if (!parsed.success) return null;
  const plan = parsed.data;
  // The high-water mark of criterion numbers: a Plan written without one is read from the ids it has.
  const floor = plan.next_criterion ?? Math.max(0, ...plan.acceptance_criteria.map((c) => Number(/^C(\d+)$/.exec(c.id)?.[1] ?? 0)));
  const criteria = Array.isArray(after.criteria) ? reviseCriteria(plan.acceptance_criteria, after.criteria.map(String), floor) : plan.acceptance_criteria;
  return {
    ...plan,
    ...(typeof after.brief === "string" ? { goal: after.brief } : {}),
    ...(Array.isArray(after.criteria) ? { acceptance_criteria: criteria, next_criterion: Math.max(floor, ...criteria.map((c) => Number(/^C(\d+)$/.exec(c.id)?.[1] ?? 0))) } : {}),
    ...(Array.isArray(after.assumptions) ? { assumptions: after.assumptions.map(String) } : {}),
    ...(typeof after.rollback === "string" ? { rollback: after.rollback } : {}),
    ...(steps ? { steps: steps.map(stepOf) } : {}),
    version: plan.version + 1,
  };
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export class Pipeline {
  private readonly store: TaskStore;
  private readonly git: PipelineGit;
  private readonly onEvent: (event: EventRow) => void;
  private readonly hasConfig: (repoPath: string) => boolean | Promise<boolean>;
  private readonly settings: ProjectSettings;
  private readonly syncPrHead: (repoPath: string, headRef: string, path: string) => Promise<void>;
  private readonly restoreCard: PipelineOptions["restoreCard"] | null;
  private readonly contextDeps: ContextDeps | null;
  private readonly dedupDeps: DedupPort | null;
  private readonly boardUrl: string | null;
  private readonly knownRepos: (() => Promise<string[]>) | null;
  private readonly escalationDecide: { decide: Decide | null };
  private readonly transientBackoff: readonly number[];
  private readonly transientSleep: (ms: number, signal: AbortSignal) => Promise<void>;
  private readonly budgets: PipelineOptions["budgets"] | null;
  private readonly recipes: RecipeSource | null;
  private readonly hints: HintSource | null;
  private readonly checkoutOf: (repo: string) => Promise<string | null>;
  private readonly repoOf: (repoPath: string) => Promise<string | null>;
  private readonly repoActive: ((repoPath: string | null) => Promise<boolean>) | undefined;
  private readonly projectOf: (repo: string) => Promise<string | null>;
  private readonly economy: Economy;
  private readonly proposer: { run: Propose | null } | undefined;
  private readonly escalationTruth: NonNullable<PipelineOptions["escalationTruth"]> | undefined;
  private readonly commitsSince: NonNullable<PipelineOptions["commitsSince"]> | undefined;
  private readonly headOf: PipelineOptions["headOf"];
  private readonly writeConfig: (repoPath: string, text: string, route: TaskRow["route"]) => Promise<void>;
  private readonly inline: boolean;
  private maxConcurrentTasks: number;
  /** Taking no new work: running stages finish, the queue waits. `drain()` / `resumeClaims()`. */
  private draining = false;
  private maxPerRepo: number | null;
  private readonly maxPerStage: Record<string, number>;
  private readonly containerRunning: (name: string) => Promise<boolean>;
  private readonly removeContainer: (name: string) => Promise<void>;
  private readonly removeRunNetwork: ((container: string) => Promise<void>) | undefined;
  private readonly sweepRunSecrets: ((keep: ReadonlySet<string>) => Promise<unknown>) | undefined;
  /** The stage each loop is driving right now, for the per-stage caps. */
  private readonly stages = new Map<string, TaskState>();
  /** Loops polling GitHub (ci_watch, and shipping while its monitor waits for a merge): they hold no slot, so the pool is free for work that computes. */
  private readonly offPool = new Set<string>();
  private readonly revertCommit: (worktreePath: string, sha: string) => Promise<void>;
  private readonly diffStat: (worktreePath: string, repoPath: string | null) => Promise<{ added: number; removed: number } | null>;
  private readonly closeDeps: CloseDeps | undefined;
  private readonly retroOutputs: RetroOutputs | undefined;
  private readonly releaseKept: ((taskId: string) => Promise<void>) | undefined;
  private readonly groundTruth: PipelineOptions["groundTruth"];
  private readonly designTruth: PipelineOptions["designTruth"];
  private readonly truthKept: NonNullable<PipelineOptions["truthKept"]>;
  private readonly options_priorityTruth: PipelineOptions["priorityTruth"];
  private readonly evidenceFeedbackWriter: PipelineOptions["evidenceFeedback"];
  private readonly owners: PipelineOptions["owners"];
  private readonly truth: DecisionTruth | undefined;
  private readonly shipGateProbe: PipelineOptions["shipGateProbe"];
  private shipProbeMs: number | null;
  /** Where an out-of-scope card may move instead of being archived: the other repositories of its Jira project (`setReroute`). */
  private reroute: { candidates(task: TaskRow): Promise<RerouteCandidate[]> } | null = null;
  readonly budget: Required<Budget>;
  private readonly restartPolicy: RestartPolicy;
  private readonly policies: Pick<PolicyStore, "for">;
  private readonly onAlert: (alert: BudgetAlert) => void;
  private readonly jiraSites: () => readonly string[];
  private readonly splitTickets: PipelineOptions["splitTickets"] | null;
  private readonly sourceHeld: PipelineOptions["sourceHeld"] | null;
  private readonly dependencyDiff: PipelineOptions["dependencyDiff"] | null;
  private readonly sourceReleased: PipelineOptions["sourceReleased"] | null;
  private readonly screenText: PipelineOptions["screenText"] | null;
  /** The highest threshold already raised per scope key (`task:<id>`, `repo:<path>:<month>`, `day:<date>`). */
  private readonly alerted = new Map<string, number>();
  /** Set by shutdown(): no slot is filled and no loop started from here on. */
  private stopping = false;
  /** The abort signal of each task currently driving a stage. Its size is the active count. */
  private readonly loops = new Map<string, AbortController>();
  private readonly resumeTimers = new Map<string, NodeJS.Timeout>();
  /** Per credential, the epoch ms until which queued work that would spend it is held: one usage
   *  window is shared by every stage on that credential, and by no other. */
  private readonly latches = new Map<CredentialOwner, number>();
  /** The credential whose window each paused task hit, so resuming it opens that window again. */
  private readonly pausedOn = new Map<string, CredentialOwner>();
  private readonly credentials: Pick<Credentials, "check">;
  private readonly engineBudgets: Pick<EngineBudgetWatch, "afterRun"> | null;
  private readonly telemetry: Telemetry;
  private supervisor: NodeJS.Timeout | undefined;

  constructor(
    private readonly runnerFor: (stage: TaskState) => StageRunner,
    options: PipelineOptions,
  ) {
    this.store = options.store;
    this.git = options.git;
    this.onEvent = options.onEvent ?? (() => {});
    this.escalationDecide = options.escalationDecide ?? { decide: null };
    this.transientBackoff = options.transientBackoffMs ?? TRANSIENT_BACKOFF_MS;
    this.transientSleep = options.transientSleep ?? ((ms, signal) => wait(ms, signal));
    this.budgets = options.budgets ?? null;
    this.recipes = options.recipes ?? null;
    this.hints = options.hints ?? null;
    this.checkoutOf = options.checkoutOf ?? (async () => null);
    this.repoOf = options.repoOf ?? (async () => null);
    this.repoActive = options.repoActive;
    this.projectOf = options.projectOf ?? (async () => null);
    this.economy = options.economy ?? noEconomy();
    this.proposer = options.proposer;
    this.escalationTruth = options.escalationTruth;
    this.commitsSince = options.commitsSince;
    this.headOf = options.headOf;
    this.contextDeps = options.contextSetup ?? null;
    this.dedupDeps = options.dedup ?? null;
    this.boardUrl = options.publicBoardUrl ?? null;
    this.knownRepos = options.knownRepos ?? null;
    const ownPolicies = options.policies ? null : new PolicyStore();
    this.settings = options.settings ?? (options.policies instanceof PolicyStore ? options.policies.settings : (ownPolicies?.settings ?? new ProjectSettings()));
    this.hasConfig = options.hasConfig ?? ((repoPath) => this.settings.hasSettings(repoPath));
    this.syncPrHead = options.syncPrHead ?? options.git.syncPrHead;
    this.restoreCard = options.restoreCard ?? null;
    this.writeConfig = options.writeConfig ?? (async (repoPath, text, route) => void (await this.settings.save(await this.settings.keyOf(repoPath), valuesOfText(text), route === "config" ? "person" : "setup")));
    this.inline = options.inline ?? false;
    this.maxConcurrentTasks = options.maxConcurrentTasks ?? 4;
    this.maxPerRepo = options.maxPerRepo ?? null;
    this.maxPerStage = options.maxPerStage ?? {};
    this.containerRunning = options.containerRunning ?? options.sandbox.containerRunning;
    this.removeContainer = options.removeContainer ?? options.sandbox.removeContainer;
    this.sweepRunSecrets = options.sweepRunSecrets;
    this.removeRunNetwork = options.removeRunNetwork;
    this.revertCommit = options.revertCommit ?? options.git.revertCommit;
    this.diffStat = options.diffStat ?? options.git.branchDiffStat;
    this.closeDeps = options.closeDeps;
    this.retroOutputs = options.retroOutputs;
    this.releaseKept = options.releaseKept;
    this.groundTruth = options.groundTruth;
    this.designTruth = options.designTruth;
    this.options_priorityTruth = options.priorityTruth;
    this.truthKept = async (task) => (await options.truthKept?.(task).catch(() => true)) ?? true;
    this.evidenceFeedbackWriter = options.evidenceFeedback;
    this.owners = options.owners;
    this.truth = options.truth;
    this.shipGateProbe = options.shipGateProbe;
    this.shipProbeMs = options.shipProbeMs === undefined ? 0 : options.shipProbeMs;
    this.budget = { taskUsd: options.budget?.taskUsd ?? null, dailyUsd: options.budget?.dailyUsd ?? null };
    this.restartPolicy = options.restartPolicy ?? "requeue";
    this.policies = options.policies ?? ownPolicies!;
    this.onAlert = options.onAlert ?? (() => {});
    const oneSite = siteName(options.jiraSite);
    this.jiraSites = options.jiraSites ?? (() => (oneSite ? [oneSite] : []));
    this.splitTickets = options.splitTickets ?? null;
    this.sourceHeld = options.sourceHeld ?? null;
    this.dependencyDiff = options.dependencyDiff ?? null;
    this.sourceReleased = options.sourceReleased ?? null;
    this.screenText = options.screenText ?? null;
    this.credentials = options.credentials ?? { check: () => Promise.resolve({ available: true }) };
    this.engineBudgets = options.engineBudgets ?? null;
    this.telemetry = options.telemetry ?? noTelemetry();
  }

  /** The repo's policy, from its luna.yaml. */
  policyFor(repoPath: string | null): Promise<Policy> {
    return this.policies.for(repoPath);
  }

  /** What the repo has spent this calendar month, in USD. */
  private repoSpentThisMonthUsd(repoPath: string): Promise<number> {
    return this.store.repoSpendSinceUsd(repoPath, monthStart());
  }

  /** The repos that cannot start a stage right now: over their PIPELINE.md monthly ceiling.
   *  Only repos with a queued task are looked at, so an idle repo costs no query. */
  private async reposOverMonth(): Promise<Set<string>> {
    const over = new Set<string>();
    const queued = (await this.store.listTasks()).filter((t) => t.queued && t.repoPath);
    for (const repo of new Set(queued.map((t) => t.repoPath!))) {
      const { monthlyBudgetUsd } = await this.policies.for(repo);
      if (monthlyBudgetUsd !== null && (await this.repoSpentThisMonthUsd(repo)) >= monthlyBudgetUsd) over.add(repo);
    }
    return over;
  }

  /** What the trailing 24 hours have cost, in USD. */
  spentTodayUsd(): Promise<number> {
    return this.store.spendSinceUsd(new Date(Date.now() - DAY_MS));
  }

  /** True while the day's spend sits at or over its ceiling: no new stage should start. */
  private async dayOver(): Promise<boolean> {
    const limit = await this.dayLimitUsd();
    if (limit === null) return false;
    return (await this.spentTodayUsd()) >= limit;
  }

  /** The day's ceiling: a person's when they set one, else the environment's. */
  async dayLimitUsd(): Promise<number | null> {
    return (await this.budgets?.store.get("day", TODAY))?.limitUsd ?? this.budget.dailyUsd;
  }

  /** A project's ceiling and what its tickets have spent this calendar month; null when it has none. */
  private async projectBudget(projectId: string): Promise<{ limitUsd: number; spentUsd: number } | null> {
    const limitUsd = (await this.budgets!.store.get("project", projectId))?.limitUsd ?? null;
    return limitUsd === null ? null : { limitUsd, spentUsd: await this.projectSpentUsd(projectId) };
  }

  /** What a project's tickets have spent this calendar month. */
  async projectSpentUsd(projectId: string): Promise<number> {
    return this.budgets ? this.budgets.store.projectSpendSinceUsd(projectId, await this.budgets.monthStart(new Date())) : 0;
  }

  /** The queued tasks whose project is over its month: they wait, state kept, until it moves on or is raised. */
  private async heldByProject(): Promise<Set<string>> {
    const held = new Set<string>();
    if (!this.budgets || !(await this.budgets.store.list()).some((b) => b.scope === "project" && b.limitUsd !== null)) return held;
    const queued = (await this.store.listTasks()).filter((t) => t.queued).map((t) => t.id);
    const over = new Map<string, boolean>();
    for (const [id, project] of await this.budgets.store.projectsOf(queued)) {
      if (!over.has(project)) {
        const budget = await this.projectBudget(project);
        over.set(project, budget !== null && budget.spentUsd >= budget.limitUsd);
      }
      if (over.get(project)) held.add(id);
    }
    return held;
  }

  async createTask(input: NewTask, from?: FromClient): Promise<TaskRow> {
    await this.refuseHeld(input.source);
    await this.screenOrder(input, from);
    const task = await this.store.createTask(this.newRow(await this.placed(await this.withRelease(input))));
    await this.log(task.id, "task.created", { title: task.title, ...(input.route && input.route !== "feature" ? { route: input.route } : {}) });
    return this.get(task.id);
  }

  /** A work order under an `Idempotency-Key`: the first call makes the task, a retry with the same
   *  body answers that task (`created: false`), another body under the key is an `IdempotencyConflictError`
   *  naming the task. "The same body" is the same canonical order (`orderHash`); a key stored before
   *  bodies were canonical keeps its hash of the body as it was sent, which a retry still matches. */
  async createTaskOnce(order: NewTask & Record<string, unknown>, key: string, from?: FromClient): Promise<{ task: TaskRow; created: boolean }> {
    await this.refuseHeld(order.source as TaskSource | null | undefined);
    await this.screenOrder(order, from);
    // The hash is of the order as it came, because a retry sends the same body. The machine marks the stored source after that.
    const hash = orderHash(order);
    const { task, created } = await this.store.createTaskOnce(this.newRow(await this.placed(await this.withRelease(order))), key, hash);
    const legacy = () => createHash("sha256").update(canonicalJson(order)).digest("hex");
    if (task.requestHash !== hash && task.requestHash !== legacy()) throw new IdempotencyConflictError(key, task.id);
    if (created) await this.log(task.id, "task.created", { title: task.title });
    return { task: created ? await this.get(task.id) : task, created };
  }

  /** `POST /tasks/batch`: every row's ticket or none, then nothing more here: the caller starts the ones that asked. A row is the work order `POST /tasks`
   *  takes under the same key, so either route answers the other's ticket; `ref`, `start` and `dependsOnRefs` are not part of it. */
  async createBatch(orders: ReadonlyArray<NewTask & Record<string, unknown> & { ref: string; idempotencyKey: string; dependsOnRefs?: string[] }>, from?: FromClient): Promise<Array<{ task: TaskRow; created: boolean }>> {
    const twice = (values: string[]) => values.find((value, i) => values.indexOf(value) !== i);
    const again = twice(orders.map((o) => o.ref)) ?? twice(orders.map((o) => o.idempotencyKey)) ?? twice(orders.flatMap((o) => (o.id ? [o.id] : [])));
    if (again !== undefined) throw new Refusal(400, "invalid_request", `two rows have the same ref, idempotencyKey or id: ${again}`);
    refuseCycles(orders);
    // Every row is checked before any is made: a held source, or text that the screen holds, makes none of them.
    for (const order of orders) {
      await this.refuseHeld(order.source);
      await this.screenOrder(order, from);
    }
    const rows = await Promise.all(
      orders.map(async ({ ref, idempotencyKey, dependsOnRefs = [], ...sent }): Promise<BatchRow> => {
        const order = sent as NewTask & Record<string, unknown>;
        // The hash is of the order as it came; the stored source gets the release mark after that, as in `createTaskOnce`.
        const placed = await this.placed(await this.withRelease(order));
        return { ref, key: idempotencyKey, hash: orderHash(order), id: order.id ?? randomUUID(), refs: dependsOnRefs, make: (dependsOn) => this.newRow({ ...placed, ...(dependsOn.length > 0 ? { stack: { dependsOn } } : {}) }) };
      }),
    );
    const made = await this.store.createBatch(rows);
    for (const { task, created } of made) if (created) await this.log(task.id, "task.created", { title: task.title });
    return made;
  }

  /** The order with both names of its repository, where the machine knows the other one, and the project of that repository when its creator gave none: a
   *  project is not inert: its monthly budget holds its queued tickets, its recipe gives them an engine and start text, and its prefix and their number
   *  fill `{{task.id}}` there. A project that cannot be made leaves the ticket with none, said as a warning. */
  private async placed<T extends NewTask>(input: T): Promise<T> {
    const repoPath = input.repoPath ?? (input.repo ? await this.checkoutOf(input.repo).catch(() => null) : null);
    const repo = input.repo ?? (input.repoPath ? await this.addressOf(input.repoPath) : null);
    const projectId = input.projectId ?? (repo ? await this.projectOf(repo).catch((error: unknown) => (console.warn(`could not make the project of ${repo.slice(0, 200)}`, error), null)) : null);
    return { ...input, repoPath, repo, ...(projectId ? { projectId } : {}) };
  }

  /** `host/owner/name` of a checkout; null when it has no such remote. */
  private addressOf(repoPath: string): Promise<string | null> {
    return this.repoOf(repoPath).catch(() => null);
  }

  /** The order with `safetyReleased` on its source, when a person released the ticket behind it. */
  private async withRelease<T extends NewTask>(input: T): Promise<T> {
    const source = input.source;
    if (!source || !this.sourceReleased || (source.kind !== "github" && source.kind !== "jira") || (source as { safetyReleased?: boolean }).safetyReleased === true) return input;
    return (await this.sourceReleased(source)) ? { ...input, source: { ...source, safetyReleased: true } } : input;
  }

  /**
   * The safety screen on the text of a work order. It reads a Luna Notch ticket and a session's ticket whoever sends them, and a tracker source only when a client sent it.
   * An intake screens its own tickets in the ticket machine. An operator's own ticket (`luna`, `by: "person"`) is not screened.
   * A hold gives fixed words and makes no task.
   */
  private async screenOrder(order: NewTask, from?: FromClient): Promise<void> {
    if (!this.screenText) return;
    const source = order.source;
    const screened = source?.kind === "notch" || (source?.kind === "luna" && source.by === "session") || (from?.client === true && (source?.kind === "github" || source?.kind === "jira" || source?.kind === "slack"));
    if (!screened) return;
    const description = [order.description ?? "", ...(order.criteria ?? [])].filter((t) => t !== "").join("\n");
    const out = await this.screenText({ key: `task:${source!.kind}`, title: order.title, description });
    if (out.verdict !== "safe") throw new HeldSafetyError(heldKeyOf(source), "held: the text of this ticket may carry instructions for the agent");
  }

  private async refuseHeld(source: TaskSource | null | undefined): Promise<void> {
    const held = this.sourceHeld ? await this.sourceHeld(source ?? null) : false;
    if (held === "site_required") throw new HeldSafetyError(heldKeyOf(source), "held: name the Jira site of this key", "site_required");
    if (held) throw new HeldSafetyError(heldKeyOf(source));
  }

  private newRow(input: NewTask): NewTaskRow {
    const source = input.source ?? null;
    const plan = Object.fromEntries(PLAN_FIELDS.filter((field) => input[field] !== undefined).map((field) => [field, input[field]])) as PlanFieldsInput;
    return {
      ...(input.id !== undefined ? { id: input.id } : {}),
      ...(input.repo ? { repo: input.repo } : {}),
      ...(Object.keys(plan).length > 0 ? { plan } : {}),
      title: input.title,
      description: input.description ?? "",
      criteria: input.criteria ?? [],
      repoPath: input.repoPath ?? null,
      source,
      ...(input.route ? { route: input.route } : {}),
      ...(input.branch !== undefined ? { branch: input.branch } : {}),
      ...(input.worktreePath !== undefined ? { worktreePath: input.worktreePath } : {}),
      jira: input.jira ?? this.detectJira(input.title, input.description ?? "", source, input.noJiraDetection !== true),
      ...(input.stages ? { stages: input.stages } : {}),
      ...(input.classification ? { classification: input.classification } : {}),
      ...(input.record ? { record: input.record } : {}),
      ...(input.evidence ? { evidence: input.evidence } : {}),
      card: { ...cardFieldsOf({ ...input, source }), ...stackFieldsOf(input.stack, new Date().toISOString()) },
    };
  }

  /** The link a new ticket starts with: its intake source's issue, else what its text names (`detectLink`). A notch ticket gets none. */
  private detectJira(title: string, description: string, source: TaskSource | null, detect = true): JiraLink | null {
    if (source?.kind === "jira") return jiraOf({ jira: null, source });
    if (!detect || source?.kind === "notch") return null;
    return detectLink([title, description], this.jiraSites());
  }

  /** The decision's ground truth for a merge or its undo, when the card was judged by `intake_dedup`. Never throws. */
  private async dedupTruth(task: TaskRow, keptId: string, choice: "same" | "different", source: string): Promise<void> {
    const dedup = cardOf(task).dedup;
    const slot = dedup?.candidates.find((c) => c.id === keptId)?.slot;
    if (!dedup?.recordId || slot === undefined || !this.truth) return;
    await this.truth.learned({ pack: "intake_dedup", recordId: dedup.recordId, label: { [`slot${slot}`]: { choice } }, kind: "person", source, taskId: task.id }).catch(() => false);
  }

  /** `dupId` is a report of `keptId`: its source joins the kept card, its reporter follows it, the demand goes up and the priority is scored again.
   *  The duplicate is archived as a duplicate, and its source is told, in fixed words, which card tracks it. */
  async merge(dupId: string, keptId: string, by: "person" | "machine" = "person", decision?: DecisionRecord): Promise<TaskRow> {
    if (dupId === keptId) throw new MergeError("a card cannot be merged into itself");
    const dup = await this.get(dupId);
    const kept = await this.get(keptId);
    if (TERMINAL.has(dup.state)) throw new MergeError(`card ${dupId} has ended: nothing to merge`);
    if (TERMINAL.has(kept.state)) throw new MergeError(`card ${keptId} has ended: nothing to merge into`);
    if (dup.state === "in_session") throw new LocalSessionError(dup, { type: "merged" });
    if (!BEFORE_BUILD.has(dup.state) || dup.worktreePath || dup.branch) throw new MergeError(`card ${dupId} has reached Build (a workspace or a PR may exist): it cannot be merged`);
    const scoring = (await this.policyFor(kept.repoPath)).factory.scoring;
    // The kept card is read again under its row lock and written in the same transaction: two duplicates merging into it at once each add their own
    // source, follower and demand to what the other left, never to the row both read before either wrote.
    await this.store.withTaskLock(keptId, async (locked, tx) => {
      if (TERMINAL.has(locked.state)) throw new MergeError(`card ${keptId} has ended: nothing to merge into`);
      if ((cardOf(locked).merged ?? []).some((m) => m.id === dupId)) return;
      const mergedCard = mergeFields(cardOf(locked), cardOf(dup), dupId);
      await tx.updateTask(keptId, { card: mergedCard, record: withDemand(locked.record ?? null, mergedCard.demand ?? 1, scoring) });
    });
    await this.log(keptId, "card.merged", { from: dupId });
    await this.log(dupId, "card.merged", { into: keptId });
    const dupView = { repoPath: dup.repoPath, sources: cardOf(dup).sources };
    const seen = canSeeKept(dupView, { repoPath: kept.repoPath, sources: cardOf(kept).sources });
    await this.log(dupId, "task.reply", { body: mergedNotice(seen ? keptId : null, seen && this.boardUrl ? `${this.boardUrl}/tasks/${keptId}` : null), secret: false, by: "machine", kind: "merged" });
    if (by === "person") await this.dedupTruth(dup, keptId, "same", "merge_confirmed");
    return this.closeAsMerged(dupId, keptId, decision);
  }

  /** Undoes a merge: the kept card gives back the source, the followers and the demand, and the duplicate becomes a new card. */
  async unmerge(dupId: string): Promise<TaskRow> {
    const dup = await this.get(dupId);
    const events = await this.events(dupId);
    const merged = events.findLast((e) => e.kind === "card.merged" && typeof e.payload.into === "string");
    const undone = events.findLast((e) => e.kind === "card.unmerged");
    if (!merged || (undone && Number(undone.id) > Number(merged.id))) throw new MergeError(`card ${dupId} is not a merged duplicate`);
    const keptId = String(merged.payload.into);
    const kept = await this.store.getTask(keptId);
    const card = cardOf(dup);
    if (kept) {
      const scoring = (await this.policyFor(kept.repoPath)).factory.scoring;
      await this.store.withTaskLock(keptId, async (locked, tx) => {
        const back = unmergeFields(cardOf(locked), dupId);
        await tx.updateTask(keptId, { card: back, record: withDemand(locked.record ?? null, back.demand ?? 1, scoring) });
      });
    }
    if (merged.payload.backlog === true) await this.dedupDeps?.backlog?.unbump(keptId).catch(() => undefined);
    const restored = await this.createTask({
      title: dup.title,
      description: dup.description,
      criteria: dup.criteria,
      repoPath: dup.repoPath,
      source: dup.source,
      sources: card.sources,
      ...(card.reporter ? { reporter: card.reporter } : {}),
      ...(card.hints ? { hints: card.hints } : {}),
      attachments: card.attachments,
      ...(card.project ? { project: card.project } : {}),
      owners: card.owners,
      followers: card.followers,
      links: card.links,
    });
    // The person said these are not the same: the new card carries that, is linked to the card it was taken from, and is not checked again.
    const decided = { at: new Date().toISOString(), recordId: null, candidates: [], answer: null, outcome: "none" as const, chosen: "neither" as const };
    await this.store.updateTask(restored.id, { card: { ...cardOf(restored), dedup: decided, ...(kept ? { related: [keptId] } : {}) } });
    if (kept) {
      const theirs = cardOf(await this.get(keptId));
      await this.store.updateTask(keptId, { card: { ...theirs, related: [...new Set([...(theirs.related ?? []), restored.id])].slice(0, 20) } });
      await this.log(keptId, "card.unmerged", { restored: restored.id, from: dupId });
    }
    await this.log(dupId, "card.unmerged", { restored: restored.id });
    await this.dedupTruth(dup, keptId, "different", "merge_undone");
    return this.get(restored.id);
  }

  /** Adds a report of the same card (a merged duplicate) after its sources. The first source never changes. */
  async addSource(id: string, source: TaskSource | CardSource): Promise<TaskRow> {
    const task = await this.get(id);
    const card = cardOf(task);
    await this.store.updateTask(id, { card: { ...card, sources: appendSource(card.sources, source) } });
    return this.get(id);
  }

  /**
   * A Slack thread about this card: its permalink goes into `links` (key `slack:<team>:<channel>:<root ts>`; with no team on a row from before several workspaces) and its author into `followers`. It is never added to
   * `sources`: that would change who can see the card and where it posts. Answers the card's priority when its record has one. Logs ids only.
   */
  async attachThread(id: string, thread: { workspace?: string; channel: string; ts: string; permalink: string; authorId: string }): Promise<{ priority: "P0" | "P1" | "P2" | "P3" | null }> {
    const task = await this.get(id);
    const card = cardOf(task);
    const key = `slack:${thread.workspace ? `${thread.workspace}:` : ""}${thread.channel}:${thread.ts}`;
    const links = key in card.links || Object.keys(card.links).length >= MAX_LINKS ? card.links : { ...card.links, [key]: thread.permalink.slice(0, 2000) };
    const author = thread.authorId.replace(/[^\p{L}\p{N}@/._-]/gu, "").slice(0, 120);
    const followers = !author || card.followers.includes(author) || card.followers.length >= MAX_FOLLOWERS ? card.followers : [...card.followers, author];
    await this.store.updateTask(id, { card: { ...card, links, followers } });
    await this.log(id, "conversation.attached", { ...(thread.workspace ? { workspace: thread.workspace } : {}), channel: thread.channel, ts: thread.ts });
    const priority = (task.record as { urgencyDetail?: { priority?: string } } | null)?.urgencyDetail?.priority;
    return { priority: priority === "P0" || priority === "P1" || priority === "P2" || priority === "P3" ? priority : null };
  }

  /** The address of the card's PR, as soon as a stage that opened or watched it finished (where the board and Jira sync read it): the latest finish that names one. Only a web address; null otherwise. */
  async prLinkOf(id: string): Promise<string | null> {
    for (const e of (await this.events(id)).filter((x) => x.kind === "stage.finished").reverse()) {
      const url = (e.payload.detail as { prUrl?: unknown } | undefined)?.prUrl;
      if (typeof url === "string" && /^https:\/\/[^\s]+$/.test(url)) return url;
    }
    return null;
  }

  /** The latest task linked to a Jira issue, by its link or its intake source, if any; on `site` alone when it is given. */
  findByJiraKey(key: string, site: string | null = null): Promise<TaskRow | null> {
    return this.store.findTaskByJiraKey(key, site);
  }

  /** Replaces the task's Jira link (null unlinks). The caller logs why. A link that differs only in when it was read is not written: the row keeps its place in the sequence. */
  async setJira(id: string, jira: JiraLink | null): Promise<TaskRow> {
    const task = await this.get(id);
    if (sameLink(task.jira, jira)) return task;
    await this.store.updateTask(id, { jira });
    return this.get(id);
  }

  /** `:setup <repo>`: a setup-only task for the checkout, started at once. Its one gate is the
   *  proposed settings (as luna.yaml text); approving saves them as the repository's and closes the task. No file is written. */
  async setupRepo(repoPath: string): Promise<TaskRow> {
    const task = await this.createTask({
      title: `Set up ${basename(repoPath)}`,
      description: `Repository: ${basename(repoPath)}.`,
      repoPath,
      route: "setup",
    });
    return this.dispatch(task.id, { type: "start", setup: true });
  }

  /** A config proposal for `repoPath`: a card on the `config` route, made already at the setup gate with the new luna.yaml, the one it replaces
   *  and the changes. No stage runs. Approving writes the file (as the setup gate does) and closes the card; rejecting archives it, and the
   *  changes stay on it for `declinedConfigChanges`. A repo has one open proposal: a second replaces what the first asked. A file that would
   *  not load throws, and nothing is made. */
  async proposeConfig(repoPath: string, changes: ConfigChange[]): Promise<TaskRow> {
    // One at a time per repo: the open-card check reads and then creates, so two calls at once would make two cards.
    const before = this.proposing.get(repoPath) ?? Promise.resolve();
    const run = before.then(() => this.proposeConfigNow(repoPath, changes));
    const tail = run.then(
      () => undefined,
      () => undefined,
    );
    this.proposing.set(repoPath, tail);
    try {
      return await run;
    } finally {
      if (this.proposing.get(repoPath) === tail) this.proposing.delete(repoPath);
    }
  }

  private readonly proposing = new Map<string, Promise<void>>();

  private async proposeConfigNow(repoPath: string, changes: ConfigChange[]): Promise<TaskRow> {
    const previous = await this.currentConfigText(repoPath);
    const config = renderProposal(previous, changes);
    const requested = { config, previous, changes };
    const title = `Config proposal: ${changes.length} ${changes.length === 1 ? "change" : "changes"}`;
    const open = (await this.store.listTasks()).find((t) => t.route === "config" && t.state === "awaiting_setup" && t.repoPath === repoPath);
    if (open) {
      await this.store.withTaskLock(open.id, async (task, tx) => {
        const gate = await tx.findOpenApproval(task.id);
        if (task.state !== "awaiting_setup" || !gate) throw new TaskMovedError(task.id, task.state, ["awaiting_setup"]);
        await tx.updateApprovalRequested(gate, requested);
        await tx.updateTask(task.id, { title });
      });
      await this.log(open.id, "config.proposal_replaced", { changes: changes.length });
      return this.get(open.id);
    }
    const task = await this.createTask({ title, description: `Change the engines and efforts in the settings of ${repoPath}: ${changes.map((c) => c.pack).join(", ")}.`, repoPath, route: "config" });
    return this.dispatch(task.id, { type: "needs_context" }, { detail: requested });
  }

  /** The changes a person rejected for this repo in the 30 days before `now`, one entry per field, for the proposal rule to leave out. */
  async declinedConfigChanges(repoPath: string, now: Date): Promise<Array<{ pack: PackId; field: "engine" | "effort"; to: string; at: string }>> {
    const since = now.getTime() - DECLINE_DAYS * DAY_MS;
    const out: Array<{ pack: PackId; field: "engine" | "effort"; to: string; at: string }> = [];
    for (const task of await this.store.listTasks()) {
      if (task.route !== "config" || task.state !== "archived" || task.repoPath !== repoPath) continue;
      const gate = (await this.approvals(task.id)).find((a) => a.decision === "rejected" && a.decidedAt !== null);
      if (!gate?.decidedAt || gate.decidedAt.getTime() < since || gate.decidedAt.getTime() > now.getTime()) continue;
      const changes = Array.isArray(gate.requested.changes) ? (gate.requested.changes as ConfigChange[]) : [];
      const at = gate.decidedAt.toISOString();
      for (const change of changes) {
        if (change.engine) out.push({ pack: change.pack, field: "engine", to: change.engine.to, at });
        if (change.effort) out.push({ pack: change.pack, field: "effort", to: change.effort.to, at });
      }
    }
    return out;
  }

  /** The engines and efforts the repo's settings set today, for the proposal rule. */
  async configChoices(repoPath: string): Promise<ProposalInput["current"]> {
    return choicesOf(await this.currentConfigText(repoPath));
  }

  /** The repo's settings as luna.yaml text, from the database; an empty string when it has none. */
  private async currentConfigText(repoPath: string): Promise<string> {
    // A repo whose policy is only in a PIPELINE.md: a new config would override it, so a proposal over it is refused, as before.
    if (await this.settings.legacyOnly(repoPath)) throw new PolicyParseError(`${repoPath} sets its policy in PIPELINE.md and has no luna.yaml: a new config would override PIPELINE.md. Move its keys to its settings first`);
    const { row } = await this.settings.forCheckout(repoPath);
    if (row) return renderLunaConfig(row.values as LunaConfig);
    // A luna.yaml that did not load was not imported: a proposal over it is refused, as before.
    const problem = await this.settings.importProblem(repoPath);
    if (problem) throw new PolicyParseError(problem);
    return "";
  }

  /** Stage slots: how many tasks may drive a stage at once, how many do right now, whether the
   *  machine is draining (finishing what runs, claiming nothing new), and which credentials'
   *  usage windows hold their queued work, until when. */
  get slots(): Required<Slots> {
    const latched = this.openLatches().map(([owner, until]) => ({ owner, until: new Date(until).toISOString() }));
    return { max: this.maxConcurrentTasks, active: this.active(), draining: this.draining, latched };
  }

  /** Loops holding a slot: every stage loop but the ones polling ci_watch. */
  private active(): number {
    return this.loops.size - this.offPool.size;
  }

  /** True when `stage` already has its cap's worth of loops driving it (`id` itself not counted). */
  private stageAtCap(stage: TaskState, id: string): boolean {
    const cap = this.maxPerStage[stage];
    if (cap === undefined) return false;
    let held = 0;
    for (const [other, s] of this.stages) if (other !== id && s === stage && this.loops.has(other)) held++;
    return held >= cap;
  }

  /** "Stop picking up work, I'm leaving": running stages finish, queued tasks wait. */
  drain(): Required<Slots> {
    this.draining = true;
    return this.slots;
  }

  /** Back to normal: the queue is picked up again at once. */
  resumeClaims(): Required<Slots> {
    this.draining = false;
    void this.fillSlots().catch((error: unknown) => console.error("could not fill slots after resume", error));
    return this.slots;
  }

  /** The machine-wide cap per repository, the task and day ceilings and the ship watch's interval, as settings/machine says them now (RFC 0015, B9): read
   *  at the next claim, the next spend check and the next look, with no restart. */
  setLimits(limits: { maxPerRepo: number | null; taskUsd: number | null; dailyUsd: number | null; shipProbeMs?: number | null }): void {
    this.maxPerRepo = limits.maxPerRepo;
    this.budget.taskUsd = limits.taskUsd;
    this.budget.dailyUsd = limits.dailyUsd;
    if (limits.shipProbeMs !== undefined && this.shipGateProbe) this.shipProbeMs = limits.shipProbeMs;
    void this.fillSlots().catch((error: unknown) => console.error("could not fill slots after a change of limits", error));
  }

  /** The other repositories of a card's Jira project, for a card triage finds out of scope (`rerouteOutOfScope`). */
  setReroute(reroute: { candidates(task: TaskRow): Promise<RerouteCandidate[]> }): void {
    this.reroute = reroute;
  }

  /** Resizes the pool at run time; a bigger one fills from the queue at once, a smaller one
   *  lets running stages finish and claims nothing until the count fits. */
  setSlots(max: number): Required<Slots> {
    if (!Number.isInteger(max) || max < 1) throw new Error(`slots must be at least 1, got ${max}`);
    this.maxConcurrentTasks = max;
    void this.fillSlots().catch((error: unknown) => console.error("could not fill slots after resize", error));
    return this.slots;
  }

  activeCount(): number {
    return this.active();
  }

  list(): Promise<TaskRow[]> {
    return this.store.listTasks();
  }

  /** Spend and worked time per task for every task that has a run, in one query. */
  usageByTask(): Promise<Map<string, TaskUsage>> {
    return this.store.usageByTask();
  }

  /** What one task has spent, and how long its runs took. */
  /** Each task's `lastRun`, `gate`, plan fields, references (project, labels, counts) and card facts (criteria met, Build phase, Evidence Pack), for its snapshot: a fixed number of queries for a whole list. */
  async glances(ids: readonly string[]): Promise<Map<string, TaskGlance>> {
    const [{ runs, gates, queued }, plans, refs, cards] = await Promise.all([this.store.glanceRows(ids), this.store.planRows(ids), this.store.refRows(ids), this.store.cardRows(ids)]);
    const by = <T extends { taskId: string }>(rows: T[]) => {
      const grouped = new Map<string, T[]>();
      for (const row of rows) (grouped.get(row.taskId) ?? grouped.set(row.taskId, []).get(row.taskId)!).push(row);
      return grouped;
    };
    const [approvals, slices, rated] = [by(cards.approvals), by(cards.slices), by(cards.rated)];
    const watched = new Map(cards.watches.map((watch) => [watch.taskId, watch.checks]));
    const activities = new Map(cards.activities.map((row) => [row.taskId, row]));
    const waits = new Map(cards.shipWaits.map((row) => [row.taskId, row]));
    const running = new Map(cards.running.map((row) => [row.taskId, row.startedAt]));
    const built = new Set(cards.built);
    const known = new Map(cards.tasks.map((task) => [task.id, task]));
    const out = new Map<string, TaskGlance>(
      ids.map((id) => {
        const task = known.get(id);
        const card: TaskCardFacts = task
          ? cardFactsOf({
              taskId: id,
              criteria: task.criteria,
              approvals: approvals.get(id) ?? [],
              verdicts: cards.verdicts.find((v) => v.taskId === id)?.cases ?? null,
              built: built.has(id),
              slices: slices.get(id) ?? [],
              pack: task.sha !== null && task.media !== null ? { sha: task.sha, media: task.media, files: task.files } : null,
              checks: watched.get(id) ?? null,
              rated: new Set((rated.get(id) ?? []).map((row) => row.sha)),
              activity: activities.get(id) ?? null,
              running: running.get(id) ?? null,
              building: task.state === "implementing",
              shipping: task.state === "awaiting_ship",
              shipWait: waits.get(id) ?? null,
            })
          : { criteriaDone: 0, criteriaTotal: 0, buildPhase: null, activity: null, shipWait: null, runningSince: null, evidenceSummary: null, evidenceThumbs: [], failedCheck: null };
        return [id, { lastRun: null, gate: null, hold: null, plan: plans.get(id) ?? NO_PLAN, refs: refs.get(id) ?? NO_REFS, card }];
      }),
    );
    for (const run of runs) {
      out.get(run.taskId)!.lastRun = { stage: run.stage, engine: run.engine, outcome: run.outcome ?? run.status, summary: runSummary(run.finished), at: run.endedAt.toISOString() };
    }
    for (const gate of gates) out.get(gate.taskId)!.gate = { id: gate.id, state: gate.kind, requested: gate.requested };
    for (const [id, hold] of await this.holds(gates, queued, plans)) out.get(id)!.hold = hold;
    return out;
  }

  /** Why each of these tasks is paused for money: its own ceiling (it waits at the gate that says so), or a wider one (it waits in the queue). */
  private async holds(gates: Awaited<ReturnType<TaskStore["glanceRows"]>>["gates"], queued: Array<{ id: string; repoPath: string | null }>, plans: ReadonlyMap<string, PlanFields>): Promise<Map<string, TaskHold>> {
    const holds = new Map<string, TaskHold>();
    for (const gate of gates) {
      // `taskCeiling` types the gate a ticket's own ceiling opened (RFC 0014). A ceiling set since does not open it: the ticket is held until a person approves.
      const ceiling = gate.kind === "escalated" ? objectOf(gate.requested.taskCeiling) : undefined;
      const { spentUsd, ceilingUsd: limitUsd } = ceiling ?? {};
      if (typeof spentUsd === "number" && typeof limitUsd === "number") holds.set(gate.taskId, { kind: "budget", scope: "ticket", spentUsd, limitUsd });
    }
    if (queued.length === 0) return holds;
    const day = await this.dayLimitUsd();
    const spentToday = day === null ? 0 : await this.spentTodayUsd();
    const over = new Map<string, { limitUsd: number; spentUsd: number } | null>();
    const once = async (key: string, read: () => Promise<{ limitUsd: number; spentUsd: number } | null>) => {
      if (!over.has(key)) {
        const budget = await read();
        over.set(key, budget && budget.spentUsd >= budget.limitUsd ? budget : null);
      }
      return over.get(key)!;
    };
    for (const { id, repoPath } of queued) {
      const projectId = plans.get(id)?.projectId ?? null;
      const project = projectId && this.budgets ? await once(`project:${projectId}`, () => this.projectBudget(projectId)) : null;
      const repo = repoPath ? await once(`repo:${repoPath}`, () => this.repoBudget(repoPath)) : null;
      if (project) holds.set(id, { kind: "budget", scope: "project", ...project });
      else if (repo) holds.set(id, { kind: "budget", scope: "repo", ...repo });
      else if (day !== null && spentToday >= day) holds.set(id, { kind: "budget", scope: "day", spentUsd: spentToday, limitUsd: day });
    }
    return holds;
  }

  /** A repository's ceiling (luna.yaml's) and what it spent this month; null when it has none. */
  async repoBudget(repoPath: string): Promise<{ limitUsd: number; spentUsd: number } | null> {
    const { monthlyBudgetUsd } = await this.policies.for(repoPath);
    return monthlyBudgetUsd === null ? null : { limitUsd: monthlyBudgetUsd, spentUsd: await this.repoSpentThisMonthUsd(repoPath) };
  }

  /** Where the task stands in the line for a slot; null when it is not waiting for one. */
  queuePosition(id: string): Promise<number | null> {
    return this.store.queuePosition(id);
  }

  async glance(id: string): Promise<TaskGlance> {
    return (await this.glances([id])).get(id)!;
  }

  taskUsage(id: string): Promise<TaskUsage> {
    return this.store.taskUsage(id);
  }

  /** A person says whether the card's Evidence Pack was useful. A card with no pack is refused. The answer is a file for the retro and a row with ids and enums only (no `stage.` prefix: no container can write that kind). */
  /** The finding ids the last Verify reported (its classified rows and findings). */
  private async reportedFindings(id: string): Promise<Map<string, string | null>> {
    const detail = (await this.latestStageFinish(id, "verifying"))?.detail;
    const found = new Map<string, string | null>();
    for (const row of Array.isArray(detail?.findings) ? (detail!.findings as Array<{ id?: unknown }>) : []) if (typeof row?.id === "string" && row.id) found.set(row.id, null);
    for (const row of Array.isArray(detail?.classified) ? (detail!.classified as Array<{ id?: unknown; recordId?: unknown }>) : []) if (typeof row?.id === "string" && row.id) found.set(row.id, typeof row.recordId === "string" ? row.recordId : null);
    return found;
  }

  /** A person dismisses a finding while the card waits at awaiting_ship: `finding.dismissed` carries the id only and the reason a person typed goes to the ground truth file (`safe()`, capped), never the stream; when Verify kept a classification record for it, the truth is "nit" (`ship_dismissed`). */
  async dismissFinding(id: string, findingId: string, reason?: string): Promise<void> {
    const task = await this.get(id);
    if (task.state !== "awaiting_ship") throw new TransitionError(task, { type: "approved" });
    const reported = await this.reportedFindings(id);
    if (!reported.has(findingId)) throw new FindingNotFoundError(findingId);
    await this.log(id, "finding.dismissed", { id: findingId });
    if (this.retroOutputs) await appendDismissedFinding(this.retroOutputs.stateDir, id, { id: findingId, reason });
    const recordId = reported.get(findingId);
    if (recordId) await this.truth?.learned({ pack: "finding_classify", recordId, label: { severity: { choice: "nit" } }, kind: "person", source: "ship_dismissed", taskId: id });
  }

  /**
   * A person waives one design finding at the design sign-off (RFC 0013): `not_a_difference` (the reviewer was wrong; a parity case expects no finding there) or `accepted` (real, and allowed).
   * The finding is marked waived on the open gate, `design.waived` carries the id and the kind only, the reason (`safe()`, capped) goes to the ground truth file when the repo keeps truth,
   * and the finding's `finding_classify` record is labelled `nit` when it has one. No tracker is written and nothing leaves the machine.
   */
  async waiveDesignFinding(id: string, findingId: string, input: { kind: "not_a_difference" | "accepted"; reason: string }): Promise<void> {
    const gone = (task: TaskRow) => new TransitionError(task, { type: "approved" });
    const first = await this.get(id);
    if (first.state !== "awaiting_design") throw gone(first);
    const waived = await this.store.withTaskLock(id, async (task, tx) => {
      const gate = task.state === "awaiting_design" ? await tx.findOpenApproval(id) : null;
      if (!gate || gate.kind !== "awaiting_design") throw gone(task);
      const design = objectOf(gate.requested.design);
      const findings = Array.isArray(design?.findings) ? design.findings : [];
      const at = findings.findIndex((f) => objectOf(f)?.id === findingId);
      if (!design || at < 0) throw new FindingNotFoundError(findingId);
      const finding = objectOf(findings[at])!;
      // Waived once is waived: a second answer changes nothing and leaves no row, truth file or label.
      if (objectOf(finding.resolution)?.status === "waived") return null;
      const next = findings.map((f, i) => (i === at ? { ...finding, resolution: { status: "waived", by: "person" } } : f));
      // The counts are of what is still open: a waiver moves one finding from its level to `waived`, in the counts of the part that raised it.
      const parity = objectOf(design.parity);
      const a11y = objectOf(design.a11y);
      const source = objectOf(finding.design)?.source ?? (finding.category === "accessibility" ? "a11y" : "parity");
      const part = source === "a11y" ? a11y : parity;
      const counts = objectOf(part?.counts);
      const level = severityOf(typeof finding.severity === "string" ? finding.severity : "");
      const moved = part && counts && typeof counts.waived === "number" && typeof counts[level] === "number" ? { ...counts, [level]: Math.max(0, (counts[level] as number) - 1), waived: counts.waived + 1 } : counts;
      await tx.updateApprovalRequested(gate, { ...gate.requested, design: { ...design, findings: next, ...(source === "a11y" && a11y ? { a11y: { ...a11y, ...(moved ? { counts: moved } : {}) } } : {}), ...(source !== "a11y" && parity ? { parity: { ...parity, ...(moved ? { counts: moved } : {}) } } : {}) } });
      const frames = Array.isArray(parity?.frames) ? parity.frames : [];
      const loc = objectOf(finding.design);
      const frame = frames.find((f) => objectOf(f)?.frame === loc?.frame && (loc?.viewport === undefined || objectOf(f)?.viewport === loc.viewport) && (loc?.state === undefined || objectOf(f)?.state === loc.state)) ?? frames.find((f) => objectOf(f)?.frame === loc?.frame) ?? null;
      const record = (Array.isArray(design.classified) ? design.classified : []).map(objectOf).find((c) => c?.id === findingId)?.recordId;
      return { task, gate, finding, frame, parityRunId: typeof parity?.runId === "string" ? parity.runId : null, recordId: typeof record === "string" ? record : null };
    });
    if (!waived) return;
    await this.log(id, "design.waived", { id: findingId, kind: input.kind, hash: waiverHash(waived.finding) });
    if (this.designTruth && (await this.truthKept(waived.task))) {
      try {
        const path = await this.designTruth(waived.task, `${truthName(id)}-${truthName(findingId)}.json`, { taskId: id, gate: waived.gate.id, finding: waived.finding, frame: waived.frame, kind: input.kind, reason: safe(input.reason).slice(0, 500), parityRunId: waived.parityRunId, at: new Date().toISOString() });
        await this.log(id, "ground_truth.written", { path });
      } catch (error) {
        await this.log(id, "ground_truth.failed", { error: error instanceof Error ? error.message : String(error) }).catch(() => {});
      }
    }
    if (waived.recordId) await this.truth?.learned({ pack: "finding_classify", recordId: waived.recordId, label: { severity: { choice: "nit" } }, kind: "person", source: "design_waived", taskId: id });
  }

  /** What a person answered at the design sign-off, kept as ground truth beside the waivers: the decision, the note, what stayed open, what was waived, what was not compared. */
  private async keepDesignSignoff(task: TaskRow, gate: ApprovalRow, decision: string, note: string | undefined): Promise<void> {
    if (!this.designTruth || !(await this.truthKept(task))) return;
    try {
      const design = objectOf((await this.approvals(task.id)).find((a) => a.id === gate.id)?.requested.design) ?? objectOf(gate.requested.design);
      const rows = (Array.isArray(design?.findings) ? design.findings : []).map(objectOf);
      const idOf = (f: Record<string, unknown> | undefined) => String(f?.id ?? "");
      const isWaived = (f: Record<string, unknown> | undefined) => objectOf(f?.resolution)?.status === "waived";
      const parity = objectOf(design?.parity);
      const frames = (Array.isArray(parity?.frames) ? parity.frames : []).map(objectOf);
      const path = await this.designTruth(task, `${truthName(task.id)}-${truthName(gate.id)}.json`, {
        taskId: task.id,
        gate: gate.id,
        decision,
        note: note ? safe(note).slice(0, 500) : null,
        kept: rows.filter((f) => !isWaived(f)).map(idOf),
        waived: rows.filter(isWaived).map(idOf),
        notCompared: frames.filter((f) => f?.status === "not_compared").map((f) => `${String(f?.frame)} ${String(f?.viewport)}-${String(f?.state)}`),
        confidence: typeof parity?.confidence === "number" ? parity.confidence : null,
        bar: typeof parity?.bar === "number" ? parity.bar : null,
        parityRunId: typeof parity?.runId === "string" ? parity.runId : null,
        at: new Date().toISOString(),
      });
      await this.log(task.id, "ground_truth.written", { path });
    } catch (error) {
      await this.log(task.id, "ground_truth.failed", { error: error instanceof Error ? error.message : String(error) }).catch(() => {});
    }
  }

  /** A person adds a finding Verify missed: the row holds the severity only; the text goes to the ground truth file. */
  async addFinding(id: string, finding: { title: string; severity: "blocker" | "should_fix" | "nit"; path?: string | undefined; line?: number | undefined }): Promise<void> {
    const task = await this.get(id);
    if (task.state !== "awaiting_ship") throw new TransitionError(task, { type: "approved" });
    if (this.retroOutputs && (await this.truthKept(task))) await appendAddedFinding(this.retroOutputs.stateDir, id, finding);
    await this.log(id, "finding.added", { severity: finding.severity });
  }

  async evidenceFeedback(id: string, feedback: { useful: boolean; note?: string | undefined }): Promise<void> {
    const task = await this.get(id);
    if (!task.evidence) throw new NoEvidenceError(id);
    if (await this.truthKept(task)) await this.evidenceFeedbackWriter?.(task, task.evidence, feedback, new Date());
    await this.log(id, "evidence.feedback", { useful: feedback.useful, format: task.evidence.format, sha: task.evidence.commitSha.slice(0, 7) });
  }

  async get(id: string): Promise<TaskRow> {
    const task = await this.store.getTask(id);
    if (!task) throw new TaskNotFoundError(id);
    return task;
  }

  /** Logs a fact about a task from outside the engine (e.g. the thread it is reported in). */
  record(taskId: string, kind: string, payload: Record<string, unknown>): Promise<void> {
    return this.log(taskId, kind, payload);
  }

  /** A passed review's links, as the review stage found them: kept on the review's own card (`card.reviewLinks`), and each linked card logs
   *  `card.pr_reviewed` with the PR's address and number and the review's id, so its activity shows it. A card that cannot be written to is skipped. */
  async recordReview(taskId: string, links: ReviewLinks, pr: { url: string; number: number; repo: string }): Promise<void> {
    const task = await this.get(taskId);
    await this.store.updateTask(taskId, { card: { ...cardOf(task), reviewLinks: links } });
    for (const linked of links.cards) {
      await this.log(linked.id, "card.pr_reviewed", { prUrl: pr.url, number: pr.number, taskId }).catch((error: unknown) => console.warn(`review: could not log the review on card ${linked.id}`, error));
    }
  }

  /** The task created from this external issue (or, with `github_pr`, the latest from this PR), if any. */
  findBySource(repo: string, number: number, kind: "github" | "github_pr" = "github"): Promise<TaskRow | null> {
    return this.store.findTaskBySource(repo, number, kind);
  }

  /** Every task of this PR that has not ended, newest first: a PR may hold a watching card of one route and a running task of another. */
  findOpenBySource(repo: string, number: number, kind: "github" | "github_pr" = "github_pr"): Promise<TaskRow[]> {
    return this.store.findOpenTasksBySource(repo, number, kind);
  }

  /** The cards waiting at `pr_watch` for their PR to be merged or closed. */
  async watching(): Promise<TaskRow[]> {
    return this.store.findStuckTasks(new Set<TaskState>(["pr_watch"]));
  }

  /** The PR watch's word about a card at `pr_watch`: merged or closed ends it; `responded` (with the key of what it saw) loops it back to its route's first stage. */
  async prWatch(id: string, what: "merged" | "closed" | "responded", key?: string): Promise<TaskRow> {
    return this.dispatch(id, { type: "pr_watch", what, ...(key ? { key } : {}) }, { onlyFrom: new Set<TaskState>(["pr_watch"]) });
  }

  /** A person's key on a PR whose card of that route is watching it: the card loops back at once, with no quiet window. */
  rewatch(id: string): Promise<TaskRow> {
    return this.prWatch(id, "responded");
  }

  /**
   * A person's word on a watching card itself (the board's `r` on a card in Ship): it works on the PR's head as it is now, then runs its
   * route's first stage again at once. A card that is not watching refuses; a head that cannot be moved (commits never pushed) fails and the
   * card keeps watching.
   */
  async rewatchNow(id: string): Promise<TaskRow> {
    const task = await this.get(id);
    if (task.state === "in_session") throw new TransitionError(task, { type: "pr_watch", what: "responded" });
    if (task.state !== "pr_watch") throw new NotWatchingError(id, task.state);
    if (task.repoPath && task.worktreePath && task.source?.kind === "github_pr") await this.syncPrHead(task.repoPath, task.source.headRef, task.worktreePath);
    return this.rewatch(id);
  }

  /**
   * A card archived because its PR closed, whose PR GitHub says is open after all (a reply that was not GitHub's once read as closed): its workspace is
   * made again at the PR's head and it watches the PR again: a feature card at its ship watch (its cursor kept, so nothing is read twice), a PR card at
   * `pr_watch`. Anything else refuses, and a PR that is closed or merged stays archived.
   */
  async restore(id: string): Promise<TaskRow> {
    const task = await this.get(id);
    if (task.state !== "archived" || task.archiveReason !== "pr_closed") throw new NotRestorableError(id, `it is ${task.state}${task.archiveReason ? ` (${task.archiveReason})` : ""}, not archived because its PR closed`);
    if (!this.restoreCard || !task.repoPath || !task.branch) throw new NotRestorableError(id, "this machine cannot make its workspace again");
    const source = task.source?.kind === "github_pr" ? task.source : null;
    const number = source ? source.number : (await this.latestStageFinish(id, "delivering"))?.detail?.prNumber;
    if (typeof number !== "number") throw new NotRestorableError(id, "it has no PR on record");
    const open = await this.restoreCard.prOpen(source ? { slugOf: source.repo, number } : { repoPath: task.repoPath, number });
    if (!open) throw new NotRestorableError(id, `GitHub does not say PR #${number} is open`);
    const workspace = await this.restoreCard.seed(task);
    await this.store.updateTask(id, { worktreePath: workspace.path });
    await this.log(id, "task.restored", { pr: number, worktree: workspace.path });
    return this.dispatch(id, { type: "restore" });
  }

  /** Edits the ticket's text. Stages started after this see the new text. The source never
   *  changes (the same one again is no change), and the checkout only until a worktree or branch
   *  was made from it. */
  async update(
    id: string,
    patch: { title?: string; description?: string; criteria?: string[]; repoPath?: string | null;
      repo?: string | null;
      source?: TaskSource | null;
    },
    /** The sequence number the edit was made on: a field it names that changed since is a `StaleSeqError`. */
    ifMatch: number | null = null,
  ): Promise<TaskRow> {
    // Both names of the repository move together, where the machine knows the other one.
    const placed = patch.repoPath !== undefined || patch.repo !== undefined ? await this.placed({ title: "", repoPath: patch.repoPath ?? null, repo: patch.repo ?? null }) : null;
    const fields = await this.store.withTaskLock(id, async (task, tx) => {
      requireFresh(task, Object.entries(patch).filter(([, value]) => value !== undefined).map(([field]) => field), ifMatch);
      const { source, ...given } = patch;
      const rest = { ...given, ...(placed ? { repoPath: placed.repoPath ?? null } : {}), ...(placed && placed.repo !== (task.repo ?? null) ? { repo: placed.repo ?? null } : {}) };
      if (source !== undefined && !sameSource(source, task.source)) throw new SourceImmutableError(id);
      const moved = rest.repoPath !== undefined && rest.repoPath !== task.repoPath;
      if ((moved || (patch.repo !== undefined && patch.repo !== (task.repo ?? null))) && (task.worktreePath || task.branch)) throw new RepoPathLockedError(id, task.branch);
      const changes = Object.fromEntries(Object.entries(rest).filter(([, value]) => value !== undefined));
      if (Object.keys(changes).length > 0) await tx.updateTask(id, changes);
      return Object.keys(changes);
    });
    if (fields.length > 0) await this.log(id, "task.edited", { fields });
    const after = await this.get(id);
    const resolved = after.card?.resolved;
    if (resolved && patch.repoPath !== undefined) {
      const corrections = correctionsOf(resolved, { repoPath: after.repoPath, project: resolved.project });
      if (corrections.length > 0) await this.log(id, "context.corrected", { corrections });
    }
    return after;
  }

  /** A session is about to write part of the ticket: before the edit, so no clock answers between the two. An open gate that the machine would answer says
   *  at once that it will not. */
  async noteSessionEdit(id: string, fields: readonly string[], sessionId: string | null = null): Promise<void> {
    const recorded = await this.store.withTaskLock(id, async (task, tx) => {
      if (sessionId !== null && task.state === "in_session" && task.session?.sessionId !== sessionId) throw new Refusal(409, "session_mismatch", "this session does not hold the ticket");
      // A moment of its own per write, so a person's edit that began before it does not take it for its own.
      const at = `${new Date().toISOString()} ${randomUUID()}`;
      await tx.updateTask(id, { editedBySession: { ...task.editedBySession, ...Object.fromEntries(fields.map((field) => [field, at])) } });
      const open = await tx.findOpenApproval(id);
      if (open?.kind === "escalated" && open.requested.auto) await tx.updateApprovalRequested(open, { ...open.requested, auto: null, autoOff: "a session edited this ticket: only a person answers its stops" });
      return tx.recordEvent({ taskId: id, kind: "session.edited", payload: { fields: [...fields], ...(sessionId ? { sessionId } : {}) }, stageRunId: null });
    });
    this.onEvent(recorded);
  }

  /** A person edited these fields: they are theirs again, unless a session wrote one since they began (`seen`). */
  async notePersonEdit(id: string, fields: readonly string[], seen: Record<string, string>): Promise<void> {
    await this.store.withTaskLock(id, async (task, tx) => {
      const kept = Object.fromEntries(Object.entries(task.editedBySession ?? {}).filter(([field, at]) => !fields.includes(field) || seen[field] !== at));
      await tx.updateTask(id, { editedBySession: Object.keys(kept).length > 0 ? kept : null });
    });
  }

  /** Edits triage's plan while it awaits your approval, or at the test check (the plan is
   *  approved then, but nothing is built yet, so the latest plan approval still moves). Only the
   *  fields given change; the rest (including slices) stay as triage wrote them. Each edit is
   *  kept as a revision on the approval and logged as `plan.edited`. */
  async editPlan(id: string, patch: EditPlanInput): Promise<TaskRow> {
    const taskRepo = (await this.get(id)).repoPath;
    const planPolicy = (await this.policyFor(taskRepo)).factory.plan;
    const approvers = planPolicy.approvers;
    const { fields, gate } = await this.store.withTaskLock(id, async (task, tx) => {
      const open = await tx.findOpenApproval(id);
      let plan: ApprovalRow | undefined;
      if (open?.kind === "awaiting_approval") plan = open;
      else if (open?.kind === "awaiting_test_check") {
        plan = (await tx.listApprovals(id)).findLast((a) => a.kind === "awaiting_approval" && a.decision === "approved");
      }
      if (!open || !plan || isSplitOutcome(plan.requested.outcome)) throw new NoPlanToEditError(id);
      // What Build may touch is not edited once two names (or one) approved it: only the text beside it moves.
      if (plan.decision === "approved" && (patch.steps !== undefined || patch.risk !== undefined || patch.map !== undefined || patch.rollback !== undefined)) throw new PlanApprovedError(id);
      const requested = plan.requested;
      const before: Record<string, unknown> = {};
      const after: Record<string, unknown> = {};
      const change = (field: string, value: unknown) => {
        if (JSON.stringify(value) === JSON.stringify(requested[field])) return false;
        if (requested[field] !== undefined) before[field] = requested[field];
        after[field] = value;
        return true;
      };
      for (const field of ["brief", "criteria", "assumptions", "rollback"] as const) if (patch[field] !== undefined) change(field, patch[field]);
      // Steps: the slices Build, the designer and the scope check read follow them.
      const stepped = patch.steps ? stepsOfAnswer(patch.steps) : null;
      if (stepped) change("slices", stepped.slices);
      // The risk: the machine's level is a floor. A higher level applies at once; a lower one is kept with its reason and shown.
      const overrides: Record<string, unknown> = { ...(objectOf(requested.overrides) ?? {}) };
      if (patch.risk) {
        const current = (objectOf(requested.risk) ?? { level: "low" }) as PlanRisk & { machine?: Risk };
        const applied = applyRiskOverride(current, patch.risk);
        const moved = change("risk", applied.risk);
        if (moved || JSON.stringify(overrides.risk) !== JSON.stringify(applied.override)) overrides.risk = applied.override;
      }
      // Steps that touch the control plane (CI, ownership, luna.yaml, a lockfile) make the plan high risk, as at the plan stage: the machine's floor rises
      // with them, so the approvers rule and Ship read the high level and a person's lower override is shown, not applied.
      let riskRaised: string | undefined;
      const control = stepped ? controlPlaneFiles(stepped.steps.flatMap((step) => [...(step.files ?? []), ...(step.touchpoints ?? [])])) : [];
      if (control.length > 0) {
        const now = (after.risk as (PlanRisk & { machine?: Risk }) | undefined) ?? (objectOf(requested.risk) ?? { level: "low" }) as PlanRisk & { machine?: Risk };
        if (now.level !== "high" || now.machine !== "high") {
          change("risk", { ...now, level: "high", machine: "high" });
          if (overrides.risk !== undefined) overrides.risk = { ...(objectOf(overrides.risk) ?? {}), applied: false };
          riskRaised = `a step touches a control-plane file: ${control.slice(0, 5).join(", ")}`;
        }
      }
      if (patch.map) {
        const { reason, ...fixes } = patch.map;
        const current = (objectOf(requested.map) ?? { components: [], files: [], entry_points: [], owners: [], confidence: 0 }) as Record<string, unknown>;
        if (change("map", { ...current, ...fixes })) overrides.map = { reason };
      }
      const fields = Object.keys(after);
      if (fields.length > 0) {
        const revisions = Array.isArray(requested.revisions) ? requested.revisions : [];
        // The v2.2 Plan follows the edit and its version rises (a gate from before the Plan has none).
        const revised = revisePlan(requested.plan, after, stepped?.steps);
        // A new list of criteria is new ids: coverage by id is recomputed against the scenarios the designer left, and what is open is stored and flagged.
        const covered = Array.isArray(after.criteria) ? revisedCoverage(revised?.acceptance_criteria ?? criteriaOf(after.criteria.map(String)), requested.cases, objectOf(requested.coverageReport), planPolicy.coverage_score_min) : null;
        const flaggedNow = Array.isArray(requested.flagged) ? requested.flagged.map(String) : [];
        const flagged = covered ? [...flaggedNow.filter((f) => f !== "coverage"), ...(covered.open.length > 0 || covered.report.score < covered.bar ? ["coverage"] : [])] : flaggedNow;
        const level = (after.risk as PlanRisk | undefined)?.level ?? (objectOf(requested.risk)?.level as Risk | undefined) ?? "low";
        const gateNow = { ...requested, ...after, plan: revised ?? requested.plan, slices: after.slices ?? requested.slices };
        const ownersNow: OwnersState = level === "high" ? await this.ruleOwnersOf(taskRepo, gateNow) : { state: "skipped" };
        // A changed plan is a new plan: whoever approved the old one has not approved this one.
        await tx.updateApprovalRequested(plan, {
          ...requested,
          ...after,
          ...(revised ? { plan: revised } : {}),
          ...(covered ? { coverageReport: covered.stored, flagged } : {}),
          ...(Object.keys(overrides).length > 0 ? { overrides } : {}),
          ...(riskRaised ? { riskRaised } : {}),
          ...("risk" in after || "map" in after || requested.approvalRule !== undefined ? { approvalRule: approvalRule(level === "high" || level === "medium" ? level : "low", approvers, ownersNow) } : {}),
          ...(level === "high" && ("risk" in after || "map" in after || "slices" in after || requested.ruleOwners !== undefined) ? { ruleOwners: ownersNow } : {}),
          ...(Array.isArray(requested.approvers) ? { approvers: [] } : {}),
          revisions: [...revisions, { at: new Date().toISOString(), before, after }],
        });
        // Approving the plan adopted its criteria onto the ticket; an edit after that follows them.
        if (plan.decision === "approved" && Array.isArray(after.criteria) && after.criteria.length > 0) {
          await tx.updateTask(id, { criteria: after.criteria.map(String) });
        }
      }
      return { fields, gate: open.kind };
    });
    if (fields.length > 0) await this.log(id, "plan.edited", { fields, gate });
    return this.get(id);
  }

  /** A person's correction of the Triage Record while the card waits at a gate. The record's version rises and the corrected fields are the
   *  person's (`decisionBy: person`, `editedFields`); each correction is ground truth for the `triage_signals` reading that said otherwise. */
  async editRecord(id: string, patch: { kind?: string; typeOfWork?: string; size?: string; riskPrelim?: string; priority?: string }): Promise<TaskRow> {
    const taskRepo = (await this.get(id)).repoPath;
    const approvers = (await this.policyFor(taskRepo)).factory.plan.approvers;
    const priorityBefore: { seen?: boolean; level?: string | null; subScores?: Record<string, unknown> | null } = {};
    const { record, classification, fields } = await this.store.withTaskLock(id, async (task, tx) => {
      if (!task.record) throw new RecordNotEditableError(id, "triage has not written one");
      if (task.state !== "awaiting_answers" && task.state !== "awaiting_approval") throw new RecordNotEditableError(id, `the card is ${task.state}: a record is corrected at triage's questions or at the plan gate`);
      const before = task.record;
      const next: Record<string, unknown> = { ...before };
      const changed: Array<NonNullable<TriageRecord["editedFields"]>[number]> = [];
      const set = (field: (typeof changed)[number], current: unknown, value: string | undefined, apply: () => void) => {
        if (value === undefined || value === current) return;
        apply();
        changed.push(field);
      };
      set("kind", before.kind, patch.kind, () => (next.kind = patch.kind));
      set("typeOfWork", before.typeOfWork, patch.typeOfWork, () => (next.typeOfWork = patch.typeOfWork));
      set("size", before.size, patch.size, () => (next.size = patch.size));
      set("riskPrelim", before.riskPrelim, patch.riskPrelim, () => {
        // The machine's own grade stays the floor: a person's lower value is kept and shown, but `risk` (what the plan's floor and the
        // approver and ship rules read) is the higher of the two; a higher value applies at once.
        const order = ["low", "medium", "high"];
        const floor = before.riskMachine ?? before.riskPrelim ?? "low";
        next.riskMachine = floor;
        next.riskPrelim = patch.riskPrelim;
        next.risk = order.indexOf(patch.riskPrelim!) >= order.indexOf(floor) ? patch.riskPrelim : floor;
      });
      set("priority", before.urgencyDetail?.priority, patch.priority, () => {
        Object.assign(priorityBefore, { seen: true, level: before.urgencyDetail?.priority ?? null, subScores: (before.urgencyDetail?.subScores as Record<string, unknown> | undefined) ?? null });
        next.urgency = patch.priority;
        next.urgencyDetail = { subScores: { who: 2, what: 2, impact: 2, time: 2, demand: 2 }, ...before.urgencyDetail, priority: patch.priority };
      });
      if (changed.length === 0) return { record: before, classification: task.classification, fields: [] as typeof changed };
      next.version = (before.version ?? 1) + 1;
      next.decisionBy = "person";
      next.editedFields = [...new Set([...(before.editedFields ?? []), ...changed])];
      await tx.updateTask(id, { record: next as TriageRecord });
      // A risk raised here reaches the open plan gate in the same transaction: its grade rises, and approvals given for the lower one are void.
      const gate = await tx.findOpenApproval(id);
      const gateRisk = gate?.requested.risk as { level?: unknown } | undefined;
      if (gate && gate.kind === "awaiting_approval" && gate.requested.outcome === undefined && gateRisk && typeof next.risk === "string") {
        const level = maxRisk(next.risk as Risk, (typeof gateRisk.level === "string" ? gateRisk.level : "none") as Risk);
        if (level !== gateRisk.level) {
          // The approvers rule and the owners it reads follow the new level, as `editPlan` computes them: High needs the repo's names for high
          // (two by default) and the owners CODEOWNERS names for the plan's files.
          const gateNow = { ...gate.requested, risk: { ...gateRisk, level } };
          const ownersNow: OwnersState = level === "high" ? await this.ruleOwnersOf(taskRepo, gateNow) : { state: "skipped" };
          await tx.updateApprovalRequested(gate, {
            ...gateNow,
            approvalRule: approvalRule(level === "high" || level === "medium" ? level : "low", approvers, ownersNow),
            ...(level === "high" ? { ruleOwners: ownersNow } : {}),
            ...(Array.isArray(gate.requested.approvers) ? { approvers: [] } : {}),
          });
        }
      }
      return { record: next as TriageRecord, classification: task.classification, fields: changed };
    });
    if (fields.length > 0) {
      await this.log(id, "record.edited", { fields, version: record.version ?? null });
      const recordId = classification?.recordId;
      if (priorityBefore.seen && patch.priority && this.options_priorityTruth && (await this.truthKept(await this.get(id)))) {
        await this.options_priorityTruth({ machine: "triage", id, recordId: classification?.recordId ?? null, subScores: priorityBefore.subScores ?? null, machineLevel: priorityBefore.level ?? null, personLevel: patch.priority }).catch(() => {});
      }
      const label = triageEditTruth({ ...record, editedFields: fields });
      if (this.truth && recordId && Object.keys(label).length > 0) await this.truth.learned({ pack: "triage_signals", recordId, label, kind: "person", source: "record_edit", taskId: id });
    }
    return this.get(id);
  }

  /** The person's answer to triage's suggestion: the fields they took, or a dismissal. The suggestion stays in the record, marked; a repeat changes and logs nothing. */
  async settleSuggestion(id: string, answer: { accepted: SuggestedField[] } | { dismissed: true }): Promise<TriageSuggestion> {
    const { suggestion, changed } = await this.store.withTaskLock(id, async (task, tx) => {
      const before = task.record?.suggestion;
      if (!task.record || !before) throw new Refusal(404, "no_suggestion", `task ${id} has no suggestion from triage`);
      if ("dismissed" in answer) {
        if (before.dismissedAt) return { suggestion: before, changed: false };
      } else if (before.dismissedAt) throw new Refusal(409, "suggestion_dismissed", "the suggestion was dismissed");
      const accepted = "dismissed" in answer ? before.accepted : [...new Set([...(before.accepted ?? []), ...answer.accepted])];
      const next = { ...before, ...(accepted ? { accepted } : {}), ...("dismissed" in answer ? { dismissedAt: new Date().toISOString() } : {}) };
      if (JSON.stringify(next) === JSON.stringify(before)) return { suggestion: before, changed: false };
      await tx.updateTask(id, { record: { ...task.record, suggestion: next } });
      return { suggestion: next, changed: true };
    });
    if (changed) await this.log(id, "dismissed" in answer ? "record.suggestion_dismissed" : "record.suggestion_accepted", { fields: "dismissed" in answer ? [] : answer.accepted, version: suggestion.version });
    return suggestion;
  }

  /** Replaces the scenarios on the open gate that carries them (the plan gate, or a legacy test check); everything else on the gate stays. */
  async editCases(id: string, cases: TestCase[]): Promise<TaskRow> {
    await this.store.withTaskLock(id, async (_task, tx) => {
      const open = await tx.findOpenApproval(id);
      const carriesCases = open?.kind === "awaiting_test_check" || (open?.kind === "awaiting_approval" && !isSplitOutcome(open.requested.outcome) && Array.isArray(open.requested.cases));
      if (!open || !carriesCases) throw new NoCasesToEditError(id);
      // Kept as a revision like a plan edit, so ground truth can tell the proposed scenarios from the approved ones.
      const revisions = Array.isArray(open.requested.revisions) ? open.requested.revisions : [];
      const before = open.requested.cases === undefined ? {} : { cases: open.requested.cases };
      await tx.updateApprovalRequested(open, { ...open.requested, cases, ...(Array.isArray(open.requested.approvers) ? { approvers: [] } : {}), revisions: [...revisions, { at: new Date().toISOString(), before, after: { cases } }] });
    });
    await this.log(id, "cases.edited", { count: cases.length });
    return this.get(id);
  }

  /** Sets the task's engine for each pack named (null clears it, back to luna.yaml's or the pack's
   *  default). A pack whose stage has run or is running on the task keeps its engine: the whole
   *  change is refused with `StageStartedError`. The caller checks the engines against the packs. */
  async setStages(id: string, change: Partial<Record<PackId, EngineId | null>>): Promise<TaskRow> {
    await this.store.withTaskLock(id, async (task, tx) => {
      const ran = new Set<string>((await tx.listStageRuns(id)).map((run) => run.stage));
      const packs = Object.keys(change) as PackId[];
      const started = packs.find((pack) => packStates(pack).some((state) => ran.has(state)));
      if (started) throw new StageStartedError(id, started);
      const stages: StageEngines = { ...task.stages };
      for (const pack of packs) {
        const engine = change[pack];
        if (engine === null) delete stages[pack];
        else if (engine !== undefined) stages[pack] = engine;
      }
      await tx.updateTask(id, { stages });
    });
    await this.log(id, "task.stages", { stages: change });
    return this.get(id);
  }

  /** Deletes a task with its runs, approvals and events. Its worktree is kept. */
  /** Whether a stage is running (or should be) for the task: a running state, or a `RUN_OR_GATE` state of the feature route with no open approval. */
  private async runsAStage(task: TaskRow): Promise<boolean> {
    if (RUNNING.has(task.state)) return true;
    return task.route === "feature" && RUN_OR_GATE.has(task.state) && !(await this.approvals(task.id)).some((a) => a.decision === null);
  }

  /** The tasks `RUNNING` finds, and the feature cards at a `RUN_OR_GATE` state with no open approval: what a restart or the supervisor must account for. */
  private async stuckRunning(): Promise<TaskRow[]> {
    const stuck = await this.store.findStuckTasks(RUNNING);
    for (const task of await this.store.findStuckTasks(RUN_OR_GATE)) if (task.route === "feature" && !(await this.approvals(task.id)).some((a) => a.decision === null)) stuck.push(task);
    return stuck;
  }

  /** Deletes the task and the checkout it worked in; the branch and its commits stay. Answers its tombstone's sequence number. */
  async delete(id: string): Promise<number> {
    const task = await this.get(id);
    if (task.state === "in_session") throw new LocalSessionError(task, { type: "archive", reason: "rejected" });
    if (await this.runsAStage(task)) throw new TaskBusyError(id, task.state);
    clearTimeout(this.resumeTimers.get(id));
    this.resumeTimers.delete(id);
    this.pausedOn.delete(id);
    if (task.repoPath && task.worktreePath) {
      await this.git.removeWorktree(task.repoPath, task.worktreePath).catch((error: unknown) =>
        console.error(`could not remove the worktree of deleted task ${id}`, error),
      );
    }
    return this.store.deleteTask(id);
  }

  /** Every task and planner entity changed or deleted after the sequence number `since`, oldest first; `sourceKind` keeps one source's tasks. */
  changesSince(since: number, sourceKind: string | null = null): Promise<StreamChange[]> {
    return this.store.changesSince(since, sourceKind);
  }

  /** The highest sequence number a committed change holds. */
  lastSeq(): Promise<number> {
    return this.store.lastSeq();
  }

  /** Removes a task's worktree from disk once you are done with it. The task, its branch
   * and commits stay; only the checkout the agent worked in is gone. */
  async removeWorktree(id: string, options: { discard?: boolean } = {}): Promise<TaskRow> {
    const task = await this.get(id);
    if (await this.runsAStage(task)) throw new TaskBusyError(id, task.state);
    if (!task.repoPath || !task.worktreePath) return task;
    // A clone is the only copy of what no remote has: say so instead of dropping it silently.
    if (!options.discard && this.git.isClone(task.worktreePath)) {
      const unpushed = await this.git.unpushedCommits(task.worktreePath);
      if (unpushed.length > 0) throw new WorktreeUnpushedError(id, unpushed.length);
    }
    await this.git.removeWorktree(task.repoPath, task.worktreePath);
    await this.store.updateTask(id, { worktreePath: null });
    await this.log(id, "worktree.removed", { path: task.worktreePath });
    return this.get(id);
  }

  /** Triage found the card out of scope for its repository. When its Jira project has another repository with a checkout, the card moves there and triage runs
   *  again on the new repository (JiraSync tells the issue once, from `card.rerouted`); null keeps today's archive. Several others and an answer that names none: the person is asked. */
  private async rerouteOutOfScope(task: TaskRow, open: ApprovalRow, record: { gate?: string; decision: "approved" | "sent_back"; reason?: string | undefined; response?: Record<string, unknown> }, reason: string | undefined): Promise<TaskRow | null> {
    if (!this.reroute || String(open.requested.archiveReason) !== "out_of_scope") return null;
    const candidates = await this.reroute.candidates(task).catch(() => [] as RerouteCandidate[]);
    const said = [reason, task.record?.reason, open.requested.reason, open.requested.summary].filter((t): t is string => typeof t === "string").join("\n");
    const choice = rerouteChoice({ current: task.repoPath, candidates, text: said });
    if (choice.kind === "archive") return null;
    if (choice.kind === "ask") throw new RerouteChoiceError(task.id, choice.choices);
    const to = choice.to.path!;
    // The checkout triage worked in belongs to the old repository: it goes, the branch with it (a new one is cut in the new repository).
    if (task.worktreePath) await this.removeWorktree(task.id);
    await this.store.updateTask(task.id, { repoPath: to, repo: await this.addressOf(to), branch: null, worktreePath: null });
    await this.log(task.id, "card.rerouted", { from: task.repoPath, to, slug: choice.to.slug, why: "out of scope for its repository" });
    return this.dispatch(task.id, { type: "sent_back", from: "triage" }, { decision: { ...record, response: { ...record.response, reroutedTo: choice.to.slug } } });
  }

  /** A card whose Jira board spans several repositories goes, before its plan, to the one other repository triage names (`repos`,
   *  homeFromTriage); several stay for the plan to split. Its triage checkout belongs to the old repository and goes. */
  private async homeFromTriage(id: string, result: StageResult): Promise<void> {
    const named = Array.isArray(result.detail?.repos) ? result.detail.repos.filter((r): r is string => typeof r === "string") : [];
    const outcome = typeof result.detail?.outcome === "string" ? result.detail.outcome : "plan";
    if (named.length === 0 || outcome !== "plan") return;
    await this.moveHome(id, named, "triage names it as the repository the change belongs to");
  }

  /** Moves a card with no commits of its own to the one other repository of its board that `named` names (homeFromTriage); anything else stays. */
  private async moveHome(id: string, named: string[], why: string): Promise<boolean> {
    if (!this.reroute) return false;
    const task = await this.get(id);
    const candidates = await this.reroute.candidates(task).catch(() => [] as RerouteCandidate[]);
    const to = homeFromTriage({ current: task.repoPath, candidates, named });
    if (!to) return false;
    // The stage that named the repository has ended but the card is still in its state, so the API's removeWorktree (which refuses a card in a
    // stage) is not the way: the checkout holds no commit of the card's own, and the git port removes it directly (GATHERAPP-6 crashed).
    if (task.worktreePath && task.repoPath) {
      await this.git.removeWorktree(task.repoPath, task.worktreePath).catch((error: unknown) => console.warn(`reroute ${id}: could not remove ${task.worktreePath}: ${error instanceof Error ? error.message : String(error)}`));
      await this.log(id, "worktree.removed", { path: task.worktreePath });
    }
    await this.store.updateTask(id, { repoPath: to.path, repo: await this.addressOf(to.path!), branch: null, worktreePath: null });
    await this.log(id, "card.rerouted", { from: task.repoPath, to: to.path, slug: to.slug, why });
    return true;
  }

  /** A person's answer to a planning question that points to another repository of the card's board moves the card there before the plan
   *  runs again (GATHERAPP-6: "re-run against the backend repository" re-ran the plan in the frontend). */
  private async homeFromAnswer(id: string, answers: Record<string, string>): Promise<void> {
    if (!this.reroute) return;
    const task = await this.get(id);
    if (task.state !== "awaiting_answers" || task.resumeTo !== "test_design") return;
    const candidates = await this.reroute.candidates(task).catch(() => [] as RerouteCandidate[]);
    const open = (await this.approvals(id)).find((a) => a.kind === "awaiting_answers" && a.decision === null);
    const asked = [...Object.keys(answers), JSON.stringify(open?.requested ?? {})].join(" ");
    const to = answerNamesRepository({ current: task.repoPath, candidates, text: Object.values(answers).join(" "), asked });
    if (to) await this.moveHome(id, [to.slug], `the answer names ${to.slug}`);
  }

  /** Context setup: the repository, project, owners and history of the card, by script, stored on it. A failure leaves the card as it was. */
  private async resolveContext(id: string): Promise<void> {
    if (!this.contextDeps) return;
    const task = await this.get(id);
    if (task.state !== "draft") return;
    const out = await contextSetup(this.contextDeps, task).catch((error: unknown) => {
      console.warn(`context setup: ${id}: ${error instanceof Error ? error.message : String(error)}`);
      return null;
    });
    if (!out) return;
    const card = cardOf(task);
    await this.store.updateTask(id, {
      ...(out.repoPath && !task.repoPath ? { repoPath: out.repoPath, repo: await this.addressOf(out.repoPath) } : {}),
      card: {
        ...card,
        project: out.project ?? card.project,
        owners: [...new Set([...card.owners, ...out.owners])].slice(0, 20),
        history: out.history,
        resolved: { repoPath: out.repoPath, project: out.project, at: new Date().toISOString() },
      },
    });
    await this.log(id, "context.resolved", { repoFrom: out.repoFrom, project: out.project, owners: out.owners.length, history: out.history.length });
  }

  private contextCheck(task: TaskRow) {
    const card = cardOf(task);
    return contextComplete({ repoPath: task.repoPath, title: task.title, description: task.description, reporter: card.reporter, attachments: card.attachments.length });
  }

  /** The card waits at Intake's context gate; its reporter is asked once for this visit, in fixed words. */
  private async holdForContext(id: string, missing: ContextMissing[]): Promise<TaskRow> {
    const held = await this.dispatch(id, { type: "needs_context" }, { detail: { kind: "context", missing } });
    const ask = contextAsk(missing);
    await this.log(id, "task.questions", { body: ask.body, secret: ask.secret, hash: ask.hash, by: "machine", kind: "context" });
    return held;
  }

  /** A repository a person names must be one the machine already knows, as an absolute, normalised path: never a path of their choosing. */
  private async checkKnownRepo(repoPath: string): Promise<void> {
    const known = this.knownRepos ? await this.knownRepos() : [];
    if (!isAbsolute(repoPath) || normalize(repoPath) !== repoPath || repoPath.length > 1000 || !known.includes(repoPath)) throw new UnknownRepositoryError(repoPath);
  }

  /** What a person gives the context gate: a repository, a project or more text. The card goes back through the check; complete, it goes on as a start would. */
  async provideContext(id: string, given: { repoPath?: string; project?: string; text?: string; reporterChannel?: string }): Promise<TaskRow> {
    const task = await this.get(id);
    const open = (await this.approvals(id)).find((a) => a.kind === "awaiting_setup" && a.decision === null && a.requested.kind === "context");
    if (task.state !== "awaiting_setup" || !open) throw new NoContextGateError(id, task.state);
    if (given.repoPath !== undefined) await this.checkKnownRepo(given.repoPath);
    const text = given.text?.trim().slice(0, 20_000);
    const card = cardOf(task);
    const project = given.project?.trim().slice(0, 120) || card.project;
    // A reporter with no channel cannot be asked: a person names the channel to reach them on. Only an existing reporter takes it; none is made up.
    const channel = given.reporterChannel ? channelOf(given.reporterChannel) : "";
    const reporter = card.reporter && channel ? { ...card.reporter, channel } : null;
    await this.store.updateTask(id, {
      ...(given.repoPath ? { repoPath: given.repoPath, repo: await this.addressOf(given.repoPath) } : {}),
      ...(text ? { description: task.description ? `${task.description}\n\n${text}` : text } : {}),
      card: { ...card, project, ...(reporter ? { reporter } : {}) },
    });
    const resolved = card.resolved;
    if (resolved) {
      const corrections = correctionsOf(resolved, { repoPath: given.repoPath ?? task.repoPath, project: project ?? null });
      if (corrections.length > 0) await this.log(id, "context.corrected", { corrections });
    }
    const check = this.contextCheck(await this.get(id));
    if (!check.complete) {
      await this.store.withTaskLock(id, async (_task, tx) => {
        const now = await tx.findOpenApproval(id);
        if (now) await tx.updateApprovalRequested(now, { ...now.requested, missing: check.missing });
      });
      return this.get(id);
    }
    const decision: DecisionRecord = { decision: "answered", response: { ...(given.repoPath ? { repoPath: given.repoPath } : {}), ...(given.project ? { project: given.project } : {}), ...(reporter ? { reporterChannel: true } : {}), text: Boolean(text) } };
    // The card is whole: now it is checked for a duplicate, as a card that was whole at start is.
    if (this.dedupDeps && !cardOf(await this.get(id)).dedup?.chosen && !cardOf(await this.get(id)).dedup) {
      const checked = await this.dedupCheck(id, decision);
      if (checked) return checked;
    }
    return this.continueFromGate(id, decision);
  }

  /** Starts the pipeline; a repo with no luna.yaml yet gets the setup gate before triage. */
  async start(id: string): Promise<TaskRow> {
    await this.findCheckout(id);
    await this.resolveContext(id);
    const task = await this.get(id);
    if (this.contextDeps && task.route === "feature" && task.state === "draft") {
      const check = this.contextCheck(task);
      if (!check.complete) return this.holdForContext(id, check.missing);
    }
    if (this.dedupDeps && task.route === "feature" && task.state === "draft" && !cardOf(task).dedup?.chosen) {
      const checked = await this.dedupCheck(id);
      if (checked) return checked;
    }
    if (task.state === "draft" && (cardOf(task).dependsOn?.length ?? 0) > 0) {
      const held = await this.holdOrRelease(task);
      if (held) return held;
    }
    const setup = task.route === "setup" || (task.repoPath !== null && !(await this.hasConfig(task.repoPath)));
    return this.dispatch(id, { type: "start", setup });
  }

  /** A draft named by its repository alone takes that repository's checkout now; one with none cannot start (`no_checkout`). */
  private async findCheckout(id: string): Promise<void> {
    if ((await this.get(id)).state !== "draft") return;
    const repoPath = await this.requireCheckout(id);
    if (repoPath) await this.store.updateTask(id, { repoPath });
  }

  /** The checkout a ticket named by its repository alone would start in; null when it needs none, `no_checkout` when there is none. */
  async requireCheckout(id: string): Promise<string | null> {
    const task = await this.get(id);
    if (!task.repo || task.repoPath) return null;
    const repoPath = await this.checkoutOf(task.repo).catch(() => null);
    if (!repoPath) throw new Refusal(409, "no_checkout", `the machine has no checkout of ${task.repo}`);
    return repoPath;
  }

  /** One event of a ticket's session, under its row's lock: `within` checks the holder and answers what else the row takes. Closes the ticket when it ends it. */
  async sessionEvent(id: string, event: PipelineEvent, within: (task: TaskRow, tx: TaskTx) => Promise<Partial<TaskRow>>, record: Array<{ kind: string; payload: Record<string, unknown> }> = []): Promise<TaskRow> {
    const step = await this.apply(id, event, { within, record });
    if (step.effect.kind === "done") await this.close(id);
    return this.get(id);
  }

  /** Something a session reported, under the row's lock; nothing moves. `within` answers what the row takes, or null for no change. */
  async sessionReport(id: string, within: (task: TaskRow, tx: TaskTx) => Promise<{ patch: Partial<TaskRow>; events: Array<{ kind: string; payload: Record<string, unknown> }> } | null>): Promise<TaskRow> {
    const recorded = await this.store.withTaskLock(id, async (task, tx) => {
      const change = await within(task, tx);
      if (!change) return [];
      await tx.updateTask(id, change.patch);
      return Promise.all(change.events.map((event) => tx.recordEvent({ taskId: id, ...event, stageRunId: null })));
    });
    for (const row of recorded) this.onEvent(row);
    return this.get(id);
  }

  /** Starts a ticket a session handed off. Until this has been tried its row says so (`handoff.pending`), and the supervisor's pass starts it. */
  async startHandedOff(id: string): Promise<TaskRow> {
    const settle = () =>
      this.store.withTaskLock(id, async (task, tx) => {
        if (task.handoff?.pending) await tx.updateTask(id, { handoff: { ...task.handoff, pending: false } });
      });
    try {
      const started = await this.start(id);
      await settle();
      return (await this.store.getTask(id)) ?? started;
    } catch (error) {
      // Refused for good (no checkout, taken again): trying on every pass would refuse it again. Anything else is tried again.
      if (error instanceof Refusal || error instanceof TransitionError) await settle();
      throw error;
    }
  }

  /** The open cards stacked on this one. */
  stackedOn(id: string): Promise<TaskRow[]> {
    return this.store.findStackedOn(id);
  }

  /** Whether the card's last shipping run ended in a merge. */
  async mergeRecorded(id: string): Promise<boolean> {
    return (await this.mergedPr(id)) !== null;
  }

  /** What a stacked card's workspace is cut from, from the rows as they are now: the parent's branch while its PR is open, `merged` once it merged (the card then starts from the default branch), `gone` when it was archived or is no card. Null for a card with no base. */
  async baseOf(task: TaskRow): Promise<{ state: "open"; branch: string } | { state: "merged" } | { state: "gone"; reason: string } | null> {
    const base = cardOf(task).base;
    if (!base) return null;
    const fact = (await this.dependencyFacts([base.card])).get(base.card);
    if (fact?.merged) return { state: "merged" };
    const short = base.card.slice(0, 8);
    if (!fact || fact.state === "archived") return { state: "gone", reason: `the card this one is stacked on (${short}) was ${fact ? `archived (${fact.archiveReason ?? "no reason"})` : "removed"}; it needs a person` };
    return { state: "open", branch: base.branch };
  }

  /** The card left its stack (its parent merged and it now targets the default branch): the base goes, under the lock, and the retarget is logged once. */
  async clearBase(id: string): Promise<void> {
    await this.store.withTaskLock(id, async (task, tx) => {
      const { base, ...rest } = cardOf(task);
      if (!base) return;
      await tx.updateTask(id, { card: rest });
      await tx.recordEvent({ taskId: id, kind: "stack.retargeted", payload: { to: "default" }, stageRunId: null });
    });
  }

  private releasing = false;
  private releaseAgain = false;

  /** Tries every draft that waits for its dependencies (`startWhenReady`) through `start` again. A call made while another runs (a card closing inside a stage loop that is itself releasing) asks that one to go round once more; it never waits for it. */
  async releaseHeld(): Promise<void> {
    if (this.releasing) {
      this.releaseAgain = true;
      return;
    }
    this.releasing = true;
    try {
      do {
        this.releaseAgain = false;
        for (const row of await this.store.listTasks()) {
          const card = cardOf(row);
          const handedOff = row.handoff?.pending === true;
          if (row.state !== "draft" || (!handedOff && (card.startWhenReady !== true || (card.dependsOn?.length ?? 0) === 0))) continue;
          if (this.repoActive && !(await this.repoActive(row.repoPath).catch(() => true))) continue;
          await (handedOff ? this.startHandedOff(row.id) : this.start(row.id)).catch((error: unknown) => console.error(`could not release held card ${row.id}`, error));
        }
      } while (this.releaseAgain && !this.stopping);
    } finally {
      this.releasing = false;
    }
  }

  /** What the dependency rule needs of the cards a card waits for, and of the cards they are stacked on (at most 200 reads, so a long or looping chain cannot run on). */
  private async dependencyFacts(ids: readonly string[]): Promise<Map<string, DepFact>> {
    const facts = new Map<string, DepFact>();
    const queue = [...ids];
    for (let reads = 0; queue.length > 0 && reads < 200; reads++) {
      const id = queue.shift()!;
      if (facts.has(id) || !UUID.test(id)) continue;
      const row = await this.store.getTask(id);
      if (!row) continue;
      const card = cardOf(row);
      const delivered = (await this.latestStageFinish(id, "delivering"))?.detail;
      const merged = row.state === "closed" ? !card.mergedInto : row.state === "reviewing_memory" ? (await this.mergedPr(id)) !== null : false;
      facts.set(id, { id, repoPath: row.repoPath, branch: row.branch, state: row.state, archiveReason: row.archiveReason, hasOpenPr: typeof delivered?.prNumber === "number", merged, base: card.base ?? null, mergedInto: card.mergedInto ?? null });
      if (card.mergedInto) queue.push(card.mergedInto);
      if (card.base) queue.push(card.base.card);
    }
    return facts;
  }

  /** The dependency rule at start: a card that must wait stays a draft (and says what for, when that changed); one that may go on takes its base and starts. Null means "start as usual". */
  private async holdOrRelease(task: TaskRow): Promise<TaskRow | null> {
    const card = cardOf(task);
    const maxDepth = (await this.policyFor(task.repoPath)).factory.size.max_children;
    const facts = await this.dependencyFacts(card.dependsOn ?? []);
    const verdict = schedulable({ id: task.id, repoPath: task.repoPath, dependsOn: card.dependsOn ?? [] }, facts, { maxDepth });
    const last = (await this.events(task.id)).findLast((e) => e.kind === "card.held" || e.kind === "card.released");
    const held = await this.store.withTaskLock(task.id, async (now, tx) => {
      if (now.state !== "draft") return true;
      const current = cardOf(now);
      if (!verdict.ok) {
        if (current.startWhenReady !== true) await tx.updateTask(task.id, { card: { ...current, startWhenReady: true } });
        const text = holdText(verdict, facts);
        const same = last?.kind === "card.held" && last.payload.reason === verdict.reason && JSON.stringify(last.payload.waitingOn) === JSON.stringify(verdict.waitingOn) && last.payload.text === text;
        if (!same) await tx.recordEvent({ taskId: task.id, kind: "card.held", payload: { reason: verdict.reason, waitingOn: verdict.waitingOn, text }, stageRunId: null });
        return true;
      }
      const { base: _gone, ...rest } = current;
      await tx.updateTask(task.id, { card: verdict.base ? { ...rest, base: verdict.base } : rest });
      await tx.recordEvent({ taskId: task.id, kind: "card.released", payload: { base: verdict.base }, stageRunId: null });
      return false;
    });
    if (!verdict.ok && verdict.reason === "diverging") await this.lineUp(task, verdict.waitingOn, facts);
    return held ? this.get(task.id) : null;
  }

  /**
   * A part needs two parts of its split whose branches are side by side: one goes on top of the other, so the part can start on it with nothing merged.
   * Only the moved card's row changes here, with `pending`; its ship watch rebases the branch, pushes it and retargets its PR, then calls `restacked`.
   * Only parts of one split: nobody asked for the branches of unrelated cards to be rewritten.
   */
  private async lineUp(waiting: TaskRow, apart: readonly string[], facts: ReadonlyMap<string, DepFact>): Promise<void> {
    const split = cardOf(waiting).splitFrom;
    const move = restackMove(apart, facts);
    const branch = move ? facts.get(move.onto)?.branch : null;
    if (!split || !move || !branch) return;
    for (const id of [move.card, move.onto]) {
      const row = await this.store.getTask(id);
      if (!row || cardOf(row).splitFrom !== split) return;
    }
    await this.store.withTaskLock(move.card, async (now, tx) => {
      const card = cardOf(now);
      if (now.state === "closed" || now.state === "archived" || card.base?.card === move.onto) return;
      await tx.updateTask(move.card, { card: { ...card, base: { card: move.onto, branch, pending: true } } });
      await tx.recordEvent({ taskId: move.card, kind: "stack.retargeted", payload: { to: move.onto }, stageRunId: null });
    });
  }

  /** The card's branch is on the parent `lineUp` gave it: whatever waited for that may start. */
  async restacked(id: string): Promise<void> {
    await this.store.withTaskLock(id, async (task, tx) => {
      const { base, ...card } = cardOf(task);
      if (!base?.pending) return;
      await tx.updateTask(id, { card: { ...card, base: { card: base.card, branch: base.branch } } });
    });
    await this.releaseHeld();
  }

  /** A linked ticket\'s scope or priority changed: the card, before Build, keeps the field names and the time, and its open gate shows them ("the ticket changed since this was written"). The next gate it opens before Build carries them too. After Build a flag is the machine's business, not the gate\'s. */
  async noteTicketChange(id: string, change: { fields: string[]; at: string }): Promise<void> {
    await this.store.withTaskLock(id, async (task, tx) => {
      if (!BEFORE_BUILD.has(task.state)) return;
      const prior = cardOf(task).ticketChanged;
      const ticketChanged = { fields: [...new Set([...(prior?.fields ?? []), ...change.fields])], at: change.at };
      await tx.updateTask(id, { card: { ...cardOf(task), ticketChanged } });
      const open = await tx.findOpenApproval(id);
      if (open) await tx.updateApprovalRequested(open, { ...open.requested, ticketChanged });
    });
  }

  /** A card at an Intake gate goes on as a start would: through setup when its repo has no luna.yaml, else to its entry. */
  private async continueFromGate(id: string, decision: DecisionRecord): Promise<TaskRow> {
    const after = await this.get(id);
    const setup = after.repoPath !== null && !(await this.hasConfig(after.repoPath));
    return this.dispatch(id, { type: "context_given", setup }, { decision });
  }

  /** The cards a new card could be a report of: those of the same repository only, open ones, closed ones (not merged duplicates) and the backlog's items. */
  private async dedupCandidates(task: TaskRow): Promise<Candidate[]> {
    if (!task.repoPath) return [];
    // A card typed in the TUI has no source, and one made in Luna Notch says so: both are the operator's own: it sees everything of its repository. Any other card sees only what its reporter could already see.
    const sources = cardOf(task).audience ?? cardOf(task).sources;
    return this.candidatesFor({ repoPath: task.repoPath, sources, operator: operatorsOwn(sources) && !task.jira && (!cardOf(task).splitFrom || cardOf(task).audience !== undefined), excludeId: task.id });
  }

  /**
   * The closed cards of the card's repository with a counted diff, for the size prompt's "similar cards": only those its own audience could already see
   * (`canSeeKept`, as `candidatesFor`), the operator's own card seeing every one. A failed read is no cards.
   */
  async closedSized(task: TaskRow): Promise<Array<Candidate & { diffAdded: number | null; diffRemoved: number | null }>> {
    if (!task.repoPath) return [];
    try {
      const sources = cardOf(task).audience ?? cardOf(task).sources;
      // A child of a split has no source of its own: it is the operator's only when its origin was.
      const operator = operatorsOwn(sources) && !task.jira && (!cardOf(task).splitFrom || cardOf(task).audience !== undefined);
      const self = { repoPath: task.repoPath, sources };
      const rows = (await this.store.listTasks())
        .filter((r) => r.id !== task.id && r.repoPath === task.repoPath && r.state === "closed" && !cardOf(r).mergedInto && r.diffAdded !== null && r.diffRemoved !== null)
        .filter((r) => operator || canSeeKept(self, { repoPath: r.repoPath, sources: cardOf(r).sources }))
        .sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime())
        .slice(0, 500);
      // The size prompt may show one of them: what is asked from here on reads Slack text.
      if (rows.some(namesSlack)) holdSlackText();
      return rows.map((r) => ({ id: r.id, kind: "closed" as const, title: r.title, text: r.description, repo: r.repoPath, closedAt: r.stateSince ?? r.updatedAt, diffAdded: r.diffAdded, diffRemoved: r.diffRemoved }));
    } catch {
      return [];
    }
  }

  /** For each id that is a card: its state and whether the dependency rule calls it satisfied (merged, or with an open PR). An id that is no card is absent. At most 50 ids. */
  async dependencyStates(ids: readonly string[]): Promise<Map<string, { state: string; satisfied: boolean }>> {
    const wanted = ids.filter((id) => UUID.test(id)).slice(0, 50);
    const facts = await this.dependencyFacts(wanted);
    const out = new Map<string, { state: string; satisfied: boolean }>();
    for (const id of wanted) {
      const fact = facts.get(id);
      if (!fact) continue;
      out.set(id, { state: fact.state, satisfied: schedulable({ id: "backlog-item", repoPath: null, dependsOn: [id] }, facts, { maxDepth: 1000 }).ok });
    }
    return out;
  }

  /** The counted diff of closed cards by id (ids the caller already filtered by audience). */
  async countedDiffs(ids: string[]): Promise<Array<{ id: string; added: number; removed: number }>> {
    const out: Array<{ id: string; added: number; removed: number }> = [];
    for (const id of ids.slice(0, 50)) {
      const row = UUID.test(id) ? await this.store.getTask(id).catch(() => null) : null;
      if (row && row.state === "closed" && row.diffAdded !== null && row.diffRemoved !== null) out.push({ id, added: row.diffAdded, removed: row.diffRemoved });
    }
    return out;
  }

  /** The cards and backlog items a ticket (not yet a card) could be a report of: only what its own source could already see (`canSeeKept`), failing closed. The Ticket Machine's enrichment reads this. */
  async ticketCandidates(repoPath: string | null, source: TaskSource): Promise<Candidate[]> {
    if (!repoPath) return [];
    return this.candidatesFor({ repoPath, sources: [source], operator: false, excludeId: null });
  }

  /**
   * In a channel a repository claims in `conversation.channels`: that repository's cards whose first source is a ticket (a Jira issue or a
   * GitHub issue), each marked with where it came from. Never a card whose first source is another Slack conversation, a DM or nothing.
   * The caller shows the mark before anything is posted.
   */
  async claimedRepoCandidates(repoPath: string): Promise<Array<Candidate & { otherSource: { kind: "jira" | "github"; key: string } }>> {
    const out: Array<Candidate & { otherSource: { kind: "jira" | "github"; key: string } }> = [];
    const rows = (await this.store.listTasks()).filter((r) => r.repoPath === repoPath && r.state !== "archived").sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime()).slice(0, 500);
    for (const r of rows) {
      const card = cardOf(r);
      if (card.mergedInto) continue;
      const first = card.sources[0];
      const otherSource = first && "kind" in first && first.kind === "jira" ? ({ kind: "jira", key: first.key } as const) : first && "kind" in first && first.kind === "github" ? ({ kind: "github", key: `${first.repo}#${first.number}` } as const) : null;
      if (!otherSource) continue;
      out.push({ id: r.id, kind: r.state === "closed" ? "closed" : "open", title: r.title, text: r.description, repo: r.repoPath, closedAt: r.state === "closed" ? (r.stateSince ?? r.updatedAt) : null, otherSource });
    }
    return out;
  }

  private async candidatesFor(o: { repoPath: string; sources: ReturnType<typeof cardOf>["sources"]; operator: boolean; excludeId: string | null }): Promise<Candidate[]> {
    const task = { id: o.excludeId, repoPath: o.repoPath };
    const operator = o.operator;
    const self = { repoPath: o.repoPath, sources: o.sources };
    const cardOfSources = o.sources;
    const cards = (await this.store.listTasks())
      .filter((r) => r.id !== task.id && r.repoPath === task.repoPath && r.state !== "archived" && !cardOf(r).mergedInto)
      .filter((r) => operator || canSeeKept(self, { repoPath: r.repoPath, sources: cardOf(r).sources }))
      .sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime())
      .slice(0, 500)
      .map((r): Candidate => ({ id: r.id, kind: r.state === "closed" ? "closed" : "open", title: r.title, text: r.description, repo: r.repoPath, closedAt: r.state === "closed" ? (r.stateSince ?? r.updatedAt) : null, ...(namesSlack(r) ? { slack: true } : {}) }));
    const slugs = cardOfSources.flatMap((s) => ("kind" in s && (s.kind === "github" || s.kind === "github_pr") ? [s.repo] : []));
    const items = ((await this.dedupDeps?.backlog?.list().catch(() => [])) ?? []).filter((i) => i.repo !== null && (i.repo === task.repoPath || slugs.includes(i.repo)))
      .filter((i) => operator || canSeeKept(self, { repoPath: task.repoPath, sources: i.sources }));
    return [...cards, ...items.map((i): Candidate => ({ id: i.id, kind: "backlog", title: i.title, text: i.text, repo: task.repoPath, closedAt: null, ...(i.sources.some((s) => (s as { kind?: unknown }).kind === "slack") ? { slack: true } : {}) }))];
  }

  /** Intake's duplicate check. A merged card, or one held at the dedup gate, is returned; null means the card goes on. */
  private async dedupCheck(id: string, decision?: DecisionRecord): Promise<TaskRow | null> {
    const deps = this.dedupDeps!;
    const task = await this.get(id);
    const policy = (await this.policyFor(task.repoPath)).factory;
    let recordId: string | null = null;
    const candidates = await this.dedupCandidates(task);
    // The check reads Slack text when the card, or any card it may be compared with, came from Slack.
    const slack = namesSlack(task) || candidates.some((c) => c.slack);
    const found = await checkDuplicates(
      { decide: async (ctx) => { const r = await (slack ? withSlackText(() => deps.decide(ctx)) : deps.decide(ctx)); recordId = r.recordId ?? null; return r.answer; } },
      { title: task.title, text: task.description, repo: task.repoPath },
      candidates,
      { now: new Date(), dedup: policy.dedup },
    );
    const { outcome } = found;
    const kept = outcome.duplicate && outcome.duplicate.kind !== "backlog" ? await this.store.getTask(outcome.duplicate.id) : null;
    const mergeable = outcome.duplicate !== null && (outcome.duplicate.kind === "backlog" || (kept !== null && !TERMINAL.has(kept.state)));
    const label: NonNullable<CardFields["dedup"]>["outcome"] = found.shortlist.length === 0 ? "none" : found.failed ? "skipped" : outcome.duplicate && mergeable ? "duplicate" : outcome.duplicate || outcome.ask.length > 0 ? "ask" : outcome.related.length > 0 ? "related" : "none";
    const record = {
      at: new Date().toISOString(),
      recordId,
      candidates: found.shortlist.map((n, i) => ({ id: n.id, kind: n.kind, score: n.score, slot: i + 1 })),
      answer: found.answer as Record<string, { choice: string; confidence: number }> | null,
      outcome: label,
    };
    await this.store.updateTask(id, { card: { ...cardOf(task), dedup: record } });
    if (label === "skipped") await this.log(id, "intake.dedup_skipped", { reason: "the decision failed" });
    if (label === "duplicate" && outcome.duplicate) {
      if (outcome.duplicate.kind === "backlog") return this.mergeIntoBacklog(id, outcome.duplicate.id, decision);
      return this.merge(id, outcome.duplicate.id, "machine", decision);
    }
    if (label === "ask") {
      const ask = found.shortlist.filter((n) => n.id === outcome.duplicate?.id || outcome.ask.some((a) => a.id === n.id));
      const shown = await Promise.all(
        ask.map(async (n) => {
          const row = n.kind === "backlog" ? null : await this.store.getTask(n.id);
          const title = row?.title ?? (await deps.backlog?.list().catch(() => []))?.find((i) => i.id === n.id)?.title ?? "";
          return { id: n.id, kind: n.kind, title: title.replace(/\s+/g, " ").slice(0, 200), state: row?.state ?? null, score: n.score, slot: found.shortlist.indexOf(n) + 1 };
        }),
      );
      return this.dispatch(id, { type: "needs_context" }, { detail: { kind: "dedup", candidates: shown }, ...(decision ? { decision } : {}) });
    }
    if (label === "related") await this.linkRelated(id, outcome.related.map((n) => n.id));
    return null;
  }

  /** Links `id` and each of `ids` that is a card as related to one another. */
  private async linkRelated(id: string, ids: string[]): Promise<void> {
    for (const other of ids) {
      const row = await this.store.getTask(other);
      if (!row) continue;
      const mine = cardOf(await this.get(id));
      await this.store.updateTask(id, { card: { ...mine, related: [...new Set([...(mine.related ?? []), other])].slice(0, 20) } });
      const theirs = cardOf(row);
      await this.store.updateTask(other, { card: { ...theirs, related: [...new Set([...(theirs.related ?? []), id])].slice(0, 20) } });
      await this.log(id, "intake.related", { with: other });
    }
  }

  /** A duplicate of a backlog item: the item is bumped (one more report) and the card closes as merged into it. */
  private async mergeIntoBacklog(id: string, itemId: string, decision?: DecisionRecord): Promise<TaskRow> {
    await this.dedupDeps?.backlog?.bump(itemId);
    await this.log(id, "card.merged", { into: itemId, backlog: true });
    return this.closeAsMerged(id, itemId, decision);
  }

  /** The answer to the dedup gate: the duplicate of one listed candidate, related to some of them, or neither. Ids come from the listed candidates only;
   *  the answer is ground truth on the `intake_dedup` record, for every slot. */
  async answerDedup(id: string, answer: { choice: "duplicate" | "related" | "neither"; of?: string[] }): Promise<TaskRow> {
    const task = await this.get(id);
    const open = (await this.approvals(id)).find((a) => a.kind === "awaiting_setup" && a.decision === null && a.requested.kind === "dedup");
    if (task.state !== "awaiting_setup" || !open) throw new NoContextGateError(id, task.state);
    const listed = (Array.isArray(open.requested.candidates) ? open.requested.candidates : []) as Array<{ id: string; kind: "open" | "closed" | "backlog"; slot: number }>;
    const of = answer.choice === "neither" ? [] : [...new Set(answer.of ?? [])];
    if (of.some((x) => !listed.some((c) => c.id === x))) throw new DedupAnswerError("name only the candidates the gate lists");
    if (answer.choice === "duplicate" && of.length !== 1) throw new DedupAnswerError("name exactly one candidate as the original");
    if (answer.choice === "related" && of.length === 0) throw new DedupAnswerError("name the candidates it is related to");
    const record = cardOf(task).dedup;
    if (record?.recordId && this.truth) {
      const label = Object.fromEntries(listed.map((c) => [`slot${c.slot}`, { choice: !of.includes(c.id) ? "different" : answer.choice === "duplicate" ? "same" : "related" }]));
      await this.truth.learned({ pack: "intake_dedup", recordId: record.recordId, label, kind: "person", source: "dedup_answer", taskId: id }).catch(() => false);
    }
    if (record) await this.store.updateTask(id, { card: { ...cardOf(task), dedup: { ...record, chosen: answer.choice } } });
    const decision: DecisionRecord = { decision: "answered", response: { choice: answer.choice, of } };
    if (answer.choice === "duplicate") {
      const original = listed.find((c) => c.id === of[0])!;
      return original.kind === "backlog" ? this.mergeIntoBacklog(id, original.id, decision) : this.merge(id, original.id, "machine", decision);
    }
    if (answer.choice === "related") await this.linkRelated(id, of);
    return this.continueFromGate(id, decision);
  }

  /** Closes a card as merged: nothing runs, no host close step (it has no workspace or PR worth cleaning), and it remembers where it went. */
  private async closeAsMerged(id: string, intoId: string, decision?: DecisionRecord): Promise<TaskRow> {
    await this.apply(id, { type: "merged" }, decision ? { decision } : {});
    this.loops.get(id)?.abort();
    const row = await this.get(id);
    await this.store.updateTask(id, { queued: false, card: { ...cardOf(row), mergedInto: intoId } });
    clearTimeout(this.resumeTimers.get(id));
    this.resumeTimers.delete(id);
    await this.untilLoopEnds(id, ABORT_WIND_DOWN_MS);
    return this.get(id);
  }

  async answer(id: string, answers: Record<string, string>): Promise<TaskRow> {
    await this.homeFromAnswer(id, answers);
    return this.dispatch(
      id,
      { type: "answered" },
      { decision: { decision: "answered", response: { answers } } },
    );
  }

  /** Approves, requests changes (`changes_requested`, which is `sent_back` and stored as such) or rejects whatever the task is waiting on,
   *  including an escalation. A rejection is the plan gate's alone: the card is archived with reason `rejected`. */
  async decide(
    id: string,
    wanted: "approved" | "changes_requested" | "rejected" | "sent_back",
    reason?: string,
    response?: Record<string, unknown>,
    options: { approver?: string; auto?: boolean; gate?: string; edits?: ReviewEdits } = {},
  ): Promise<TaskRow> {
    // A ticket a session holds has no gate, whatever the answer names.
    const asked = await this.get(id);
    if (asked.state === "in_session") throw new TransitionError(asked, { type: wanted === "approved" ? "approved" : "sent_back" });
    // First, before anything is written: an answer to a gate that is gone answers nothing.
    if (options.gate !== undefined) {
      await this.get(id);
      const open = (await this.approvals(id)).find((a) => a.decision === null);
      if (open?.id !== options.gate) throw new StaleGateError(id, open !== undefined);
    }
    if (options.edits) {
      if (wanted !== "approved") throw new ReviewEditError("edits_need_approval", "edits go only with an approval");
      await this.editReview(id, options.edits, options.gate);
    }
    // A person resuming an escalated card: what they do on the branch from here is ground truth for the reason that was decided.
    const before = await this.get(id);
    const escalated = before.state === "escalated" && !options.auto ? (await this.approvals(id)).find((a) => a.kind === "escalated" && a.decision === null) : undefined;
    // "Build's budget is spent: a person decides": a person who approves has decided the card goes on, so it goes on with a fresh budget.
    // Without one, the next Build reads the same spent budget and escalates again, and approving can never move the card.
    if (escalated && wanted === "approved" && budgetWasSpent(escalated.requested)) await this.log(id, "build.budget_reset", { reason: "a person approved the card past its spent budget" });
    // "The design budget is spent: a person decides": approving gives a fresh design budget; approving with design off also skips the designer agents for this card.
    // The rows are written with the move itself, so a decision that does not go through leaves neither. `design: "off"` is that approval's answer alone: at any other gate it is dropped.
    const atBudget = escalated !== undefined && wanted === "approved" && escalated.requested.escalation === "design_budget";
    if (response && "design" in response && !atBudget) {
      const { design: _dropped, ...rest } = response;
      response = Object.keys(rest).length > 0 ? rest : undefined;
    }
    // A person approving a stopped card with locked test files named has approved changing them: the scope check takes their change as approved from now on.
    // Only plain relative test paths; anything else is dropped. Written with the move, so a decision that does not go through leaves no unlock.
    const unlock = escalated && wanted === "approved" && Array.isArray(response?.unlockTests) ? unlockablePaths(response.unlockTests) : [];
    const unlockRows = unlock.length > 0 ? [{ kind: "tests.unlocked", payload: { files: unlock, by: "person" } }] : [];
    const designRows = atBudget ? [{ kind: "design.budget_reset", payload: { reason: "a person approved the card past its spent design budget" } }, ...(response?.design === "off" ? [{ kind: "design.card_off", payload: { reason: "a person turned design off for this card" } }] : [])] : [];
    // A person approving a plan made after Build already ran has decided the card builds that plan: its Build counts from a fresh budget.
    // Otherwise the runs spent on the old plan (and its bounces) escalate the new one before it starts, and the stronger model's one run is burnt.
    if (before.state === "awaiting_approval" && wanted === "approved" && !options.auto && (await this.events(id)).some((e) => e.kind === "stage.finished" && e.payload.stage === "implementing")) {
      await this.log(id, "build.budget_reset", { reason: "a person approved a new plan" });
    }
    // The design sign-off: what a person answered there (and what they left open) is ground truth, written once the decision has gone through.
    const signoff = before.state === "awaiting_design" && !options.auto ? (await this.approvals(id)).find((a) => a.kind === "awaiting_design" && a.decision === null) : undefined;
    // A person's approve at the card's budget gate grants one more ceiling's worth, written on the card before the held stage starts: not one free stage, and not unlimited.
    const held = escalated?.requested.taskCeiling as { spentUsd?: unknown } | undefined;
    const granted = escalated && wanted === "approved" && held && typeof held.spentUsd === "number" ? grantOf(this.budget.taskUsd, cardOf(before).ceiling, held.spentUsd, new Date()) : null;
    if (granted) {
      const card = cardOf(before);
      await this.store.updateTask(id, { card: { ...card, ceiling: { ...(card.ceiling ?? {}), grants: [...(card.ceiling?.grants ?? []), granted] } } });
      await this.log(id, "budget.granted", { usd: granted.usd, spentUsd: granted.spentUsd, ceilingUsd: limitOf(this.budget.taskUsd, { ...(cardOf(before).ceiling ?? {}), grants: [...(cardOf(before).ceiling?.grants ?? []), granted] }).limitUsd, by: "person" });
    }
    const record = [...designRows, ...unlockRows];
    const moved = await this.decideNow(id, wanted, reason, response, { ...options, ...(record.length > 0 ? { record } : {}) }).catch(async (error) => {
      // The decision did not go through (a stale gate): the grant goes with it.
      if (granted) await this.store.updateTask(id, { card: cardOf(before) });
      throw error;
    });
    if (signoff) await this.keepDesignSignoff(moved, signoff, wanted === "changes_requested" ? "sent_back" : wanted, reason);
    if (escalated) await this.keepEscalationTruth(moved, escalated.id);
    if (escalated) await this.confirmEscalationReason(id, escalated);
    return moved;
  }

  /** Merges a person's edits over the open gate's drafted review, under the lock that checks the gate is still the open one. `headSha`, `acknowledged` and a thread's own marks stay as drafted. */
  private async editReview(id: string, edits: ReviewEdits, gate: string | undefined): Promise<void> {
    await this.store.withTaskLock(id, async (_task, tx) => {
      const fresh = await tx.findOpenApproval(id);
      if (gate !== undefined && fresh?.id !== gate) throw new StaleGateError(id, fresh !== null);
      const actions = Array.isArray(fresh?.requested.actions) ? (fresh!.requested.actions as RequestedAction[]) : [];
      const at = actions.findIndex((a) => a.kind === "pr_review_post");
      if (!fresh || at < 0) throw new ReviewEditError("no_review_to_edit", "this gate carries no drafted review to edit");
      const drafted = actions[at]!.payload;
      const replies = Array.isArray(drafted.threadReplies) ? (drafted.threadReplies as Array<Record<string, unknown>>) : [];
      const payload: Record<string, unknown> = { ...drafted };
      if (edits.event !== undefined) payload.event = edits.event;
      if (edits.body !== undefined) payload.body = edits.body;
      if (edits.comments !== undefined) payload.comments = edits.comments.map((c) => ({ ...c, side: c.side ?? "RIGHT" }));
      if (edits.threadReplies !== undefined) {
        payload.threadReplies = edits.threadReplies.map((edit) => {
          const own = replies.find((r) => r.threadId === edit.threadId);
          if (!own) throw new ReviewEditError("unknown_thread", `the draft has no reply for thread ${edit.threadId}`);
          return { ...own, body: edit.body, resolve: edit.resolve };
        });
      }
      await tx.updateApprovalRequested(fresh, { ...fresh.requested, actions: actions.map((a, i) => (i === at ? { ...a, payload } : a)) });
    });
    await this.log(id, "review.edited", { parts: (["event", "body", "comments", "threadReplies"] as const).filter((part) => edits[part] !== undefined) });
  }

  private async decideNow(
    id: string,
    wanted: "approved" | "changes_requested" | "rejected" | "sent_back",
    reason?: string,
    response?: Record<string, unknown>,
    options: { approver?: string; auto?: boolean; gate?: string; record?: Extra["record"] } = {},
  ): Promise<TaskRow> {
    const { approver } = options;
    const named = options.gate !== undefined ? { gate: options.gate } : {};
    const decision: "approved" | "sent_back" | "rejected" = wanted === "changes_requested" ? "sent_back" : wanted;
    const task = await this.get(id);
    // A state that holds a stage or a gate answers a decision only while a gate is open: a watched card has nobody to answer.
    if (RUN_OR_GATE.has(task.state) && task.route === "feature" && (await this.runsAStage(task))) throw new TransitionError(task, { type: decision === "approved" ? "approved" : "sent_back" });
    if (decision === "rejected") return this.reject(task, reason, options.auto === true, options.gate);
    // The gate this decision closes, read before it moves: what a decision pack said about it is judged by what the person does here.
    const gate = this.truth && !options.auto ? (await this.approvals(id)).find((a) => a.decision === null) : undefined;
    const open = task.state === "awaiting_approval" ? (await this.approvals(id)).find((a) => a.kind === "awaiting_approval" && a.decision === null) : undefined;
    const outcome = open?.requested.outcome;
    // Keeping the card whole is a person's answer at a split gate and nowhere else: on any other gate the word is dropped, so it can never be recorded by riding on an ordinary approval.
    if (response && "keepWhole" in response && !(decision === "approved" && isSplitOutcome(outcome))) {
      const { keepWhole: _dropped, ...rest } = response;
      response = Object.keys(rest).length > 0 ? rest : undefined;
    }
    if (decision === "approved" && open && isSplitOutcome(outcome)) {
      if (options.auto === true) throw new SplitAutoApprovalError(id);
      if (response?.keepWhole !== true && outcome === "split_failed") throw new SplitNotValidError(id);
      // The same names a plan of the origin's risk needs, for the split and for keeping the card whole; a first name only waits on the gate.
      const names = await this.splitApprovers(id, task, approver);
      if (names.partial) return this.get(id);
      if (names.names.length > 1) response = { ...response, approvers: names.names };
      if (response?.keepWhole !== true) {
        return this.approveSplit(id, open, { ...(options.gate !== undefined ? { named: options.gate } : {}), ...(reason ? { reason } : {}), ...(approver ? { approver } : {}), ...(names.names.length > 1 ? { approvers: names.names } : {}), gate });
      }
      // Kept whole: the gate closes approved with the person's answer, and the plan stage runs again, which now plans without the size guard.
      const size = (open.requested.size ?? {}) as { estLoc?: unknown; planned?: unknown; by?: unknown; limit?: { hard?: unknown } };
      const lines = size.by === "plan" && typeof size.planned === "number" ? size.planned : size.estLoc;
      const kept = await this.dispatch(id, { type: "sent_back", from: "plan" }, { decision: { ...named, decision: "approved", reason, response: { keepWhole: true, ...(approver ? { approver } : {}), ...(names.names.length > 1 ? { approvers: names.names } : {}) } }, onlyFrom: new Set<TaskState>(["awaiting_approval"]) });
      await this.log(id, "size.overridden", { estLoc: typeof lines === "number" ? lines : 0, limit: typeof size.limit?.hard === "number" ? size.limit.hard : 0 });
      if (gate) await this.learnFromGate(id, gate, "approved", { keepWhole: true });
      return kept;
    }
    // The plan needs as many distinct names as its level asks (the repo's `plan.approvers`: one for every level by default), at least one from outside
    // the code owners on a high-risk plan whose owners CODEOWNERS names (never a model's word). The rule is computed under the task lock from
    // the gate as it is now (an edit that raised the risk is seen); the names so far are kept on the gate and the last one closes it. The level is
    // `requested.risk.level`: the higher of the machine's and a person's, never lower than the machine's.
    let answered = response;
    let guard: Extra["guard"];
    if (decision === "approved" && open && outcome === undefined) {
      await this.settleCoverage(id, response?.untestable);
      const ruleOf = (requested: Record<string, unknown>) => this.planRuleOf(task, requested);
      const prior = await this.store.withTaskLock(id, async (_task, tx) => {
        const fresh = await tx.findOpenApproval(id);
        if (options.gate !== undefined && fresh?.id !== options.gate) throw new StaleGateError(id, fresh !== null);
        if (!fresh || fresh.kind !== "awaiting_approval" || fresh.requested.outcome !== undefined) return null;
        const { rule, owners } = await ruleOf(fresh.requested);
        if (rule.needed <= 1) return { names: [] as string[], partial: false, needed: rule.needed };
        const names = Array.isArray(fresh.requested.approvers) ? fresh.requested.approvers.map(String) : [];
        if (!approver) throw new ApproverRequiredError(id, "plan", rule.needed);
        if (names.some((n) => sameName(n, approver))) throw new SameApproverError(id, approver);
        if (names.length + 1 < rule.needed) {
          await tx.updateApprovalRequested(fresh, { ...fresh.requested, approvers: [...names, approver] });
          return { names, partial: true, needed: rule.needed };
        }
        if (rule.outside === "required" && !outsideSatisfied([...names, approver], owners)) throw new OutsideApproverRequiredError(id, approver);
        return { names, partial: false, needed: rule.needed };
      });
      if (prior?.partial) {
        await this.log(id, "approval.partial", { approver, needed: prior.needed, have: prior.names.length + 1 });
        return this.get(id);
      }
      if (prior && prior.needed > 1) answered = { ...response, approvers: [...prior.names, approver!] };
      // Checked once more under the lock that closes the gate: an edit that raised the risk since cannot be approved past.
      guard = async (gate) => {
        if (!gate || gate.kind !== "awaiting_approval" || gate.requested.outcome !== undefined) return;
        const { rule, owners } = await ruleOf(gate.requested);
        if (rule.needed <= 1) return;
        const names = Array.isArray(answered?.approvers) ? answered.approvers.map(String) : approver ? [approver] : [];
        if (names.length < rule.needed) throw new ApproverRequiredError(id, "plan", rule.needed);
        if (rule.outside === "required" && !outsideSatisfied(names, owners)) throw new OutsideApproverRequiredError(id, names.at(-1) ?? "");
      };
    }
    // The release question (the watch asks it after readiness): a High-risk card ships, when the repo asks two people of a High-risk plan, only on the word
    // of someone who is none of the plan's approvers. The gate's release owners are checked only for an approval read on GitHub: the board is the harness owner's. Nothing a model wrote picks them.
    const release = task.state === "awaiting_ship" && task.route !== "review" ? (await this.approvals(id)).find((a) => a.kind === "awaiting_ship" && a.decision === null && a.requested.gate === "ship_approval") : undefined;
    if (release && decision === "sent_back") throw new TransitionError(task, { type: "sent_back" });
    if (release && decision === "approved") {
      await this.checkReleaseApprover(task, release, approver, "board");
      if (typeof release.requested.head === "string") answered = { ...answered, head: release.requested.head };
    }
    if (approver) answered = { ...answered, approver };
    const record = { ...named, decision, reason, ...(answered ? { response: answered } : {}) };
    if (decision === "approved" && outcome === "conversation") {
      // One tap: the reply is posted where the card came from and the conversation ends closed, not archived. The close runs under
      // the row lock, so only the request that closed the gate goes on to post.
      await this.dispatch(id, { type: "replied" }, { decision: record, onlyFrom: new Set<TaskState>(["awaiting_approval"]) });
      await this.log(id, "task.reply", { body: String(open!.requested.reply ?? ""), by: "person" });
      if (gate) await this.learnFromGate(id, gate, decision, response);
      return this.get(id);
    }
    if (decision === "approved" && outcome === "archive") {
      // Out of scope here, but the Jira project has another repository: the card moves there and triage runs again (GR-1545).
      const rerouted = await this.rerouteOutOfScope(task, open!, record, reason);
      if (rerouted) {
        if (gate) await this.learnFromGate(id, gate, decision, response);
        return rerouted;
      }
      // One click: an archive is final and neither plans nor posts.
      const archived = await this.archive(id, TRIAGE_ARCHIVE[String(open!.requested.archiveReason)] ?? "rejected", { decision: record });
      if (gate) await this.learnFromGate(id, gate, decision, response);
      return (await this.store.getTask(id)) ?? archived;
    }
    // A gate that carries triage's outcome came from triage; any other open approval is the plan stage's.
    // The watch's release question says so on its approval; the preview gate (and a gate stored before this wave) has no such word.
    const shipGate = task.state === "awaiting_ship" && (await this.approvals(id)).find((a) => a.kind === "awaiting_ship" && a.decision === null)?.requested.gate === "ship_approval" ? ({ gate: "ship_approval" } as const) : {};
    const note = reason?.trim() ? { note: true } : {};
    const event: PipelineEvent = decision === "approved" ? { type: "approved", ...shipGate } : { type: "sent_back", from: outcome === undefined || isSplitOutcome(outcome) ? "plan" : "triage", ...shipGate, ...note };
    const moved = await this.dispatch(id, event, { decision: record, ...(options.auto ? { clock: true } : {}), ...(guard ? { guard } : {}), ...(options.record ? { record: options.record } : {}) });
    if (decision === "approved" && open && outcome === undefined) await this.keepGroundTruth(moved, open.id);
    // A split gate sent back leaves no half-made children behind: they were never started and are not wanted.
    if (decision === "sent_back" && open && isSplitOutcome(outcome)) await this.archiveSplitLeftovers(id, open);
    if (gate) await this.learnFromGate(id, gate, decision, response);
    return moved;
  }

  /** A plan gate is approved only when every criterion has a scenario or a person excused it: Build's entry contract refuses the rest, so the approval would
   *  bounce the card to the planner and ask for a second approval. The criteria the person names on this approval are excused (kept on the gate's coverage report
   *  and listed in its flags, which Verify and the board read); any other gap refuses the approval. */
  private async settleCoverage(id: string, excusing: unknown): Promise<void> {
    const named = Array.isArray(excusing) ? excusing.map(String) : [];
    await this.store.withTaskLock(id, async (_task, tx) => {
      const gate = await tx.findOpenApproval(id);
      if (!gate || gate.kind !== "awaiting_approval" || gate.requested.outcome !== undefined) return;
      const report = objectOf(gate.requested.coverageReport);
      if (!report) return;
      const strings = (value: unknown): string[] => (Array.isArray(value) ? value.map(String) : []);
      const excused = strings(report.untestable);
      const openGaps = strings(report.gaps).filter((g) => !excused.includes(g));
      if (openGaps.length === 0) return;
      const left = openGaps.filter((g) => !named.includes(g));
      if (left.length > 0) throw new CoverageGapsError(id, left);
      const text = new Map(criteriaOf(strings(gate.requested.criteria)).map((c) => [c.id, c.text] as const));
      const planned = Plan.safeParse(gate.requested.plan);
      if (planned.success) for (const c of planned.data.acceptance_criteria) text.set(c.id, c.text);
      const now = openGaps.map((g) => `${g} (${text.get(g) ?? g})`);
      await tx.updateApprovalRequested(gate, {
        ...gate.requested,
        coverageReport: { ...report, untestable: [...excused, ...openGaps], open: strings(report.open).filter((o) => !openGaps.some((g) => o.startsWith(`${g} has no scenario`))) },
        flagged: [...strings(gate.requested.flagged), `coverage: excused as untestable by the approver, not covered: ${now.join(", ")}`],
      });
    });
  }

  /** What the outside-approver rule reads for a gate: CODEOWNERS' owners for the map's change and test files and the plan's step files. Never a model's owners. */
  /** Who may approve a gate of this risk, from the repo's `plan.approvers` and (for high) the owners of the files the gate names; the level is `requested.risk.level`. */
  private async planRuleOf(task: TaskRow, requested: Record<string, unknown>): Promise<{ rule: ReturnType<typeof approvalRule>; owners: string[] }> {
    const configured = (await this.policyFor(task.repoPath)).factory.plan.approvers;
    const lv = (requested.risk as { level?: unknown } | undefined)?.level;
    // The higher of the gate's grade and the card's own: a record corrected after the gate was written still counts.
    const graded = maxRisk((typeof lv === "string" ? lv : "none") as Risk, (task.record?.risk ?? "none") as Risk);
    const level: Risk = graded === "high" || graded === "medium" ? graded : "low";
    let owners: OwnersState = level === "high" ? await this.ruleOwnersOf(task.repoPath, requested) : { state: "skipped" };
    // CODEOWNERS could not be read just now: the owners the gate was opened with (the machine's own reading, kept on the gate) still hold,
    // so a lookup that fails at the moment of approval does not switch the condition off.
    const kept = requested.ruleOwners as { state?: unknown; owners?: unknown } | undefined;
    if (owners.state === "not_checked" && kept?.state === "ok" && Array.isArray(kept.owners) && kept.owners.length > 0) owners = { state: "ok", owners: kept.owners.map(String) };
    return { rule: approvalRule(level, configured, owners), owners: owners.state === "ok" ? owners.owners : [] };
  }

  /** The approvers of a split gate (to split, or to keep the card whole): the same rule a plan of the origin's risk has, taken under the task lock; the names so far are kept on the gate and the last one closes it. */
  private async splitApprovers(id: string, task: TaskRow, approver: string | undefined): Promise<{ partial: true } | { partial: false; names: string[] }> {
    const outcome = await this.store.withTaskLock(id, async (_task, tx) => {
      const fresh = await tx.findOpenApproval(id);
      if (!fresh || fresh.kind !== "awaiting_approval" || !isSplitOutcome(fresh.requested.outcome)) return { partial: false as const, names: [] as string[], needed: 1 };
      const { rule, owners } = await this.planRuleOf(task, fresh.requested);
      if (rule.needed <= 1) return { partial: false as const, names: [] as string[], needed: 1 };
      const names = Array.isArray(fresh.requested.approvers) ? fresh.requested.approvers.map(String) : [];
      if (!approver) throw new ApproverRequiredError(id, "plan", rule.needed);
      if (names.some((n) => sameName(n, approver))) throw new SameApproverError(id, approver);
      if (names.length + 1 < rule.needed) {
        await tx.updateApprovalRequested(fresh, { ...fresh.requested, approvers: [...names, approver] });
        return { partial: true as const, names, needed: rule.needed };
      }
      if (rule.outside === "required" && !outsideSatisfied([...names, approver], owners)) throw new OutsideApproverRequiredError(id, approver);
      return { partial: false as const, names: [...names, approver], needed: rule.needed };
    });
    if (outcome.partial) {
      await this.log(id, "approval.partial", { approver, needed: outcome.needed, have: outcome.names.length + 1 });
      return { partial: true };
    }
    return outcome;
  }

  private async ruleOwnersOf(repoPath: string | null, requested: Record<string, unknown>): Promise<OwnersState> {
    if (!repoPath || !this.owners) return ownersStateOf(null);
    const map = CodeMapAnswer.safeParse(requested.map);
    const plan = Plan.safeParse(requested.plan);
    const slices = Array.isArray(requested.slices) ? requested.slices : [];
    const stepFiles = plan.success ? plan.data.steps.flatMap((st) => st.files ?? st.touchpoints) : slices.flatMap((sl) => (Array.isArray((sl as { touchpoints?: unknown }).touchpoints) ? ((sl as { touchpoints: unknown[] }).touchpoints.map(String)) : []));
    const found = await this.owners(repoPath, ruleFiles(map.success ? map.data : null, stepFiles)).catch((): "failed" => "failed");
    return ownersStateOf(found);
  }

  /** How an approval of a split would be made now: child tickets when the tracker port knows the card's ticket, else child cards. */
  async splitVia(task: TaskRow): Promise<"cards" | "tickets"> {
    return (await this.splitTickets?.knows(task).catch(() => null)) ? "tickets" : "cards";
  }

  /** A person approved the split the gate shows: the children are made (cards once each, under `split:<origin>:<n>`; or tickets through the port), then the origin ends `split`.
   *  Checked first against the repository's limits as they are now and against the way of splitting the gate was opened for. A failure midway archives nothing; the next approval goes on from the keys. */
  private async approveSplit(id: string, open: ApprovalRow, how: { reason?: string; approver?: string; approvers?: string[]; named?: string; gate: ApprovalRow | undefined }): Promise<TaskRow> {
    const task = await this.get(id);
    // A source that the safety screen holds now makes no child: neither a card nor a ticket in the tracker.
    await this.refuseHeld(task.source);
    const proposed = (open.requested.split ?? {}) as { children?: unknown; via?: unknown };
    const parsed = z.array(SplitChild).safeParse(proposed.children);
    if (!parsed.success) throw new SplitNotValidError(id);
    // A split across repositories names its parts' checkouts on the gate, as the machine resolved them: never a path a model wrote.
    const repos = z.array(z.object({ slug: z.string(), path: z.string().nullable() })).catch([]).parse((proposed as { repos?: unknown }).repos ?? []);
    const slugs = repos.map((r) => r.slug);
    // A part the decomposer left without a repository goes where its files are, else to this card's own (GATHERAPP-4): never by default to this card's.
    const children = inferChildRepos(parsed.data, slugs, repos.find((r) => r.path === task.repoPath)?.slug ?? null);
    const limits = sizeLimits((await this.policyFor(task.repoPath)).factory.size);
    const facts = splitFacts(children, { criteria: criteriaOf(task.criteria) }, { hard: limits.hard, maxChildren: limits.maxChildren });
    if (facts.issues.length > 0 || (repos.length > 0 && validateChildRepos(children, slugs).length > 0)) throw new SplitNotValidError(id);
    const via = repos.length > 0 ? "cards" : await this.splitVia(task);
    if (proposed.via !== via) throw new SplitChangedError(id, String(proposed.via), via);
    const kids = facts.children;
    const record = { decision: "approved" as const, ...(how.named !== undefined ? { gate: how.named } : {}), ...(how.reason ? { reason: how.reason } : {}), response: { ...(how.approver ? { approver: how.approver } : {}), ...(how.approvers ? { approvers: how.approvers } : {}) } };
    // A child is never riskier than the gate's own level allows to fall: its floor is the origin's risk.
    const gateRisk = (open.requested.risk ?? {}) as { level?: unknown; machine?: unknown };
    const floor: "low" | "medium" | "high" = gateRisk.level === "high" || gateRisk.machine === "high" ? "high" : gateRisk.level === "medium" || gateRisk.machine === "medium" ? "medium" : "low";
    if (via === "tickets") {
      await this.splitTickets!.create(task, kids, open.id, floor);
      await this.log(id, "card.split", { children: kids.length, via: "tickets" });
      await this.archive(id, "split", { onlyFrom: new Set<TaskState>(["awaiting_approval"]), decision: record });
      if (how.gate) await this.learnFromGate(id, how.gate, "approved", {});
      return this.get(id);
    }
    const made = new Map<number, string>();
    const waitsForClone = new Set<number>();
    const topological = kids.map((_, i) => i).sort((a, b) => kids[a]!.order - kids[b]!.order || a - b);
    for (const i of topological) {
      const kid = kids[i]!;
      const n = i + 1;
      const files = kid.files_hint.length > 0 ? `\n\nFiles:\n${kid.files_hint.map((f) => `- ${f}`).join("\n")}` : "";
      const own = kid.repo ? repos.find((r) => r.slug === childRepoOf(kid, slugs)) : undefined;
      const repoPath = kid.repo ? (own?.path ?? null) : task.repoPath;
      const clone = kid.repo && !repoPath ? `\n\nThis part changes ${own?.slug ?? kid.repo}. The machine has no checkout of it: clone ${own?.slug ?? kid.repo}, then start this card.` : "";
      if (kid.repo && !repoPath) waitsForClone.add(i);
      const { task: child, created } = await this.createTaskOnce(
        {
          title: kid.title,
          description: `Part ${n} of ${kids.length} of card ${id.slice(0, 8)}${own ? `, in ${own.slug}` : ""}.\n\n${kid.goal}${files}${clone}\n\n${splitOutline(kids, n).join("\n")}`,
          criteria: kid.acceptance_criteria,
          repoPath,
          stages: task.stages,
          noJiraDetection: true,
          // A child of an untrusted card (a stranger's, or a released one) carries text from it. The child runs untrusted too, though it has no ticket of its own.
          ...(trustOf(task) === "untrusted" ? { source: { kind: "luna" as const, by: "person" as const, untrustedOrigin: true } } : {}),
          originMachine: "automation",
          hints: { size: sizeBucketOf(kid.est_loc) },
          stack: { audience: cardOf(task).audience ?? cardOf(task).sources, splitFrom: id, splitPart: { n, of: kids.length }, dependsOn: kid.depends_on.map((p) => made.get(p - 1)).filter((x): x is string => x !== undefined), startWhenReady: true, riskFloor: floor },
        },
        `split:${open.id}:${n}`,
      );
      made.set(i, child.id);
      if (created) await this.log(child.id, "card.child", { of: id, n, total: kids.length });
    }
    const ids = kids.map((_, i) => made.get(i)!);
    await this.store.updateTask(id, { card: { ...cardOf(task), splitInto: ids } });
    await this.log(id, "card.split", { children: kids.length, via: "cards" });
    await this.archive(id, "split", { onlyFrom: new Set<TaskState>(["awaiting_approval"]), decision: record });
    if (how.gate) await this.learnFromGate(id, how.gate, "approved", {});
    // The children with nothing to wait for start now; the others stay drafts that start when ready.
    for (const [i, child] of ids.entries()) {
      const row = await this.get(child);
      // A part in a repository with no checkout waits for a person to clone it.
      if ((cardOf(row).dependsOn ?? []).length > 0 || waitsForClone.has(i)) continue;
      await this.start(child).catch((error: unknown) => console.error(`could not start part ${child} of ${id}`, error));
    }
    return this.get(id);
  }

  /** The children a split gate made before it was sent back or rejected (keys `split:<gate>:<n>`): still drafts, never started, archived with fixed words. */
  private async archiveSplitLeftovers(originId: string, gate: ApprovalRow): Promise<void> {
    for (let n = 1; n <= 20; n++) {
      const child = await this.store.taskByKey(`split:${gate.id}:${n}`);
      if (!child || child.state !== "draft") continue;
      await this.archive(child.id, "rejected", { onlyFrom: new Set<TaskState>(["draft"]), decision: { decision: "rejected", reason: "the split it came from was not approved: this part is not made" } }).catch((error: unknown) => console.warn(`could not archive part ${child.id} of ${originId}`, error));
    }
  }

  /** A rejection: the plan gate's alone (an open plan, not triage's outcome and not a later gate). The card is archived with reason `rejected`, the comment kept. */
  private async reject(task: TaskRow, reason: string | undefined, auto: boolean, gate?: string): Promise<TaskRow> {
    const gateKind = task.state === "awaiting_approval" || (task.state === "awaiting_ship" && task.route !== "review") || (task.state === "awaiting_setup" && task.route === "config") ? task.state : null;
    const open = gateKind ? (await this.approvals(task.id)).find((a) => a.kind === gateKind && a.decision === null) : undefined;
    // The plan gate, or the watch's release question; the preview gate and every other gate are not rejectable.
    if (!open || auto || (open.requested.outcome !== undefined && !isSplitOutcome(open.requested.outcome)) || (gateKind === "awaiting_ship" && open.requested.gate !== "ship_approval")) throw new RejectNotAllowedError(task.id, task.state);
    const record = { decision: "rejected" as const, ...(reason ? { reason } : {}), ...(gate !== undefined ? { gate } : {}) };
    const archived = await this.archive(task.id, "rejected", { onlyFrom: new Set<TaskState>([gateKind!]), decision: record });
    if (isSplitOutcome(open.requested.outcome)) await this.archiveSplitLeftovers(task.id, open);
    if (this.truth) await this.learnFromGate(task.id, open, "sent_back");
    // The release question opens only when the checklist passes: rejecting it overrides a ready PR. Ids only; the retro counts it.
    if (gateKind === "awaiting_ship") await this.log(task.id, "ship.override", { kind: "rejected_ready", items: [] });
    return archived;
  }

  /** `decision.truth` on the task's activity: which decision record a later fact settled, and by what (ids only). */
  async logDecisionTruth(taskId: string, fact: { pack: PackId; recordId: string; source: string }): Promise<void> {
    await this.log(taskId, "decision.truth", fact);
  }

  /** What a person's decision at a gate says about the decisions the gate carried: the plan's three checks (an
   *  approval untouched confirms them, an edit of their subject or a send-back contradicts), the findings a
   *  shipped pack still held, the retro's worth. Never throws: a truth is a bonus, not part of the decision. */
  private async learnFromGate(taskId: string, gate: ApprovalRow, decision: "approved" | "sent_back", response?: Record<string, unknown>): Promise<void> {
    const truth = this.truth;
    if (!truth) return;
    try {
      const requested = gate.requested as { decisions?: Record<string, unknown>; outcome?: unknown; revisions?: unknown; rules?: unknown };
      const ids = requested.decisions ?? {};
      const task = await this.get(taskId);
      const recordId = task.classification?.recordId;
      const edited = new Set((task.record?.editedFields ?? []).flatMap((f) => (f === "kind" ? ["kind"] : f === "typeOfWork" ? ["type_of_work"] : f === "size" ? ["size"] : f === "riskPrelim" ? ["risk_prelim"] : [])));
      // A field the council settled is not a person's reading either, even when it re-read above its bar: only what a person saw and let stand confirms.
      const settledByCouncil = (task.record?.qa ?? []).flatMap((q) => (q.by === "council" && q.field ? ((QUESTIONS_OF as Record<string, string[]>)[q.field] ?? []) : []));
      const skipped = new Set([...edited, ...settledByCouncil]);
      const edits = task.record ? triageEditTruth(task.record) : {};
      if (gate.kind === "awaiting_approval" && recordId && (requested.outcome === "conversation" || requested.outcome === "archive")) {
        await truth.learned({ pack: "triage_signals", recordId, label: { ...edits, ...triageOutcomeTruth(requested.outcome, decision) }, kind: "person", source: decision === "sent_back" ? "triage_sent_back" : "triage_outcome_approved", taskId });
      } else if (gate.kind === "awaiting_approval" && requested.outcome === undefined && recordId && decision === "approved" && task.classification) {
        // An approval that left the signals alone confirms the ones the machine acted on; a correction stands in for its own question.
        const policy = await this.policyFor(task.repoPath);
        const verdicts = triageVerdicts(task.classification, policy.factory.triage, { ...(policy.decisions.triage_signals ? { overrides: policy.decisions.triage_signals } : {}) });
        await truth.learned({ pack: "triage_signals", recordId, label: { ...triageConfirmTruth(task.classification, verdicts, skipped), ...edits }, kind: "person", source: "plan_approved", taskId });
      }
      if (gate.kind === "awaiting_approval" && isSplitOutcome(requested.outcome)) {
        // A split approved as proposed confirms split_check; sent back, rejected or kept whole contradicts it.
        const recordId = ids.split_check;
        if (typeof recordId === "string") {
          const kept = response?.keepWhole === true;
          const confirmed = decision === "approved" && !kept;
          const answer = await truth.answerOf("split_check", recordId);
          const label = answer ? planTruth(PACKS.split_check, answer, confirmed ? "confirmed" : "contradicted") : null;
          if (label) await truth.learned({ pack: "split_check", recordId, label, kind: "person", source: confirmed ? "split_approved" : kept ? "split_kept_whole" : "split_sent_back", taskId });
        }
      } else if (gate.kind === "awaiting_approval" && requested.outcome === undefined) {
        const touched = new Set((Array.isArray(requested.revisions) ? requested.revisions : []).flatMap((r) => Object.keys((r as { after?: object }).after ?? {})));
        const subject: Record<string, string[]> = { coverage_check: ["cases"], plan_check: ["brief", "criteria", "assumptions", "slices", "rollback"], risk_score: ["risk"] };
        for (const [pack, keys] of Object.entries(subject)) {
          const recordId = ids[pack];
          if (typeof recordId !== "string") continue;
          const answer = await truth.answerOf(pack as PackId, recordId);
          const contradicted = decision === "sent_back" || keys.some((key) => touched.has(key));
          const label = answer ? planTruth(PACKS[pack as "coverage_check" | "plan_check" | "risk_score"], answer, contradicted ? "contradicted" : "confirmed") : null;
          if (label) await truth.learned({ pack: pack as PackId, recordId, label, kind: "person", source: decision === "sent_back" ? "plan_sent_back" : contradicted ? "plan_edited" : "plan_approved", taskId });
        }
      } else if (gate.kind === "awaiting_ship" && decision === "approved" && Array.isArray(ids.finding_classify)) {
        for (const recordId of ids.finding_classify) if (typeof recordId === "string") await truth.learned({ pack: "finding_classify", recordId, label: findingTruth(), kind: "person", source: "ship_approved", taskId });
      } else if (gate.kind === "reviewing_memory" && typeof ids.worth_learning === "string" && requested.rules && typeof requested.rules === "object") {
        const kept = decision === "approved" && response?.applyRules !== false;
        await truth.learned({ pack: "worth_learning", recordId: ids.worth_learning, label: worthLearningTruth(kept), kind: "person", source: kept ? "retro_approved" : "retro_closed", taskId });
      }
    } catch (error) {
      console.warn(`decision truth: gate ${gate.kind} of task ${taskId}: ${error instanceof Error ? error.message : String(error)}`);
    }
  }

  /** Writes the plan gate that was just approved as ground truth; whatever goes wrong is an event, never an error. */
  private async keepGroundTruth(task: TaskRow, approvalId: string): Promise<void> {
    if (!this.groundTruth || !(await this.truthKept(task))) return;
    try {
      const approval = (await this.approvals(task.id)).find((a) => a.id === approvalId);
      if (!approval || approval.decision !== "approved") return;
      await this.log(task.id, "ground_truth.written", { path: await this.groundTruth(task, approval) });
    } catch (error) {
      await this.log(task.id, "ground_truth.failed", { error: error instanceof Error ? error.message : String(error) }).catch(() => {});
    }
  }

  /** A person resumed the card and never corrected the reason the machine decided: that confirms it, as an outcome (a later correction, or a correction already made, outranks it). Never throws. */
  private async confirmEscalationReason(id: string, gate: ApprovalRow): Promise<void> {
    try {
      if (!this.truth) return;
      const decided = objectOf(gate.requested.escalationDecision);
      if (typeof decided?.recordId !== "string" || typeof decided.reason !== "string") return;
      if ((await this.events(id)).some((e) => e.kind === "escalation.corrected" && e.payload.approval === gate.id)) return;
      const derived = escalationResumedTruth(decided.reason);
      await this.truth.learned({ pack: "escalation_reason", recordId: decided.recordId, label: derived.label, kind: derived.kind, source: derived.source, taskId: id });
    } catch {
      // Ground truth never blocks a resume.
    }
  }

  /** Records what a person did on the branch after an escalation (commits since, names and line counts) beside the decision, with the reason they corrected it to. */
  private async keepEscalationTruth(task: TaskRow, approvalId: string): Promise<void> {
    if (!this.escalationTruth || !(await this.truthKept(task))) return;
    try {
      const approval = (await this.approvals(task.id)).find((a) => a.id === approvalId);
      if (!approval) return;
      const corrected = (await this.events(task.id)).findLast((e) => e.kind === "escalation.corrected" && e.payload.approval === approvalId)?.payload.to;
      const since = approval.requested.headSha;
      const commits = task.worktreePath && this.commitsSince && typeof since === "string" && /^[0-9a-f]{7,64}$/.test(since) ? await this.commitsSince(task.worktreePath, since).catch((): CommitFact[] => []) : [];
      await this.log(task.id, "ground_truth.written", { path: await this.escalationTruth(task, approval, commits, typeof corrected === "string" ? corrected : null) });
    } catch (error) {
      await this.log(task.id, "ground_truth.failed", { error: error instanceof Error ? error.message : String(error) }).catch(() => {});
    }
  }

  /** A person corrects the reason Build's escalation was decided with (the enum only). The correction labels the `escalation_reason` record; it never moves a card that already waits for a person. */
  async correctEscalationReason(id: string, reason: string): Promise<TaskRow> {
    const task = await this.get(id);
    const gate = task.state === "escalated" ? (await this.approvals(id)).find((a) => a.kind === "escalated" && a.decision === null) : undefined;
    if (!gate) throw new NoEscalationToCorrectError(id);
    if (!(DECIDED_REASONS as readonly string[]).includes(reason)) throw new InvalidEscalationReasonError();
    const decided = objectOf(gate.requested.escalationDecision);
    await this.log(id, "escalation.corrected", { from: typeof decided?.reason === "string" ? decided.reason : null, to: reason, approval: gate.id });
    if (this.truth && typeof decided?.recordId === "string") await this.truth.learned({ pack: "escalation_reason", recordId: decided.recordId, label: { reason: { choice: reason } }, kind: "person", source: "escalation_correction", taskId: id });
    return task;
  }

  /** Stops the running (or merely queued) stage and waits for you. */
  async abort(id: string): Promise<TaskRow> {
    // The notch's Stop at a gate ends the run there (RFC 0004); a board task at a gate is a 409, as always.
    const before = await this.get(id);
    if (before.source?.kind === "notch" && before.state.startsWith("awaiting_")) {
      return this.dispatch(id, { type: "stop" }, { decision: { decision: "sent_back", reason: "stopped" } });
    }
    // A state that holds a stage or a gate is aborted only while it runs a stage: with an open approval it is a gate, a 409 like any other.
    if (RUN_OR_GATE.has(before.state) && !(await this.runsAStage(before))) throw new TransitionError(before, { type: "abort" });
    const task = await this.dispatch(id, { type: "abort" });
    this.loops.get(id)?.abort();
    await this.store.updateTask(id, { queued: false });
    clearTimeout(this.resumeTimers.get(id));
    this.resumeTimers.delete(id);
    // The task reads "escalated" from here on, but the stage is still dying: its container
    // being killed, its run recorded, its worktree reset. Return once that is over, so a
    // retry or a delete that follows this call never shares the worktree with a live container.
    if (!(await this.untilLoopEnds(id, ABORT_WIND_DOWN_MS))) return task;
    return (await this.store.getTask(id)) ?? task;
  }

  /** Ends the task as archived, with a reason, from any state that has not ended (or only from
   *  `onlyFrom`, for a caller that decided on a listed row). The row ends first, under its lock;
   *  a running stage is then stopped and waited out; only then do the close steps run, so the
   *  worktree is never removed under a container that still has it. */
  async archive(id: string, reason: ArchiveReason, options: { onlyFrom?: ReadonlySet<TaskState>; decision?: DecisionRecord } = {}): Promise<TaskRow> {
    const step = await this.apply(id, { type: "archive", reason }, { onlyFrom: options.onlyFrom, ...(options.decision ? { decision: options.decision } : {}) });
    this.loops.get(id)?.abort();
    await this.store.updateTask(id, { queued: false });
    clearTimeout(this.resumeTimers.get(id));
    this.resumeTimers.delete(id);
    await this.untilLoopEnds(id, ABORT_WIND_DOWN_MS);
    if (step.effect.kind === "done") await this.close(id);
    return this.get(id);
  }

  /** True once id's stage loop has let go of its slot, false if it has not within `ms`. */
  private async untilLoopEnds(id: string, ms: number): Promise<boolean> {
    const deadline = Date.now() + ms;
    while (this.loops.has(id)) {
      if (Date.now() >= deadline) return false;
      await new Promise((resolve) => setTimeout(resolve, 20));
    }
    return true;
  }

  /** Stops every running stage (killing its container) and waits for them to wind down, so a
   *  normal Ctrl+C does not leave a container or a dirty worktree running unseen. Under the
   *  `requeue` policy the tasks go back to the queue, state kept, and recover() re-runs the
   *  stage on the next boot; under `escalate` they wait for you, as an abort does. */
  async shutdown(): Promise<void> {
    this.stopping = true;
    this.stopSupervisor();
    const ids = [...this.loops.keys()];
    await Promise.all(
      ids.map((id) =>
        (this.restartPolicy === "requeue" ? this.park(id) : this.abort(id)).catch((error: unknown) =>
          console.error(`could not stop task ${id} on shutdown`, error),
        ),
      ),
    );
    const deadline = Date.now() + 5000;
    while (this.loops.size > 0 && Date.now() < deadline) {
      await new Promise((resolve) => setTimeout(resolve, 50));
    }
  }

  /** Back to the queue with its state kept: the stage is cut short (its run ends `aborted`, the
   *  worktree reset as any failed attempt's is) and runs again from the top on the next boot. */
  private async park(id: string): Promise<void> {
    await this.enqueue(id);
    await this.log(id, "task.parked", { reason: "machine shutting down; the stage re-runs on the next boot" });
    this.loops.get(id)?.abort();
  }

  /** Epoch ms until which some credential's claims are held because a stage hit its usage limit
   *  (the latest such time); null when every window is open. */
  get latchedUntil(): number | null {
    const open = this.openLatches();
    return open.length > 0 ? Math.max(...open.map(([, until]) => until)) : null;
  }

  /** The credentials whose window is latched right now, with until when. */
  private openLatches(): Array<[CredentialOwner, number]> {
    const now = Date.now();
    return [...this.latches].filter(([, until]) => until > now);
  }

  /** Holds `owner`'s queued work until `until`, or longer if it is already held longer. */
  private latch(owner: CredentialOwner, until: number): void {
    if (until > Date.now()) this.latches.set(owner, Math.max(this.latches.get(owner) ?? 0, until));
  }

  /** The window `id` paused on is open again; with no record of which (it paused before a
   *  restart and was never seen paused since), every window is. */
  private unlatch(id: string): void {
    const owner = this.pausedOn.get(id);
    this.pausedOn.delete(id);
    if (owner) this.latches.delete(owner);
    else this.latches.clear();
  }

  /** The engine `stage` would run on for `task` right now, picked as the pack runner picks it;
   *  null for a stage that runs no pack. */
  private async engineFor(row: TaskRow, stage: TaskState): Promise<EngineId | null> {
    const pack = packForState(stage);
    if (!pack) return null;
    const task = await this.equipped(row);
    const { engines } = await this.policies.for(task.repoPath);
    return (await pickEngine(this.credentials, PACKS[pack], task.stages ?? null, engines ?? null, task.repoPath)).engine;
  }

  /** The task as its stages read it: with its recipe's text, and the engine the recipe names under the task's own choices; and, when `reads` (the triage and plan stages), its comments, labels and what a person set. */
  private async equipped(task: TaskRow, { reads = false }: { reads?: boolean } = {}): Promise<TaskRow> {
    const recipe = (await this.recipes?.of(task.id).catch((error: unknown) => (console.warn(`could not read the recipe of task ${task.id}`, error), null))) ?? null;
    const hints = (reads ? await this.hints?.of(task.id).catch((error: unknown) => (console.warn(`could not read the comments of task ${task.id}`, error), null)) : null) ?? null;
    return {
      ...task,
      ...(recipe ? { recipe: { name: recipe.name, text: recipeText(recipe, task) }, stages: { ...recipeStages(recipe), ...task.stages } } : {}),
      ...(hints ? { hints } : {}),
    };
  }

  /** Whose window `stage` would spend for `task`. A stage with no pack of its own counts as
   *  Claude's, as every stage did before engines: the loop goes on to the next Claude stage. */
  private async ownerFor(task: TaskRow, stage: TaskState): Promise<CredentialOwner> {
    const engine = await this.engineFor(task, stage);
    return engine ? credentialOwner(engine) : "claude";
  }

  /** Whose window the latest run of `stage` spent: the engine it started on, else the one it would pick. */
  private async spentOn(task: TaskRow, stage: TaskState): Promise<{ owner: CredentialOwner; engine: EngineId | null }> {
    const run = (await this.store.listStageRuns(task.id)).findLast((r) => r.stage === stage);
    const engine = run?.engine ?? (await this.engineFor(task, stage));
    return { owner: engine ? credentialOwner(engine) : "claude", engine };
  }

  /** After `stage` hit a usage limit: the pack's next fallback engine, or the other family's stand-in, that has not run it this time,
   *  whose window is open and whose credential this machine has, else null. A pinned engine (task or luna.yaml) swaps too, and the reason says so. When there is one,
   *  the window just hit is latched here (the pause does it otherwise), so the queue waits on it. */
  private async fallbackAfterLimit(id: string, stage: TaskState, tried: Set<EngineId>, resetsAt: unknown): Promise<{ engine: EngineId; reason: string } | null> {
    const pack = packForState(stage);
    if (!pack) return null;
    const task = await this.get(id);
    const { owner, engine } = await this.spentOn(task, stage);
    if (!engine) return null;
    tried.add(engine);
    const held = new Set([owner, ...this.openLatches().map(([latched]) => latched)]);
    let next: EngineId | null = null;
    for (const candidate of limitCandidates(PACKS[pack], tried)) {
      if (held.has(credentialOwner(candidate))) continue;
      if ((await this.credentials.check(candidate, { repo: task.repoPath })).available) {
        next = candidate;
        break;
      }
    }
    if (!next) return null;
    const at = resetSeconds(resetsAt);
    this.latch(owner, at !== null ? at * 1000 + RESUME_MARGIN_MS : Date.now() + LATCH_FALLBACK_MS);
    const until = this.latches.get(owner);
    await this.log(id, "usage.latched", { owner, engine, until: until ? new Date(until).toISOString() : null });
    return { engine: next, reason: await this.swapReason(task, pack, engine, next, "fallback after") };
  }

  /** Why a run moved off `engine`: a pinned engine (task or luna.yaml) is named as pinned. */
  private async swapReason(task: TaskRow, pack: PackId, engine: EngineId, next: EngineId, plain: "fallback after" | "limit"): Promise<string> {
    const { engines } = await this.policies.for(task.repoPath);
    const pinned = ((await this.equipped(task)).stages?.[pack] ?? engines?.[pack]) === engine;
    if (pinned) return `pinned ${engine} is at its usage limit; ran on ${next}`;
    return plain === "limit" ? `${engine} is at its usage limit; ran on ${next}` : `fallback after ${engine} rate limit`;
  }

  /** The stand-in a new run of `stage` starts on when its normal engine's credential is latched on a usage limit: the same rule as a limit rerun
   *  (`limitCandidates`), to an engine whose family is open and whose credential is here. Null when the normal engine's family is open, or none can run. */
  private async latchedStandIn(task: TaskRow, stage: TaskState): Promise<{ engine: EngineId; reason: string } | null> {
    const latched = new Set(this.openLatches().map(([owner]) => owner));
    if (latched.size === 0) return null;
    const pack = packForState(stage);
    const engine = await this.engineFor(task, stage);
    if (!pack || !engine || !latched.has(credentialOwner(engine))) return null;
    for (const candidate of limitCandidates(PACKS[pack], [engine])) {
      if (latched.has(credentialOwner(candidate))) continue;
      if ((await this.credentials.check(candidate, { repo: task.repoPath })).available) return { engine: candidate, reason: await this.swapReason(task, pack, engine, candidate, "limit") };
    }
    return null;
  }

  /** True when a credential's window is latched and `stage` of the task would spend it. */
  private async heldForUsage(id: string, stage: TaskState): Promise<boolean> {
    const latched = new Set(this.openLatches().map(([owner]) => owner));
    if (latched.size === 0) return false;
    const task = await this.store.getTask(id);
    return task !== null && latched.has(await this.ownerFor(task, stage)) && (await this.latchedStandIn(task, stage)) === null;
  }

  /** The queued tasks whose next stage would spend a credential whose window is latched. */
  private async heldByUsage(): Promise<Set<string>> {
    const held = new Set<string>();
    const latched = new Set(this.openLatches().map(([owner]) => owner));
    if (latched.size === 0) return held;
    for (const task of (await this.store.listTasks()).filter((t) => t.queued)) {
      if (latched.has(await this.ownerFor(task, task.state)) && (await this.latchedStandIn(task, task.state)) === null) held.add(task.id);
    }
    return held;
  }

  /** Latches live in memory: after a restart, each paused task's window is held again until its
   *  reset (or the fallback after its pause, when it named none). */
  private async relatch(): Promise<void> {
    for (const task of await this.store.findStuckTasks(new Set<TaskState>(["paused_rate_limit"]))) {
      const stage = task.resumeTo ?? task.state;
      const finished = await this.store.findFinishedEvents(task.id);
      const { owner } = await this.spentOn(task, stage);
      this.pausedOn.set(task.id, owner);
      // The runs that hit a limit before the pause, newest first: the one it paused on and those
      // it fell back from. Each holds its own engine's window until that run's reset.
      const runs = (await this.store.listStageRuns(task.id)).filter((run) => run.stage === stage).reverse();
      const firstOk = runs.findIndex((run) => run.outcome !== "rate_limited");
      const limited = runs.slice(0, firstOk === -1 ? runs.length : Math.max(1, firstOk));
      if (limited.length === 0) {
        this.latchFrom(owner, finished[0]);
        continue;
      }
      for (const run of limited) {
        this.latchFrom(run.engine ? credentialOwner(run.engine) : owner, finished.find((event) => event.stageRunId === run.id) ?? finished[0]);
      }
    }
  }

  /** Latches `owner` until the reset a run's `stage.finished` named, or the fallback after it. */
  private latchFrom(owner: CredentialOwner, finished: EventRow | undefined): void {
    const at = resetSeconds((finished?.payload.detail as Record<string, unknown> | undefined)?.resetsAt);
    this.latch(owner, at !== null ? at * 1000 + RESUME_MARGIN_MS : (finished?.at.getTime() ?? 0) + LATCH_FALLBACK_MS);
  }

  /** Runs tick() every `intervalMs` until stopSupervisor(). */
  startSupervisor(intervalMs: number): void {
    this.stopSupervisor();
    this.supervisor = setInterval(() => {
      this.tick().catch((error: unknown) => console.error("supervisor tick failed", error));
    }, intervalMs);
    this.supervisor.unref();
  }

  stopSupervisor(): void {
    clearInterval(this.supervisor);
    this.supervisor = undefined;
  }

  /**
   * The supervisor: one periodic pass that catches what event-driven scheduling misses.
   * A running task nobody is driving is escalated (a crash that never reached the catch, a
   * restart, a lost claim); a paused task without a timer gets one back; then free slots
   * are filled from the queue, unless a usage window is latched.
   */
  async tick(): Promise<void> {
    const cutoff = Date.now() - ORPHAN_GRACE_MS;
    for (const task of await this.stuckRunning()) {
      if (task.queued || this.loops.has(task.id) || task.updatedAt.getTime() > cutoff) continue;
      await this.apply(task.id, { type: "crash", error: "no stage loop was driving it" }, {}).catch((error: unknown) =>
        console.error(`could not escalate orphaned task ${task.id}`, error),
      );
    }
    await this.rearmPaused();
    await this.autoApprovePlans();
    await this.answerEscalations();
    await this.releaseHeld();
    await this.probeShipGates();
    await this.fillSlots();
  }

  /** Who may answer a High-risk release question, from the board or from GitHub: someone other than the plan's approvers where the repo asks two people of a High-risk
   *  plan (`plan.approvers.high` above 1), and one of the release owners the gate names. With one operator (the default) the person who approved the plan approves the release.
   *  Throws when `approver` may not. Team handles cannot be checked here: the name is an attestation. */
  private async checkReleaseApprover(task: TaskRow, release: ApprovalRow, approver: string | undefined, from: "board" | "github"): Promise<void> {
    if (release.requested.risk !== "high" && task.evidence?.risk !== "high") return;
    const id = task.id;
    const separate = (await this.policyFor(task.repoPath)).factory.plan.approvers.high > 1;
    // The board is the harness owner's own: the gate's release owners name who else may approve, on GitHub, and a board approval needs no name.
    const owners = from === "github" && Array.isArray(release.requested.releaseOwners) ? release.requested.releaseOwners.map(String) : [];
    if (!separate && owners.length === 0) return;
    if (!approver) throw new ApproverRequiredError(id, "ship", separate ? 2 : 1);
    if (separate) {
      const plan = (await this.approvals(id)).findLast((a) => a.kind === "awaiting_approval" && a.decision === "approved")?.response;
      const planNames = [...(Array.isArray(plan?.approvers) ? plan.approvers.map(String) : []), ...(typeof plan?.approver === "string" ? [plan.approver] : [])];
      if (planNames.some((n) => sameName(n, approver))) throw new SameApproverError(id, approver, "ship");
    }
    // CODEOWNERS names come with an `@`, a GitHub login and a typed name without one.
    if (owners.length > 0 && !owners.some((o) => sameName(o.replace(/^@/, ""), approver.replace(/^@/, "")))) throw new NotReleaseOwnerError(id, approver);
  }

  /** The probe saw approving reviews, or `/ship` comments, on the PR at the head the question was asked about. The first login the approver rules allow approves the release
   *  (a GitHub review or comment is an attestation, like a name typed on the board, so it is logged with how it came); none allowed leaves the question for the board. */
  private async approveOnGitHub(task: TaskRow, gate: ApprovalRow, seen: { approvedBy: string[]; head: string; byComment?: string[] }): Promise<void> {
    if (typeof gate.requested.head === "string" && gate.requested.head !== seen.head) return;
    for (const login of seen.approvedBy) {
      try {
        await this.checkReleaseApprover(task, gate, login, "github");
      } catch (error) {
        if (error instanceof ApproverRequiredError || error instanceof SameApproverError || error instanceof NotReleaseOwnerError) continue;
        throw error;
      }
      const how = seen.byComment?.includes(login) ? "comment" : "review";
      await this.dispatch(task.id, { type: "approved", gate: "ship_approval" }, { decision: { decision: "approved", reason: `approved on GitHub by ${login}${how === "comment" ? " (/ship)" : ""}`, response: { approver: login, head: seen.head, github: true } }, onlyFrom: new Set<TaskState>(["awaiting_ship"]) });
      await this.log(task.id, "release.approved_on_github", { approver: login, head: seen.head, how });
      return;
    }
  }

  private readonly shipProbedAt = new Map<string, number>();

  /** An open release question is looked at against GitHub, at most once per interval: a PR merged on GitHub closes it as an automatic approval (no name
   *  asked, no ground truth written); a head that moved or a checklist that no longer passes withdraws it, and the watch runs again. A probe that fails leaves it open. */
  private async probeShipGates(): Promise<void> {
    const probe = this.shipGateProbe;
    if (!probe) return;
    for (const task of await this.store.findStuckTasks(new Set<TaskState>(["awaiting_ship"]))) {
      if (task.route !== "feature") continue;
      const gate = (await this.store.listApprovals(task.id)).find((a) => a.kind === "awaiting_ship" && a.decision === null && a.requested.gate === "ship_approval");
      if (!gate) {
        this.shipProbedAt.delete(task.id);
        continue;
      }
      const last = this.shipProbedAt.get(task.id);
      // A machine-wide interval (`MACHINE_SHIP_POLL_INTERVAL`) wins; else the repository's `ship.poll_minutes`.
      const every = this.shipProbeMs ?? (await this.policyFor(task.repoPath)).factory.ship.poll_minutes * 60_000;
      if (last !== undefined && Date.now() - last < every) continue;
      this.shipProbedAt.set(task.id, Date.now());
      try {
        const seen = await probe(task, gate);
        if (seen === "merged") await this.dispatch(task.id, { type: "approved", gate: "ship_approval" }, { decision: { decision: "approved", reason: "merged on GitHub", response: { auto: true } }, onlyFrom: new Set<TaskState>(["awaiting_ship"]) });
        else if (seen === "closed") await this.archive(task.id, "pr_closed", { onlyFrom: new Set<TaskState>(["awaiting_ship"]) });
        else if (typeof seen === "object") await this.approveOnGitHub(task, gate, seen);
        else if (seen === "withdraw") await this.dispatch(task.id, { type: "sent_back", from: "plan", gate: "ship_approval" }, { decision: { decision: "sent_back", reason: "the PR changed: asked again when it is ready" }, onlyFrom: new Set<TaskState>(["awaiting_ship"]) });
      } catch (error) {
        console.error(`could not probe the release question of task ${task.id}`, error);
      }
    }
  }

  /** A plan that has waited the repo's `auto_approve_plan_minutes` is approved by itself when it is low risk, every check
   *  proceeded, nothing was asked, it carries no flag (council-settled answers are one) and needs one approver at most; a medium
   *  or high risk plan whose council passed counts as well, when the repo lets a passed council count (`plan.council.counts_as_pass`).
   *  Anything less waits for you. An untrusted card always does, and a notch task always does: the machine never moves a notch
   *  card into Approved (RFC 0004). */
  private async autoApprovePlans(): Promise<void> {
    for (const task of await this.store.findStuckTasks(new Set<TaskState>(["awaiting_approval"]))) {
      // A Luna Notch task's plan is the notch's to approve (its AutoApproval calls /decision).
      if (task.source?.kind === "notch") continue;
      // A ticket a session wrote is answered by a person, whatever its risk.
      if (bySession(task)) continue;
      // An untrusted card's plan waits for a person: text from a stranger is never approved by a clock, whatever its risk or council.
      if (trustOf(task) === "untrusted") continue;
      const policy = await this.policies.for(task.repoPath);
      const minutes = policy.autoApprovePlanMinutes;
      if (minutes === null) continue;
      const open = (await this.store.listApprovals(task.id)).find((a) => a.kind === "awaiting_approval" && a.decision === null);
      if (!open) continue;
      // A reply or an archive waits for a person's tap, whatever else the gate carries: nothing outward is ever sent by a clock.
      if (open.requested.outcome === "conversation" || open.requested.outcome === "archive") continue;
      // Nor is a split ever approved by a clock: a person reads the children (or the reason there are none) first.
      if (isSplitOutcome(open.requested.outcome)) continue;
      // Low risk, every check a clear yes, and nothing asked: the plan stage's own findings are the bar.
      // A plan that came back with evidence, or that carries any flag, is a person's to read: the clock never approves it.
      if (open.requested.replan !== undefined || (Array.isArray(open.requested.flagged) && open.requested.flagged.length > 0)) continue;
      const { risk, verdicts, questions, council } = open.requested as { risk?: { level?: unknown }; verdicts?: Record<string, unknown>; questions?: unknown; council?: { passed?: unknown } };
      // A council that answered and left nothing open stands in for the low-risk bar; every other bar stays.
      const councilPassed = council?.passed === true && (policy.factory?.plan.council.counts_as_pass ?? FACTORY_DEFAULTS.plan.council.counts_as_pass);
      const riskOk = risk?.level === "low" || (councilPassed && (risk?.level === "medium" || risk?.level === "high"));
      const checks = Object.values(verdicts ?? {});
      if (!riskOk || checks.length === 0 || checks.some((verdict) => verdict !== "proceed") || (Array.isArray(questions) && questions.length > 0)) continue;
      if (Date.now() - open.createdAt.getTime() < minutes * 60_000) continue;
      // A repo that asks for more than one approver asked for people: the clock is no named approver.
      if ((await this.planRuleOf(task, open.requested)).rule.needed > 1) continue;
      const reason = risk?.level === "low" ? `auto-approved after ${minutes} min: low risk and every check proceeded` : `auto-approved after ${minutes} min: the council passed and every check proceeded`;
      await this.log(task.id, "plan.auto_approved", { reason });
      await this.decide(task.id, "approved", reason, undefined, { auto: true }).catch((error: unknown) =>
        console.error(`could not auto-approve the plan of task ${task.id}`, error),
      );
    }
  }

  /** The usage window has reset: re-run the stage the task paused in. */
  windowReset(id: string): Promise<TaskRow> {
    clearTimeout(this.resumeTimers.get(id));
    this.resumeTimers.delete(id);
    // A reset, from the timer or from you, is the word that the window is open again.
    this.unlatch(id);
    return this.dispatch(id, { type: "window_reset" });
  }

  /**
   * After a restart no stage loop is running. A task that was actually mid-container-run
   * when the machine stopped is escalated, so you decide whether to re-run the stage; one
   * that was merely queued for a free slot lost nothing and is simply rescheduled.
   */
  async recover(): Promise<number> {
    const stuck = await this.stuckRunning();
    // A stage container the last machine started may still be running: re-attach to it and
    // ingest its result when it ends, rather than kill it and ask you whether to start over.
    const resumable = new Map<string, StageRunRow>();
    for (const task of stuck) {
      if (task.queued) continue;
      const run = (await this.store.listStageRuns(task.id)).findLast((r) => r.status === "running" && r.stage === task.state);
      if (run?.containerId && (await this.containerRunning(run.containerId))) resumable.set(task.id, run);
    }
    // The council containers a stage started (and their proxies) are no stage's to re-attach to: the host side that waited on them is gone.
    const subs = await this.subContainersOf(stuck.filter((t) => !t.queued));
    await this.store.markRunningStageRunsAborted([...resumable.values()].map((r) => r.id));
    // The leftover real-token and secret folders go before anything re-attaches, and never those of a run whose container is still running: its proxy still mounts them.
    await this.sweepRunSecrets?.(new Set([...resumable.values()].map((r) => r.id))).catch((error: unknown) => console.error("could not sweep the leftover run secrets", error));
    for (const name of subs) await this.removeRun(name);
    let escalated = 0;
    for (const task of stuck) {
      const run = resumable.get(task.id);
      if (task.queued) {
        // A fill pass (a Ship watch starts one at once) may have claimed it already.
        if (!this.loops.has(task.id)) await this.schedule(task.id, task.state);
      } else if (run) {
        const controller = this.reserveSlot(task.id, task.state);
        await this.log(task.id, "stage.reattached", { stage: task.state, container: run.containerId }, run.id);
        const loop = this.startLoop(task.id, task.state, controller, {
          runId: run.id,
          attempt: run.attempt,
          container: run.containerId!,
          inputCommit: run.inputCommit,
          engine: run.engine,
        });
        if (this.inline) await loop;
      } else if (HOST_POLLERS.has(task.state)) {
        // ci_watch and shipping run on the host, hold no container and are idempotent (the monitor's cursor is on disk):
        // a restart runs them again rather than asking a person.
        const dead = (await this.store.listStageRuns(task.id)).findLast((r) => r.status === "running" && r.stage === task.state);
        if (dead) await this.store.markRunningStageRunsAborted([dead.id]);
        await this.log(task.id, "stage.restarted", { stage: task.state, reason: "the machine restarted mid-stage" }, dead?.id);
        const controller = this.reserveSlot(task.id, task.state);
        const loop = this.startLoop(task.id, task.state, controller);
        if (this.inline) await loop;
      } else {
        const runs = await this.store.listStageRuns(task.id);
        const dead = runs.findLast((r) => r.stage === task.state && r.containerId);
        if (dead?.containerId) await this.removeRun(dead.containerId);
        // A stage a restart cut off is run again, twice, before a person is asked: nothing the card did is lost, and a restart is not the card's fault.
        const tried = await this.retriesSinceMove(task.id);
        if (tried.length < TRANSIENT_RETRIES) {
          const cut = runs.findLast((r) => r.status === "running" && r.stage === task.state);
          if (cut) await this.store.markRunningStageRunsAborted([cut.id]);
          await this.log(task.id, "stage.retry", { stage: task.state, cause: "the machine restarted while the stage ran", attempt: tried.length + 1, of: TRANSIENT_RETRIES, afterMs: 0, line: "ran the stage again after the machine restarted" }, cut?.id);
          const controller = this.reserveSlot(task.id, task.state);
          const loop = this.startLoop(task.id, task.state, controller);
          if (this.inline) await loop;
          continue;
        }
        await this.apply(task.id, { type: "abort" }, { detail: { note: "the machine restarted mid-stage", fault: "environment", tried } });
        escalated++;
      }
    }
    await this.relatch();
    await this.rearmPaused();
    return escalated;
  }

  /** The names of the sub-run containers (council members, the question council) the running stage runs of these tasks recorded. Only names the machine itself gives a container count: the events table also holds what a stage container wrote. */
  private async subContainersOf(tasks: TaskRow[]): Promise<string[]> {
    const names = new Set<string>();
    for (const task of tasks) {
      const running = new Set((await this.store.listStageRuns(task.id)).filter((r) => r.status === "running").map((r) => r.id));
      for (const event of await this.store.listEvents(task.id)) {
        const container = event.payload.container;
        if (event.kind === "stage.sub_container" && event.stageRunId && running.has(event.stageRunId) && typeof container === "string" && /^hardness-[A-Za-z0-9_.-]{1,200}$/.test(container)) names.add(container);
      }
    }
    return [...names];
  }

  /** A container recover() will not re-attach to, with its proxy and card network; what is already gone is not an error. */
  private async removeRun(container: string): Promise<void> {
    await this.removeContainer(container).catch(() => {});
    await this.removeRunNetwork?.(container).catch(() => {});
  }

  /** Resume timers live in memory, so a restart during a usage window would otherwise park
   *  every paused task until someone clicks resume. Re-arm from the pause's own reset time. */
  private async rearmPaused(): Promise<void> {
    for (const task of await this.store.findStuckTasks(new Set<TaskState>(["paused_rate_limit"]))) {
      if (this.resumeTimers.has(task.id)) continue;
      const latest = (await this.store.findFinishedEvents(task.id))[0];
      const detail = latest?.payload.detail as Record<string, unknown> | undefined;
      const at = resetSeconds(detail?.resetsAt);
      if (at === null) continue;
      if (at * 1000 <= Date.now()) {
        await this.windowReset(task.id).catch((error: unknown) => console.error(`could not resume task ${task.id}`, error));
      } else {
        this.scheduleResume(task.id, at);
      }
    }
  }

  /** Claims queued tasks into free slots, oldest first, until the pool is full or the queue is
   *  empty, skipping tasks whose next stage would spend a latched usage window. The one place a
   *  slot is ever filled from the queue. */
  /** Into the queue, stamped: claims go by this time, so an edit while waiting keeps the place. */
  private enqueue(id: string): Promise<void> {
    return this.store.updateTask(id, { queued: true, queuedAt: new Date() });
  }

  private async fillSlots(): Promise<void> {
    while (!this.stopping && !this.draining && this.active() < this.maxConcurrentTasks) {
      if (await this.dayOver()) return;
      const claimed = await this.store.claimNextQueuedTask({
        running: RUNNING,
        maxPerRepo: this.maxPerRepo,
        maxPerStage: this.maxPerStage,
        repoCaps: await this.repoCaps(),
        excludeRepos: await this.reposOverMonth(),
        // A card with a loop already is never claimed: recover() schedules a parked card while it still reads queued:true.
        excludeTasks: new Set([...(await this.heldByUsage()), ...(await this.heldByProject()), ...this.loops.keys()]),
      });
      if (!claimed) return;
      // recover() may have started it while the claim was in flight: a second loop would drive the same card twice.
      if (this.loops.has(claimed.id)) continue;
      // shutdown() may have begun while this pass awaited the claim: put the task back, its
      // place kept, rather than start a stage nothing will stop (shutdown stops the loops it saw).
      if (this.stopping) {
        await this.store.updateTask(claimed.id, { queued: true });
        return;
      }
      const controller = this.reserveSlot(claimed.id, claimed.state);
      const loop = this.startLoop(claimed.id, claimed.state, controller);
      if (this.inline) await loop;
    }
  }

  /** Each queued repo's own cap from its PIPELINE.md, where it sets one. */
  private async repoCaps(): Promise<Map<string, number>> {
    const caps = new Map<string, number>();
    const queued = (await this.store.listTasks()).filter((t) => t.queued && t.repoPath);
    for (const repo of new Set(queued.map((t) => t.repoPath!))) {
      const { maxConcurrent } = await this.policies.for(repo);
      if (maxConcurrent !== null) caps.set(repo, maxConcurrent);
    }
    return caps;
  }

  stageRuns(id: string): Promise<StageRunRow[]> {
    return this.store.listStageRuns(id);
  }

  /** When each task's running stage run started, for every task that has one, in one query. */
  runningStageStarts(): Promise<Map<string, Date>> {
    return this.store.runningStageStarts();
  }

  approvals(id: string): Promise<ApprovalRow[]> {
    return this.store.listApprovals(id);
  }

  artifacts(id: string): ReturnType<TaskStore["listArtifacts"]> {
    return this.store.listArtifacts(id);
  }

  events(id: string): Promise<EventRow[]> {
    return this.store.listEvents(id);
  }

  /** Applies an event and, if it starts a stage, runs it now or queues it for a free slot. */
  private async dispatch(id: string, event: PipelineEvent, extra: Extra = {}): Promise<TaskRow> {
    const before = await this.get(id);
    // Approving the context gate gives it nothing: the card is checked again, and goes on only when it is complete.
    if (before.state === "awaiting_setup" && event.type === "approved" && (await this.approvals(id)).some((a) => a.decision === null && a.requested.kind === "context")) return this.provideContext(id, {});
    // Approving the dedup gate is "neither": the card is not a duplicate and goes on.
    if (before.state === "awaiting_setup" && event.type === "approved" && (await this.approvals(id)).some((a) => a.decision === null && a.requested.kind === "dedup")) return this.answerDedup(id, { choice: "neither" });
    // Approving the setup gate saves the settings first: if that fails the task stays at the gate.
    if (before.state === "awaiting_setup" && event.type === "approved") await this.writeApprovedConfig(before);
    const step = await this.apply(id, event, extra);
    if (step.effect.kind === "run") {
      await this.schedule(id, step.effect.stage);
    }
    if (step.effect.kind === "done") await this.close(id);
    return this.get(id);
  }

  /** The settings the open setup gate proposes (luna.yaml text), saved as the repository's in the database, logged. */
  private async writeApprovedConfig(task: TaskRow): Promise<void> {
    const open = (await this.approvals(task.id)).find((a) => a.kind === "awaiting_setup" && a.decision === null);
    const proposed = open?.requested.config;
    if (!task.repoPath || typeof proposed !== "string") throw new Error("no proposed settings to save");
    let text: string = proposed;
    // A config proposal was built over the settings as they were; settings edited since are rebuilt, so the edit is not lost.
    if (task.route === "config" && typeof open?.requested.previous === "string") {
      const current = await this.currentConfigText(task.repoPath);
      if (current !== open.requested.previous) {
        try {
          const changes = Array.isArray(open.requested.changes) ? (open.requested.changes as ConfigChange[]) : [];
          // A person who changed a field the card changes made a choice: the card does not overwrite it.
          const edited = editedByHand(open.requested.previous, current, changes);
          if (edited) throw new Error(`${edited} was edited`);
          text = renderProposal(current, changes);
        } catch (error) {
          throw new ConfigRebuildError(error instanceof Error ? error.message : String(error));
        }
      }
    }
    await this.writeConfig(task.repoPath, text, task.route);
    await this.log(task.id, "config.written", { saved: "settings", bytes: text.length });
  }

  /** The memory review's proposal and whether the approval kept it, if the gate carried one. */
  private async approvedRules(id: string): Promise<{ markdown: string; apply: boolean; proposals?: Array<{ kind: string; title: string; body: string }>; factPromotions?: Array<{ id: string; text: string; section: string }> } | undefined> {
    const gate = (await this.approvals(id)).filter((a) => a.kind === "reviewing_memory" && a.decision === "approved").at(-1);
    const rules = (gate?.requested as { rules?: { markdown?: unknown; proposals?: unknown; factPromotions?: unknown } } | undefined)?.rules;
    const promotions = Array.isArray(rules?.factPromotions) ? (rules.factPromotions as Array<{ id: string; text: string; section: string }>).filter((p) => typeof p?.id === "string" && typeof p.text === "string" && typeof p.section === "string") : [];
    const markdown = typeof rules?.markdown === "string" ? rules.markdown : "";
    if (!gate || (markdown.trim() === "" && promotions.length === 0)) return undefined;
    const proposals = Array.isArray(rules?.proposals) ? (rules.proposals as Array<{ kind: string; title: string; body: string }>).filter((p) => typeof p?.kind === "string" && typeof p.title === "string" && typeof p.body === "string") : [];
    return { markdown, apply: gate.response?.applyRules !== false, ...(proposals.length > 0 ? { proposals } : {}), ...(promotions.length > 0 ? { factPromotions: promotions } : {}) };
  }

  /** A merged card's retro: the truth file for the eval loop (written whether or not a retro ran) and the graph misses the Build Report also declared. Returns how many misses were recorded. Never throws. */
  private async recordRetroOutputs(id: string, repoPath: string | null, adopted: boolean): Promise<number> {
    const out = this.retroOutputs;
    if (!out || !(await this.mergedPr(id))) return 0;
    try {
      const facts = await out.facts(id);
      if (!facts) return 0;
      const detail = (await this.latestStageFinish(id, "reviewing_memory"))?.detail;
      const rules = detail?.rules && typeof detail.rules === "object" ? (detail.rules as { recalibration?: unknown; graphMisses?: unknown }) : null;
      if (await this.truthKept(await this.get(id))) {
        await writeRetroTruth(out.stateDir, retroTruthOf({ taskId: id, facts, retro: rules, adopted }));
        await this.log(id, "ground_truth.written", { kind: "retro" });
      }
      // The plan's size_estimate said how big the card would be; the merge counted it (lines only: the retro facts hold no file count).
      const sizeRecord = (await this.latestStageFinish(id, "test_design"))?.detail?.decisions;
      const sizeId = sizeRecord && typeof sizeRecord === "object" ? (sizeRecord as Record<string, unknown>).size_estimate : undefined;
      if (this.truth && typeof sizeId === "string") {
        const derived = sizeTruth({ lines: facts.actual.added + facts.actual.removed });
        await this.truth.learned({ pack: "size_estimate", recordId: sizeId, label: derived.label, kind: derived.kind, source: derived.source, taskId: id }).catch(() => false);
      }
      const accepted = acceptedMisses(rules?.graphMisses, (await out.declaredFiles?.(id)) ?? []);
      if (accepted.length > 0 && repoPath && out.graph) {
        await out.graph.recordMisses(repoPath, { task: id, at: new Date().toISOString(), files: accepted });
        return accepted.length;
      }
    } catch (error) {
      console.error(`could not record the retro outputs of ${id}`, error);
    }
    return 0;
  }

  /** The task's PR when the last shipping run ended in a merge (the monitor's `detail.merged`), else null. */
  private async mergedPr(id: string): Promise<{ prUrl: string; number: number } | null> {
    // A card Deliver or CI found already merged never reached shipping: its merge is on that stage's finish row.
    const detail = (await this.latestStageFinish(id, "shipping"))?.detail ?? [(await this.latestStageFinish(id, "delivering"))?.detail, (await this.latestStageFinish(id, "ci_watch"))?.detail].find((d) => d?.alreadyMerged === true);
    return detail?.merged && typeof detail.prUrl === "string" && typeof detail.number === "number" ? { prUrl: detail.prUrl, number: detail.number } : null;
  }

  /** Runs the host-side close step for a task that just closed and logs what it did. Never throws. */
  private async close(id: string): Promise<void> {
    const before = await this.get(id).catch(() => null);
    const path = before?.worktreePath ?? null;
    const holder = path ? await this.openHolderOf(id, path) : null;
    await this.closeOut(id, holder);
    if (path) await this.releaseWorktreeOf(id, path, holder);
    await this.releaseHeld();
    // The proposer is a pack run of minutes: nothing waits on it, and it never throws.
    const tick = this.factTick(id).finally(() => void this.factTicks.delete(tick));
    this.factTicks.add(tick);
  }

  /** The id of a card that is still open and holds the same folder, if any: it owns the workspace now. */
  private async openHolderOf(id: string, path: string): Promise<string | null> {
    return (await this.store.listTasks()).find((r) => r.id !== id && r.worktreePath === path && !TERMINAL.has(r.state))?.id ?? null;
  }

  /** The card ended: its workspace goes now, unless another open card holds the folder or the clone has commits no remote has. Best effort, after the state is stored: a failure is logged and the nightly sweep tries again. Never throws. */
  private async releaseWorktreeOf(id: string, path: string, holder: string | null): Promise<void> {
    try {
      const task = await this.get(id);
      if (!TERMINAL.has(task.state)) return;
      let removed = task.worktreePath === null; // the close step already took it
      if (!removed && task.repoPath) {
        const result = await releaseWorktree(this.git, task.repoPath, path, holder);
        if (result.kind === "kept") {
          if (!holder) await this.log(id, "worktree.kept", { path, reason: result.reason });
          return;
        }
        await this.store.updateTask(id, { worktreePath: null });
        removed = true;
      }
      if (!removed) return;
      await this.log(id, "worktree.removed", { path, on: "close" });
      for (const row of await this.store.listTasks()) {
        if (row.id !== id && row.worktreePath === path && TERMINAL.has(row.state)) await this.store.updateTask(row.id, { worktreePath: null });
      }
    } catch (error) {
      console.warn(`could not remove the workspace of ended task ${id}; the sweep will retry`, error instanceof Error ? error.message : error);
    }
  }

  /** The fact-proposer ticks still running after closes. Tests wait on it; nothing else does. */
  private readonly factTicks = new Set<Promise<void>>();
  async factTicksDone(): Promise<void> {
    while (this.factTicks.size > 0) await Promise.all([...this.factTicks]);
  }

  /** A card closed: the economy counts it and, on every few, asks the proposer for facts. Never throws. */
  private async factTick(id: string): Promise<void> {
    const propose = this.proposer?.run;
    if (!propose) return;
    try {
      const repo = (await this.get(id)).repoPath;
      if (repo) await this.economy.cardClosed(repo, id, (await this.policyFor(repo)).factory.economy, propose);
    } catch (error) {
      console.error(`could not tick the fact proposer for ${id}`, error);
    }
  }

  private async closeOut(id: string, sharedWith: string | null = null): Promise<void> {
    await this.releaseKept?.(id).catch((error: unknown) => console.error(`could not release the kept sandbox of ${id}`, error));
    if (!this.closeDeps) return;
    try {
      const task = await this.get(id);
      const report = await closeTask({ ...task, rules: await this.approvedRules(id), merged: await this.mergedPr(id), ...(sharedWith ? { sharedWith } : {}) }, this.closeDeps);
      if (report.worktreeRemoved) {
        await this.store.updateTask(id, { worktreePath: null });
      }
      await this.log(id, "task.closed", { ...report });
      // A fact the default branch's project context holds is no longer told to a run; one the retro's PR is waiting to land stays told, and is settled later.
      if (report.promoted?.length && task.repoPath) await this.economy.promoted(task.repoPath, report.promoted);
      if (report.pending?.ids.length && task.repoPath) await this.economy.pending(task.repoPath, report.pending.ids, report.pending.branch);
      // What the retro leaves behind, recorded where it is used (never written into prompts or rules here).
      const rulesWritten = report.steps.some((step) => step.step === "rules" && step.ok && !step.note.startsWith("skipped"));
      const misses = await this.recordRetroOutputs(id, task.repoPath, rulesWritten);
      if (rulesWritten || misses > 0) await this.log(id, "card.learned", { ...(rulesWritten ? { rules: 1 } : {}), ...(misses > 0 ? { misses } : {}) });
    } catch (error) {
      console.error(`could not close task ${id}`, error);
    }
  }

  /**
   * Drives the stage now if a slot is free, otherwise marks the task queued for one. Always
   * waits for that decision (and the `queued` flag) to be stored before returning; only
   * waits for the whole run too in inline mode.
   */
  private async schedule(id: string, stage: TaskState): Promise<void> {
    if (this.stopping || this.draining || this.active() >= this.maxConcurrentTasks) {
      await this.enqueue(id);
      return;
    }
    // The slot is reserved before any await: two schedule() calls racing past the size check
    // above could otherwise both claim the last one. The checks that need the database come
    // after, and give the slot back when they hold the task.
    const controller = this.reserveSlot(id, stage);
    const release = () => {
      if (this.loops.get(id) === controller) this.loops.delete(id);
    };
    if (this.stageAtCap(stage, id)) {
      release();
      await this.enqueue(id);
      await this.log(id, "stage.held", { stage, reason: `${stage} is at its cap of ${this.maxPerStage[stage]}` });
      return;
    }
    try {
      // A stage on a credential whose usage window is latched waits for it with the rest of the queue.
      if (await this.heldForUsage(id, stage)) {
        release();
        await this.enqueue(id);
        return;
      }
      if (await this.heldForDay(id, stage)) {
        release();
        return;
      }
      if (await this.repoAtCap(id)) {
        release();
        await this.enqueue(id);
        return;
      }
      // Clears a stale `queued: true` from before a restart, as well as the common case
      // where it was already false. Awaited here — not inside runAndFillSlot — so the
      // `queued` flag is guaranteed stored before schedule() returns, per its own contract;
      // otherwise recover() (which schedules a task that still reads queued:true) can race
      // a slot freeing elsewhere and have the same task claimed and driven a second time.
      await this.store.updateTask(id, { queued: false });
    } catch (error) {
      // Release the slot reserved above, or a transient failure on this update leaks it
      // for the rest of the process.
      release();
      throw error;
    }
    const loop = this.startLoop(id, stage, controller);
    if (this.inline) await loop;
  }

  /** True when the task's repo already holds its cap's worth of running tasks (the task itself
   *  not counted): the repo's own `max_concurrent` from PIPELINE.md, else `MACHINE_MAX_PER_REPO`. */
  private async repoAtCap(id: string): Promise<boolean> {
    const task = await this.store.getTask(id);
    if (!task) return false;
    const cap = (task.repoPath ? (await this.policies.for(task.repoPath)).maxConcurrent : null) ?? this.maxPerRepo;
    if (cap === null) return false;
    const running = await this.store.findStuckTasks(RUNNING);
    const held = running.filter((t) => t.id !== id && !t.queued && t.repoPath === task.repoPath && this.loops.has(t.id)).length;
    return held >= cap;
  }

  /** Creates and registers a new AbortController for `id` in `this.loops`, synchronously —
   *  before any `await` — so a slot this reserves can never be double-claimed by a
   *  concurrent schedule() call racing to check `this.loops.size` in between. The only path
   *  by which `this.loops` ever gains an entry; `startLoop` below is always paired with it. */
  private reserveSlot(id: string, stage: TaskState): AbortController {
    const controller = new AbortController();
    this.loops.set(id, controller);
    this.stages.set(id, stage);
    return controller;
  }

  /** Starts id's drive-then-promote loop. Not awaited outside inline mode — `.catch` logs a
   *  failure instead of letting it become an unhandled rejection that can crash the process. */
  private startLoop(id: string, stage: TaskState, controller: AbortController, resume?: Resume): Promise<void> {
    return this.runAndFillSlot(id, stage, controller, resume).catch((error: unknown) =>
      console.error(`run loop for task ${id} failed`, error),
    );
  }

  /** Drives the stage, then — once its slot is free again — starts the longest-queued task.
   *  `controller` is already registered in `this.loops` and the task's `queued` flag already
   *  cleared by the caller, synchronously, before any `await` — see schedule(). */
  private async runAndFillSlot(id: string, stage: TaskState, controller: AbortController, resume?: Resume): Promise<void> {
    await this.drive(id, stage, controller, resume);
    await this.fillSlots();
  }

  /** Runs stages one after another until the task waits on you, pauses, closes or is aborted.
   *  `controller` is already registered in `this.loops` by the caller. */
  private async drive(id: string, first: TaskState, controller: AbortController, resume?: Resume): Promise<void> {
    try {
      let stage: TaskState | null = first;
      /** The engines that hit their usage limit on this stage, this time round; and the next one to try. */
      const tried = new Set<EngineId>();
      /** The plan moved the card to another repository once in this loop: a second move is a question, never a ping-pong. */
      let rehomed = false;
      let fallback: { engine: EngineId; reason: string } | undefined;
      while (stage) {
        this.stages.set(id, stage);
        if (await this.holdForBudget(id, stage)) return;
        // Another loop is already driving this stage at its cap: back to the queue, state kept;
        // the claim skips the stage until one of them moves on.
        if (!resume && this.stageAtCap(stage, id)) {
          await this.enqueue(id);
          await this.log(id, "stage.held", { stage, reason: `${stage} is at its cap of ${this.maxPerStage[stage]}` });
          return;
        }
        // ci_watch polls GitHub for up to 45 minutes, and shipping's monitor for days, and neither
        // computes anything: they give their slot back for that long, and the queue is looked at right away.
        const polling = stage === "ci_watch" || stage === "awaiting_ship" || stage === "shipping";
        if (polling) {
          this.offPool.add(id);
          this.fillSlots().catch((error: unknown) => console.error(`could not fill slots during ${stage}`, error));
        }
        // A too_complex escalation gets one run on the pack's stronger engine, handed over like a usage-limit fallback.
        if (stage === "implementing" && !resume && !fallback && (await this.get(id)).retries.strongerNext) {
          const engine = stronger(PACKS.implementing);
          if (engine) {
            fallback = { engine, reason: "one shot on a stronger engine after too_complex" };
            // One full fresh budget for that run, counted from its own start; the transition grants it once per card.
            await this.log(id, "build.budget_reset", { reason: "the stronger model's one run" });
          }
        }
        let result: StageResult;
        // Build's budget is read before each implementing run, a resumed one included: a spent one escalates the card without another run.
        const spentBefore = stage === "implementing" ? await this.spentBuildBudget(id) : null;
        if (spentBefore) {
          this.offPool.delete(id);
          result = spentBefore;
        } else {
          const named = stage;
          try {
            result = await withTask(id, () => this.runStage(id, named, controller.signal, resume, fallback));
          } finally {
            this.offPool.delete(id);
          }
          // ... and when one ends: a run that would be followed by another does not get one when the budget is spent. A test change is not
          // one: it goes to the re-plan and the plan gate, where a person decides and an approval resets the budget (DISC-53's was swallowed).
          if (stage === "implementing" && result.outcome === "fail" && !result.rateLimited) {
            result = (await this.spentBuildBudget(id)) ?? result;
          }
          // A provider's rate limit waits for its reset, clamped to the repo's `build.backoff_minutes`.
          if (stage === "implementing" && result.rateLimited) {
            const limits = (await this.policyFor((await this.get(id)).repoPath)).factory.build;
            const wait = rateLimitWaitMs(resetSeconds(result.detail?.resetsAt), limits);
            result = { ...result, detail: { ...result.detail, resetsAt: Math.floor((Date.now() + wait) / 1000) } };
          }
        }
        resume = undefined;
        fallback = undefined;
        // An abort already moved the task on; this stage's result no longer applies.
        if (controller.signal.aborted) return;
        // A transient environment failure is not a gate yet: the stage runs again, twice, after a wait; then the stop says what was tried.
        const retried = await this.retryTransient(id, stage, result, controller.signal);
        if (retried === "again") {
          if (controller.signal.aborted) return;
          continue;
        }
        result = retried;
        // GitHub shows the PR closed and not merged (the stage read GitHub's own state, never a comment): the card is archived `pr_closed` here, by the loop
        // that is driving it (`archive()` waits for the loop to end, which would be this one), and the close step runs.
        if ((stage === "shipping" || stage === "awaiting_ship") && result.outcome === "fail" && result.detail?.prClosed === true) {
          const archived = await this.apply(id, { type: "archive", reason: "pr_closed" }, {});
          await this.store.updateTask(id, { queued: false });
          if (archived.effect.kind === "done") await this.close(id);
          return;
        }
        // A merged PR closes the loop: one event the board and the places the task came from react to.
        // The same when Deliver or CI found the card's own PR already merged: the card shipped.
        const shippedEarly = (stage === "delivering" || stage === "ci_watch") && result.outcome === "pass" && result.detail?.alreadyMerged === true && !!result.detail.merged;
        if ((stage === "shipping" && result.outcome === "pass" && result.detail?.merged) || shippedEarly) {
          const shipped = shippedEvent(await this.get(id), result.detail);
          if (shipped) await this.log(id, "ship.merged", shipped);
        }
        // A usage limit on one engine: the stage runs again at once on the pack's next fallback
        // that can run, and the task pauses only once there is none.
        if (result.rateLimited) {
          fallback = (await this.fallbackAfterLimit(id, stage, tried, result.detail?.resetsAt)) ?? undefined;
          if (fallback) continue;
        }
        tried.clear();
        // Triage named the one repository of the card's board the change belongs to, and it is another: the card moves there before its plan.
        if (stage === "triage" && result.outcome === "pass") await this.homeFromTriage(id, result);
        // The plan is entirely for one other repository of the board: the card moves there before its gate.
        if (stage === "test_design" && result.outcome === "pass" && typeof result.detail?.home === "string") {
          const home = result.detail.home;
          // A plan cut short to move (`rehome`) is planned again in its repository, at once; one that cannot move asks the person where to plan.
          if (result.detail.rehome === true) {
            if (!rehomed && (await this.moveHome(id, [home], "the plan is entirely for that repository"))) {
              rehomed = true;
              continue;
            }
            const why = rehomed ? "the card moved once already in this run" : "that repository has no checkout on this machine";
            result = { ...result, outcome: "needs_input", detail: { answer: { kind: "questions", summary: `The plan is entirely for ${home}, but the card cannot move there: ${why}.`, questions: [{ question: `The plan is entirely for ${home}, and the card cannot move there (${why}). Which repository should it be planned in?` }] } } };
          } else await this.moveHome(id, [home], "the plan is entirely for that repository");
        }
        // A second scope red on the same card escalates with the reason the machine knows (undeclared_scope); the first got one fix pass.
        // A run that failed as the one before it did, and changed nothing on the branch, is not run a third time: a person is asked now.
        const repeated = result.outcome === "fail" && stage === "implementing" ? await this.certainRepeatReason(id, stage) : null;
        const secondScopeRed = stage === "implementing" && result.outcome === "fail" && result.detail?.scopeRed === true && !repeated && (await this.scopeReds(id)) >= 2;
        // The watch ended the run for want of progress (RFC 0014): like the loop guard's stop, a retry would be the same run again, so it goes to the gate now, with its own suggestion.
        const stalled = result.outcome === "fail" && typeof result.detail?.error === "string" && result.detail.error.startsWith(NO_PROGRESS) ? result.detail.error : null;
        const stuck = repeated ?? (result.outcome === "fail" && !secondScopeRed && !stalled ? await this.stuckReason(id, stage) : null);
        // The loop guard ended the run: the same failure again would be the same loop, so it goes to a person (or the planner) now, not to a retry.
        const stopped = result.outcome === "fail" ? loopStop(result.detail?.error, result.events ?? []) : null;
        // A test_change sends the task back to test_design; verifying's tests, the ones
        // implementing says are wrong, must not stay locked in the branch meanwhile.
        // The guard stopped the run on the same failure again and again, and the failing tests are locked ones: that is a request to change them, not a run that failed.
        const lockedStop = stage === "implementing" && stopped?.cause === "repeat" && stopped.tests?.length ? await this.lockedTestsHit(id, stopped.tests) : [];
        const lockedRequest = lockedStop.length > 0 ? `The loop guard stopped the run: the same failure repeated in these locked tests: ${lockedStop.join(", ")}. The tests or the code can be wrong.` : "";
        if (lockedStop.length > 0) await this.log(id, "build.test_change_request", { files: lockedStop, request: lockedRequest, by: "loop guard" }, null);
        const revertFailed = stage === "implementing" && (result.outcome === "test_change" || lockedStop.length > 0) ? await this.undoVerifyingTests(id) : null;
        const planned: PipelineEvent = result.rateLimited
          ? { type: "rate_limited" }
          : lockedStop.length > 0 && !revertFailed
            ? { type: "stage_done", outcome: "test_change", reason: lockedRequest }
          : secondScopeRed
            ? { type: "stage_done", outcome: "escalated", reason: `the scope check failed twice on this card: ${typeof result.detail?.error === "string" ? result.detail.error.slice(0, 300) : "files or tests outside the plan"}`, escalation: "undeclared_scope" }
          : (stuck ?? stalled ?? stopped ?? revertFailed)
            ? { type: "stage_done", outcome: "escalated", reason: stuck ?? stalled ?? (stopped ? String(result.detail!.error) : revertFailed)! }
            : {
                type: "stage_done",
                outcome: result.outcome,
                ...(typeof result.detail?.reason === "string" ? { reason: result.detail.reason } : {}),
                ...(stage === "triage" && TriageOutcome.safeParse(result.detail?.outcome).success ? { triage: result.detail!.outcome as TriageOutcome } : {}),
                ...(EscalationReason.safeParse(result.detail?.escalation).success ? { escalation: result.detail!.escalation as EscalationReason } : {}),
                // Verify's own run failed with no verdict and no finding: it is asked again, Build has nothing to fix.
                ...(stage === "verifying" && result.outcome === "fail" && result.detail?.runFailed === true && (result.findings ?? []).length === 0 ? { unanswered: true as const } : {}),
                ...(result.outcome === "fail" ? failureOf(stage, result) : {}),
                ...(await this.blockerSet(id, stage, result)),
                ...(await this.verifyRound(id, stage, result)),
                ...(await this.loopCap(id, stage, result)),
                // The merge that did not happen because the PR is not ready; a fix that changed what a scenario shows (media from a new browser run).
                ...(stage === "shipping" && result.detail?.notReady === true ? { notReady: true as const } : {}),
                // Deliver kept a merge onto the card's new base that needs code of the card's: Build writes it, as for a red CI (DISCOVER-307).
                ...(stage === "delivering" && result.outcome === "fail" && result.detail?.rebuild === true ? { rebuild: true as const } : {}),
                ...(shippedEarly ? { merged: true as const } : {}),
                // The retro has something for a person (rules, prompt updates, graph misses): it waits for an answer; otherwise the card closes.
                ...(stage === "reviewing_memory" && result.outcome === "pass" && result.detail?.rules != null ? { proposals: true as const } : {}),
                ...(result.detail?.refresh === "media" || result.detail?.refresh === "verify" ? { refresh: result.detail.refresh } : {}),
                // The design parity review left something for a person (open findings, or it was not sure): the card waits at the design sign-off.
                ...(stage === "e2e" && result.outcome === "pass" && designGateFires(result.detail?.design) ? { designGate: true as const } : {}),
                ...(stage === "evidence" ? { preview: (await this.policyFor((await this.get(id)).repoPath)).factory.ship.preview === "on" } : {}),
              };
        // An escalation from Build, the machine's own included, carries a decided reason: a fact where one decides, else the typed decision.
        const decided = stage === "implementing" && !stalled ? await this.decideBuildEscalation(id, result, planned, { secondScopeRed, stuck: stuck ?? null, loopGuard: stopped }) : null;
        const headSha = decided && this.headOf ? await this.headOf((await this.get(id)).worktreePath ?? "").catch(() => null) : null;
        const chosen: PipelineEvent = decided ? { type: "stage_done", outcome: "escalated", reason: decided.reasonText, escalation: decided.decision.reason, ...(decided.budgetSpent ? { budgetSpent: true as const } : {}) } : planned;
        // A Build escalation says whether its run committed slices: a big plan that needs another run goes on (transition's CONTINUE_CAP).
        const progressed = stage === "implementing" && chosen.type === "stage_done" && chosen.outcome === "escalated" && (await this.buildProgressed(id));
        const grown: PipelineEvent = progressed && chosen.type === "stage_done" ? { ...chosen, progressed: true } : chosen;
        // The stronger engine is for difficulty the ledger shows, never for a budget reached while slices landed or a failure of the environment.
        const noStronger = stage === "implementing" && grown.type === "stage_done" && grown.outcome === "escalated" && grown.escalation === "too_complex" ? await this.strongerSkipped(id, result, progressed) : null;
        const next: PipelineEvent = noStronger !== null && grown.type === "stage_done" ? { ...grown, noStronger: true } : grown;
        const detail =
          result.needsInput?.length || result.requested?.length || decided
            ? {
                ...result.detail,
                ...(decided ? { escalationDecision: { reason: decided.budgetSpent ? ("budget" as const) : decided.decision.reason, confidence: decided.decision.confidence, source: decided.decision.source, agentReason: decided.decision.agentReason, ...(decided.decision.recordId ? { recordId: decided.decision.recordId } : {}) }, summary: decided.decision.summary, outputTail: decided.decision.outputTail, ...(headSha ? { headSha } : {}) } : {}),
                ...(result.needsInput?.length ? { questions: result.needsInput } : {}),
                ...(result.requested?.length ? { actions: result.requested } : {}),
              }
            : result.detail;
        const step = await this.apply(id, next, { detail });
        // The PR is open: a card that waited for this one may start.
        if (stage === "delivering" && result.outcome === "pass") await this.releaseHeld();
        // A retro with nothing to propose (or one that broke) ends the card here: no click, the close step runs.
        if (step.effect.kind === "done") {
          await this.close(id);
          return;
        }
        if (step.effect.kind === "pause") {
          this.scheduleResume(id, result.detail?.resetsAt);
          // One usage window is shared by every stage on the same credential: hold the queued
          // work that would spend it until it resets, or the whole queue would line up to hit
          // the same wall. Work on another credential goes on.
          const at = resetSeconds(result.detail?.resetsAt);
          const { owner, engine } = await this.spentOn(await this.get(id), stage);
          this.pausedOn.set(id, owner);
          this.latch(owner, at !== null ? at * 1000 + RESUME_MARGIN_MS : Date.now() + LATCH_FALLBACK_MS);
          const until = this.latches.get(owner);
          await this.log(id, "usage.latched", { owner, engine, until: until ? new Date(until).toISOString() : null });
        }
        stage = step.effect.kind === "run" ? step.effect.stage : null;
        // Back from polling with the pool now full: the next stage waits for a slot like any
        // queued task, and gets one as soon as a loop ends.
        if (stage && polling && this.active() > this.maxConcurrentTasks) {
          await this.enqueue(id);
          await this.log(id, "slot.waited", { stage, reason: `the pool filled while ${stage} was polling` });
          return;
        }
      }
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      console.error(`stage loop for task ${id} stopped: ${message}`);
      await this.log(id, "loop.crashed", { error: message }).catch(() => {});
      // Leave the task where you can see it, not "running" with no loop behind it. Fails
      // quietly when the task already moved on (the crash came after its last transition).
      await this.apply(id, { type: "crash", error: message }, {}).catch(() => {});
    } finally {
      if (this.loops.get(id) === controller) {
        this.loops.delete(id);
        this.stages.delete(id);
      }
    }
  }

  /** Before a stage starts: over the task's own ceiling escalates it; over the day's parks it
   *  in the queue, state kept, for the supervisor to pick up once the window has moved on.
   *  True when the stage must not run. */
  private async holdForBudget(id: string, stage: TaskState): Promise<boolean> {
    // The card's ceiling: the machine's, or the card's own, plus what each approve at this gate granted; none when the card is exempt (RFC 0014).
    const { limitUsd: taskUsd } = limitOf(this.budget.taskUsd, cardOf(await this.get(id)).ceiling);
    if (taskUsd !== null) {
      const spent = await this.store.taskSpendUsd(id);
      if (spent >= taskUsd) {
        // `taskCeiling` types the gate: an approve at it grants one more ceiling (`decide`), whatever words the reason uses.
        await this.apply(id, { type: "over_budget", reason: `budget: task spent ${usd(spent)} of ${usd(taskUsd)}` }, { detail: { taskCeiling: { spentUsd: spent, ceilingUsd: taskUsd } } });
        return true;
      }
    }
    if (await this.heldForProject(id, stage)) return true;
    if (await this.heldForRepoMonth(id, stage)) return true;
    return this.heldForDay(id, stage);
  }

  /** Over its project's month: the task waits in the queue, state kept, and the queue skips the project until the month moves on or it is raised. */
  private async heldForProject(id: string, stage: TaskState): Promise<boolean> {
    const projectId = this.budgets ? await this.budgets.store.projectOf(id) : null;
    const budget = projectId ? await this.projectBudget(projectId) : null;
    if (!budget || budget.spentUsd < budget.limitUsd) return false;
    await this.enqueue(id);
    await this.log(id, "budget.held", { stage, scope: "project", reason: `budget: the project spent ${usd(budget.spentUsd)} of ${usd(budget.limitUsd)} this month` });
    return true;
  }

  /** A wider budget changed: what waited for it is looked at now. */
  async budgetsChanged(): Promise<void> {
    await this.fillSlots();
  }

  /** Over the repo's monthly ceiling (its PIPELINE.md): the task waits in the queue, state
   *  kept, and the queue skips the repo until the month moves on or the ceiling is raised. */
  private async heldForRepoMonth(id: string, stage: TaskState): Promise<boolean> {
    const task = await this.store.getTask(id);
    if (!task?.repoPath) return false;
    const { monthlyBudgetUsd } = await this.policies.for(task.repoPath);
    if (monthlyBudgetUsd === null) return false;
    const spent = await this.repoSpentThisMonthUsd(task.repoPath);
    if (spent < monthlyBudgetUsd) return false;
    await this.enqueue(id);
    await this.log(id, "budget.held", { stage, reason: `budget: ${task.repoPath} spent ${usd(spent)} of ${usd(monthlyBudgetUsd)} this month` });
    return true;
  }

  /** After a run with a cost: each ceiling the spend has crossed a new threshold of, once. */
  private async raiseAlerts(id: string): Promise<void> {
    const task = await this.store.getTask(id);
    if (!task) return;
    const repo = task.repoPath;
    const raise = async (scope: BudgetAlert["scope"], key: string, limitUsd: number | null, spent: () => Promise<number>, more: { project?: string } = {}) => {
      if (limitUsd === null) return;
      const spentUsd = await spent();
      const reached = ALERT_STEPS.filter((pct) => spentUsd >= (limitUsd * pct) / 100);
      const highest = reached.at(-1);
      if (highest === undefined || highest <= (this.alerted.get(key) ?? 0)) return;
      this.alerted.set(key, highest);
      this.onAlert({ scope, ...more, taskId: id, repo, pct: highest, spentUsd: Math.round(spentUsd * 100) / 100, limitUsd });
    };
    await raise("task", `task:${id}`, limitOf(this.budget.taskUsd, cardOf(task).ceiling).limitUsd, () => this.store.taskSpendUsd(id));
    const project = this.budgets ? await this.budgets.store.projectOf(id) : null;
    if (project) await raise("project", `project:${project}:${monthKey()}`, (await this.projectBudget(project))?.limitUsd ?? null, () => this.projectSpentUsd(project), { project });
    if (repo) {
      const { monthlyBudgetUsd } = await this.policies.for(repo);
      await raise("repo", `repo:${repo}:${monthKey()}`, monthlyBudgetUsd, () => this.repoSpentThisMonthUsd(repo));
    }
    await raise("day", `day:${dayKey()}`, await this.dayLimitUsd(), () => this.spentTodayUsd());
  }

  /** Over the day's ceiling: the task waits in the queue, state kept, and says why. */
  private async heldForDay(id: string, stage: TaskState): Promise<boolean> {
    const dailyUsd = await this.dayLimitUsd();
    if (dailyUsd === null) return false;
    const spent = await this.spentTodayUsd();
    if (spent < dailyUsd) return false;
    await this.enqueue(id);
    await this.log(id, "budget.held", { stage, reason: `budget: ${usd(spent)} spent today of ${usd(dailyUsd)}` });
    return true;
  }

  /** True while a paused task has a resume timer armed. */
  hasResumeTimer(id: string): boolean {
    return this.resumeTimers.has(id);
  }

  /** Re-runs a paused stage shortly after its usage window resets. */
  private scheduleResume(id: string, resetsAt: unknown): void {
    const at = resetSeconds(resetsAt);
    // Without a reset time, `POST /tasks/:id/resume` continues the task.
    if (at === null) return;
    const delay = Math.max(0, at * 1000 - Date.now()) + RESUME_MARGIN_MS;
    clearTimeout(this.resumeTimers.get(id));
    const timer = setTimeout(() => {
      this.resumeTimers.delete(id);
      this.windowReset(id).catch((error: unknown) =>
        console.error(`could not resume task ${id}`, error),
      );
    }, delay);
    timer.unref();
    this.resumeTimers.set(id, timer);
  }

  private async apply(id: string, event: PipelineEvent, extra: Extra): Promise<Step> {
    const { step, logged, recorded } = await this.store.withTaskLock(id, async (task, tx) => {
      if (extra.onlyFrom && !extra.onlyFrom.has(task.state)) throw new TaskMovedError(id, task.state, extra.onlyFrom);
      const open = extra.decision ? await tx.findOpenApproval(id) : null;
      // Before the transition: a gate replaced meanwhile is said as stale, not as a move the state refuses.
      if (extra.decision?.gate !== undefined && open?.id !== extra.decision.gate) throw new StaleGateError(id, open !== null);
      const step = transition(task, event);
      // Asked under the lock: a session may have written it since the clock looked.
      if (extra.clock && bySession(task)) throw new TaskMovedError(id, task.state, [task.state]);
      // A person's approval is of what the ticket says now, whoever wrote it.
      const approved = extra.decision?.decision === "approved" && !extra.clock && extra.decision.response?.auto !== true && task.editedBySession ? { editedBySession: null } : {};
      const more = { ...approved, ...(await extra.within?.(task, tx)) };
      // An escalated gate says what it needs to be answered: the contract's fields, and whether and when the machine will answer it.
      const opened = step.effect.kind === "wait" && step.effect.gate === "escalated" ? await this.openEscalatedGate(task, step, extra.detail ?? {}, await tx.listApprovals(id)) : null;
      if (opened) step.reason = opened.reason;
      await extra.guard?.(open);
      // Approving the plan adopts the planner's criteria (the plan gate's `criteria`); triage sending the card to the plan stage stores its
      // own, the ticket's refined and added to, so the planner reads them as `task.criteria` (FI-001). A reply or an archive keeps the ticket's.
      const planned = task.state === "awaiting_approval" && event.type === "approved" ? open?.requested.criteria : undefined;
      const criteria = Array.isArray(planned) && planned.length > 0 ? planned.map(String) : triagedCriteria(task.state, event, step, extra.detail);
      const logged = await tx.recordEvent({
        taskId: id,
        kind: "transition",
        stageRunId: null,
        payload: {
          event: event.type,
          ...(event.type === "stage_done" ? { outcome: event.outcome } : {}),
          ...(step.escalation ? { escalation: step.escalation } : {}),
          ...(step.archiveReason ? { archiveReason: step.archiveReason } : {}),
          from: task.state,
          to: step.state,
          ...(step.reason ? { reason: step.reason } : {}),
          // A state that holds a stage or a gate says which it is now: this step opened a gate.
          ...(step.effect.kind === "wait" ? { gate: true } : {}),
        },
      });
      // The row says when it entered this state, stamped like the event, so the clocks need no event scan.
      await tx.updateTask(id, {
        state: step.state,
        stateSince: logged.at,
        retries: step.retries,
        resumeTo: step.resumeTo,
        reason: step.reason ?? null,
        archiveReason: step.archiveReason ?? null,
        ...(criteria ? { criteria } : {}),
        ...more,
      });

      const recorded: Awaited<ReturnType<typeof tx.recordEvent>>[] = [];
      for (const row of extra.record ?? []) recorded.push(await tx.recordEvent({ taskId: id, kind: row.kind, stageRunId: null, payload: row.payload }));
      if (open && extra.decision) {
        await tx.decideApproval(open, {
          decision: extra.decision.decision,
          reason: extra.decision.reason ?? null,
          response: extra.decision.response ?? null,
        });
      }
      // The ship gate lists what the machine answered by itself on this card, so the person who merges sees it.
      const shipRecord = step.effect.kind === "wait" && step.effect.gate === "awaiting_ship" ? autoAnswerRecord(await tx.listApprovals(id)) : null;
      if (step.effect.kind === "wait") {
        await tx.insertApproval({
          taskId: id,
          kind: step.effect.gate,
          requested: { ...extra.detail, ...(BEFORE_BUILD.has(step.effect.gate as TaskState) && cardOf(task).ticketChanged ? { ticketChanged: cardOf(task).ticketChanged } : {}), ...(step.reason ? { reason: step.reason } : {}), ...(step.escalation ? { escalation: step.escalation } : {}), ...(step.failures ? { failures: step.failures } : {}), ...(opened ? opened.fields : {}), ...(shipRecord ? { autoAnswers: shipRecord } : {}) },
        });
      }
      return { step, logged, recorded };
    });

    this.onEvent(logged);
    for (const row of recorded) this.onEvent(row);
    // The questions the machine built from the signals (fixed text, enum values, numbers) go out by themselves as one comment for the card's
    // own source. A question an agent wrote stays on the board until a person taps `p` (`postQuestions`): it may quote what the agent read.
    const asked = extra.detail?.questions;
    if (step.effect.kind === "wait" && step.effect.gate === "awaiting_answers" && Array.isArray(asked) && asked.length > 0 && extra.detail?.questionsBy === "machine") {
      await this.postQuestionsOnce(id, asked as Array<{ question: string; recommended: string | null }>, "machine");
    }
    return step;
  }

  /** The fields an escalated gate opens with, beyond what the stage put in its detail: see `openGate`. Runs under the task's lock, so `approvals` come
   *  from its transaction: another connection of the pool may be waiting for that lock. */
  private async openEscalatedGate(task: TaskRow, step: Step, detail: Record<string, unknown>, approvals: ApprovalRow[]): Promise<{ reason: string; fields: Record<string, unknown> }> {
    const config = (await this.policyFor(task.repoPath)).factory.gates.escalated;
    const requested = { ...detail, ...(step.failures ? { failures: step.failures } : {}) };
    const facts: StopFacts = { escalation: step.escalation ?? (typeof detail.escalation === "string" ? detail.escalation : undefined), reason: step.reason ?? (typeof detail.reason === "string" ? detail.reason : ""), resumeTo: step.resumeTo, route: task.route, requested, untrusted: gateUntrusted(task) };
    const opened = openGate({ facts, config, approvals, now: new Date() });
    const { reason, options, fault, failing, tried, auto, autoOff } = opened.requested;
    return { reason: opened.reason, fields: { reason, options, fault, ...(failing !== undefined ? { failing } : {}), ...(tried !== undefined ? { tried } : {}), auto, ...(autoOff !== undefined ? { autoOff } : {}) } };
  }

  /** What the machine already tried for this stop: the `stage.retry` rows since the card last moved. */
  private async retriesSinceMove(id: string): Promise<string[]> {
    const events = await this.events(id);
    const moved = events.findLastIndex((e) => e.kind === "transition");
    return events.slice(moved + 1).filter((e) => e.kind === "stage.retry").map((e) => String(e.payload.line ?? "ran the stage again"));
  }

  /**
   * `again` when the result is a transient environment failure that has retries left (a row `stage.retry` records the cause and which retry it is, and the
   * loop waits the backoff first); the result itself otherwise. When the retries are spent, a transient failure becomes an environment escalation that says
   * what was tried. What a retry cannot fix (see `transientCause`) is returned untouched, and escalates at once.
   */
  private async retryTransient(id: string, stage: TaskState, result: StageResult, signal: AbortSignal): Promise<"again" | StageResult> {
    const cause = result.outcome === "escalated" ? transientCause(result.detail) : result.outcome === "fail" && typeof result.detail?.transient === "string" ? result.detail.transient : null;
    if (!cause || result.rateLimited) return result;
    const tried = await this.retriesSinceMove(id);
    if (tried.length < TRANSIENT_RETRIES) {
      const afterMs = this.transientBackoff[tried.length] ?? this.transientBackoff.at(-1) ?? 0;
      const after = afterMs < 60_000 ? `${Math.round(afterMs / 1000)} s` : `${Math.round(afterMs / 60_000)} min`;
      await this.log(id, "stage.retry", { stage, cause, attempt: tried.length + 1, of: TRANSIENT_RETRIES, afterMs, line: `ran the stage again after ${after}: ${cause}` });
      await this.transientSleep(afterMs, signal);
      return "again";
    }
    const reason = typeof result.detail?.reason === "string" && result.outcome === "escalated" ? result.detail.reason : `${stage} failed: ${cause}`;
    return { ...result, outcome: "escalated", detail: { ...result.detail, escalation: "env_broken", envBroken: true, fault: "environment", reason, tried } };
  }

  /** The stop an open escalated gate is, and whether and when the machine will answer it, read from the row and the card as they are now. */
  private async autoVerdict(task: TaskRow, open: ApprovalRow, approvals: ApprovalRow[]): Promise<{ facts: StopFacts; planned: ReturnType<typeof autoPlan>; signature: string }> {
    const config = (await this.policyFor(task.repoPath)).factory.gates.escalated;
    const requested = open.requested;
    const facts: StopFacts = { escalation: typeof requested.escalation === "string" ? requested.escalation : undefined, reason: typeof requested.reason === "string" ? requested.reason : "", resumeTo: task.resumeTo, route: task.route, requested, untrusted: gateUntrusted(task) };
    const signature = stopSignature(facts);
    const history = machineAnswers(approvals);
    // The wait counts from the row: when the gate opened, or when a person last took a hold off it. Nothing is kept in memory.
    const from = typeof requested.autoFrom === "string" && !Number.isNaN(Date.parse(requested.autoFrom)) ? new Date(requested.autoFrom) : open.createdAt;
    const held = (requested.auto as { held?: unknown } | null | undefined)?.held === true;
    return { facts, signature, planned: autoPlan({ facts, openedAt: from, config: clockOf(config), sameStop: history.bySignature.get(signature) ?? 0, onCard: history.total, held, used: history.suggestions.get(signature) ?? [] }) };
  }

  /**
   * The supervisor's pass over the escalated gates nobody answered: each one that is due is answered by the machine (see `answerEscalation`). Returns how
   * many it answered. `now` is the clock; a gate's due time comes from its row, so a restart loses nothing.
   */
  async answerEscalations(now: Date = new Date()): Promise<number> {
    let answered = 0;
    for (const task of await this.store.findStuckTasks(new Set<TaskState>(["escalated"]))) {
      const open = (await this.store.listApprovals(task.id)).find((a) => a.kind === "escalated" && a.decision === null);
      if (!open) continue;
      if (await this.answerEscalation(task.id, open.id, now).catch((error: unknown) => (console.error(`could not answer the escalation of task ${task.id}`, error), false))) answered++;
    }
    return answered;
  }

  /**
   * Answers one escalated gate as the machine, when it is due and the machine may: the card resumes exactly as it does on a person's approve, with the
   * suggestion as the decision's reason (which is how a person's note reaches the next run). It is a compare-and-set under the card's row lock: the gate
   * must still be the open one, still escalated, still not held; a person's answer that landed first leaves it false, and one that lands after finds the
   * card moved. Never grants what an approve by a person grants beyond a retry: see `STOPS`, and `lastGoAhead`, which skips these answers.
   */
  async answerEscalation(id: string, approvalId: string, now: Date = new Date()): Promise<boolean> {
    const task = await this.store.getTask(id);
    if (!task || task.state !== "escalated") return false;
    const approvals = await this.store.listApprovals(id);
    const open = approvals.find((a) => a.id === approvalId && a.kind === "escalated" && a.decision === null);
    if (!open) return false;
    // gate_resolve left this stop to a person: the gate waits for one.
    if (objectOf(open.requested.resolve)?.action === "person") return false;
    const { facts, planned, signature } = await this.autoVerdict(task, open, approvals);
    if (!("auto" in planned) || planned.auto.held === true || now.getTime() < Date.parse(planned.auto.at)) return false;
    const { auto } = planned;
    const resolution = await this.resolveStop(task, facts, signature, approvals);
    if (resolution?.action === "person") {
      await this.leaveToPerson(id, approvalId, resolution.why);
      return false;
    }
    // The plan's pick, which does not repeat what already failed; a row planned before it had one falls back to the stop's first option.
    const picked = auto.suggestion ?? suggestionOf(facts);
    const granted = resolution?.action === "grant" ? resolution.commands : [];
    const suggestion = granted.length ? `The machine allowed ${granted.map((c) => `\`${c}\``).join(", ")} for this run. ${picked}`.trim() : picked;
    const resolve = resolution ? { action: resolution.action, ...(granted.length ? { commands: granted } : {}) } : null;
    const payload = { approval: approvalId, attempt: auto.attempt, of: auto.of, action: auto.action, suggestion, signature };
    const replan = resolution?.action === "replan";
    try {
      await this.dispatch(id, { type: replan ? "sent_back" : "approved" }, {
        decision: { decision: replan ? "sent_back" : "approved", ...(suggestion && !replan ? { reason: suggestion } : {}), ...(replan ? { reason: "The machine sent the card back to Plan: the stop says the plan is wrong." } : {}), response: { by: "machine", auto: true, attempt: auto.attempt, of: auto.of, action: auto.action, suggestion, signature, ...(resolve ? { resolve } : {}) } },
        onlyFrom: new Set<TaskState>(["escalated"]),
        clock: true,
        guard: async (gate) => {
          const held = (gate?.requested.auto as { held?: unknown } | null | undefined)?.held === true;
          if (!gate || gate.id !== approvalId || gate.kind !== "escalated" || gate.decision !== null || held) throw new TaskMovedError(id, "escalated", ["escalated"]);
        },
        record: [{ kind: "gate.auto_answered", payload }, ...(resolve ? [{ kind: "gate.resolved", payload: { approval: approvalId, signature, ...resolve } }] : [])],
      });
      return true;
    } catch (error) {
      // A person's answer won: nothing was answered twice.
      if (error instanceof TaskMovedError || error instanceof TransitionError) return false;
      throw error;
    }
  }

  /**
   * What the gate_resolve decision makes of a stop: null keeps the table's answer (resolving is off, no decision can run, the kind is not one it
   * answers, or the decision failed). The decision proposes; `resolveGate` checks it. A stop that comes back after a resolution goes to a person.
   */
  private async resolveStop(task: TaskRow, facts: StopFacts, signature: string, approvals: ApprovalRow[]): Promise<Resolution | null> {
    const policy = await this.policyFor(task.repoPath);
    const mode = policy.autoResolve ?? "safe";
    const kind = stopKindOf(facts);
    const decide = this.escalationDecide?.decide ?? null;
    if (mode === "off" || decide === null || !RESOLVABLE_STOPS.has(kind)) return null;
    const resolvedBefore = approvals.some((a) => a.kind === "escalated" && a.response?.by === "machine" && a.response.signature === signature && objectOf(a.response.resolve) !== null);
    if (resolvedBefore) return resolveGate({ mode, kind, answer: null, verdict: "skipped", resolvedBefore });
    const cap = (value: unknown, max: number) => safe(typeof value === "string" ? value : "").slice(0, max);
    const { verdict, answer, recordId } = await judgeCheck(
      decide,
      "gate_resolve",
      {
        kind: "escalation",
        escalation: {
          stage: cap(facts.requested.stage, 40) || task.resumeTo || "implementing",
          summary: cap(facts.requested.summary, 500),
          agentWord: cap(facts.reason, 500),
          output: cap(facts.requested.outputTail ?? facts.requested.failing, 2000),
          facts: [`the stop is of kind ${kind}`, `the machine answered stops on this card ${machineAnswers(approvals).total} times`],
        },
      },
      task.repoPath,
      policy.decisions,
    );
    if (verdict === "skipped") return null;
    const resolution = resolveGate({ mode, kind, answer, verdict, resolvedBefore });
    if (recordId) await this.log(task.id, "gate.resolve_decided", { action: resolution.action, recordId });
    return resolution;
  }

  /** gate_resolve left the stop to a person: the gate drops its automatic answer and says why. */
  private async leaveToPerson(id: string, approvalId: string, why: string): Promise<void> {
    const recorded = await this.store.withTaskLock(id, async (_task, tx) => {
      const open = await tx.findOpenApproval(id);
      if (!open || open.id !== approvalId || open.kind !== "escalated") return null;
      await tx.updateApprovalRequested(open, { ...open.requested, auto: null, autoOff: why, resolve: { action: "person", why } });
      return tx.recordEvent({ taskId: id, kind: "gate.resolved", stageRunId: null, payload: { approval: approvalId, action: "person", why } });
    });
    if (recorded) this.onEvent(recorded);
  }

  /** The commands the last gate's resolution granted, for the one run that follows it: taking them marks the grant used. */
  private async takeGrant(id: string): Promise<string[]> {
    const last = (await this.store.listApprovals(id)).at(-1);
    const resolve = objectOf(last?.response?.resolve);
    if (!last || last.kind !== "escalated" || last.response?.by !== "machine" || resolve?.action !== "grant" || !Array.isArray(resolve.commands)) return [];
    if ((await this.events(id)).some((e) => e.kind === "gate.grant_used" && e.payload.approval === last.id)) return [];
    const commands = resolve.commands.filter((c): c is string => typeof c === "string");
    await this.log(id, "gate.grant_used", { approval: last.id, commands });
    return commands;
  }

  /** The ceiling in money in force for a card: the machine's, or its own, with what approves granted; exempt when lifted. */
  budgetOf(task: TaskRow): TaskBudget {
    return viewOf(this.budget.taskUsd, cardOf(task).ceiling);
  }

  /** A person exempts a card from the machine's ceiling, or gives it a ceiling of its own (`ceilingUsd: null` takes it away). Stored on the card; the grants of earlier approves stay. A card already at its budget gate stays there until a person approves. */
  async setBudget(id: string, input: BudgetInput): Promise<TaskRow> {
    const task = await this.get(id);
    const card = cardOf(task);
    const next = applyCeilingInput(card.ceiling, input);
    const { ceiling: _was, ...rest } = card;
    const empty = next.exempt === undefined && next.ceilingUsd === undefined && (next.grants?.length ?? 0) === 0;
    await this.store.updateTask(id, { card: empty ? rest : { ...rest, ceiling: next } });
    await this.log(id, "budget.set", { exempt: next.exempt === true, ceilingUsd: next.ceilingUsd ?? null, request: input });
    return this.get(id);
  }

  /** A person asks the open escalated gate to wait (`hold`), or to go back to the clock, which then counts its wait afresh. A gate with no automatic answer has nothing to hold. */
  async holdGate(id: string, hold: boolean): Promise<TaskRow> {
    const before = await this.get(id);
    const afterMinutes = (await this.policyFor(before.repoPath)).factory.gates.escalated.auto_after_minutes;
    const recorded = await this.store.withTaskLock(id, async (task, tx) => {
      const open = task.state === "escalated" ? await tx.findOpenApproval(id) : null;
      if (!open || open.kind !== "escalated") throw new NoGateToHoldError(id);
      const auto = open.requested.auto as (Record<string, unknown> & { held?: boolean }) | null | undefined;
      if (!auto || (auto.held === true) === hold) return null;
      const now = new Date();
      const { held: _was, ...rest } = auto;
      const next = hold ? { ...auto, held: true } : { ...rest, at: new Date(now.getTime() + afterMinutes * 60_000).toISOString() };
      await tx.updateApprovalRequested(open, { ...open.requested, auto: next, ...(hold ? {} : { autoFrom: now.toISOString() }) });
      return tx.recordEvent({ taskId: id, kind: hold ? "gate.held" : "gate.released", stageRunId: null, payload: { approval: open.id } });
    });
    if (recorded) this.onEvent(recorded);
    return this.get(id);
  }

  /** Logs the `task.questions` row for these questions unless the task already has one for the same texts (a triage re-run after a crash asks the same). */
  private async postQuestionsOnce(id: string, questions: Array<{ question: string; recommended: string | null }>, by: "machine" | "person"): Promise<boolean> {
    const { body, secret, hash } = questionsComment(questions);
    if ((await this.events(id)).some((e) => e.kind === "task.questions" && e.payload.hash === hash)) return false;
    await this.log(id, "task.questions", { body, secret, hash, by });
    return true;
  }

  /** A person's tap: post the open questions at `awaiting_answers` where the card came from. Idempotent: the same questions are posted once.
   *  Questions that carry a token-shaped string are refused. */
  async postQuestions(id: string): Promise<{ task: TaskRow; posted: boolean }> {
    const task = await this.get(id);
    if (task.state !== "awaiting_answers") throw new NoQuestionsToPostError(id, "the card is not waiting for answers");
    const open = (await this.approvals(id)).find((a) => a.kind === "awaiting_answers" && a.decision === null);
    const questions = (Array.isArray(open?.requested.questions) ? open!.requested.questions : []) as Array<{ question?: unknown; recommended?: unknown }>;
    const clean = questions.flatMap((q) => (typeof q.question === "string" ? [{ question: q.question, recommended: typeof q.recommended === "string" ? q.recommended : null }] : []));
    if (clean.length === 0) throw new NoQuestionsToPostError(id);
    if (questionsComment(clean).secret) throw new QuestionsCarrySecretError(id);
    return { task, posted: await this.postQuestionsOnce(id, clean, "person") };
  }

  /** The latest finished run of a stage for a task, with the detail it ended with. */
  async latestStageFinish(id: string, stage: TaskState): Promise<{ runId: string; detail?: Record<string, unknown> } | null> {
    const finished = await this.store.findFinishedEvents(id);
    const latest = finished.find((event) => event.payload.stage === stage && event.stageRunId);
    if (!latest?.stageRunId) return null;
    const detail = latest.payload.detail;
    return {
      runId: latest.stageRunId,
      ...(detail && typeof detail === "object" ? { detail: detail as Record<string, unknown> } : {}),
    };
  }

  /** The newest slice ledger any implementing run of the task left on its finish row. A run that ended before it had one (a head-moved stop, a tests step that
   *  failed) leaves none, and a resumed run must not start empty because the newest row is such a run. */
  async latestLedger(id: string): Promise<Ledger | null> {
    for (const event of await this.store.findFinishedEvents(id)) {
      if (event.payload.stage !== "implementing") continue;
      const ledger = Ledger.safeParse(objectOf(event.payload.detail)?.ledger);
      if (ledger.success) return foldLanded(ledger.data, await this.landedRows(id, event.at));
    }
    return foldLanded(null, await this.landedRows(id));
  }

  /** The machine's rows of what parallel writers landed on the card's branch (RFC 0014), oldest first; `since` keeps those after a run's finish row, whose ledger already holds the earlier ones. */
  private async landedRows(id: string, since?: Date): Promise<Record<string, unknown>[]> {
    return (await this.store.listEvents(id)).filter((e) => e.kind === "build.writer" && (since === undefined || e.at > since)).map((e) => e.payload);
  }

  /** The card's numbers: the branch's diff after a writable pass, tests passed/total after verifying. */
  private async recordTriad(id: string, stage: TaskState, status: string, result: StageResult): Promise<void> {
    const patch: Partial<TaskRow> = {};
    if ((stage === "implementing" || stage === "verifying") && status === "passed" && result.workspace?.worktreePath) {
      const task = await this.store.getTask(id);
      const diff = await this.diffStat(result.workspace.worktreePath, task?.repoPath ?? null).catch(() => null);
      if (diff) Object.assign(patch, { diffAdded: diff.added, diffRemoved: diff.removed });
    }
    const results = (result.detail as { results?: unknown } | undefined)?.results;
    if (stage === "verifying" && Array.isArray(results)) {
      const passed = results.filter((r) => (r as { outcome?: string }).outcome === "pass").length;
      Object.assign(patch, { testsPassed: passed, testsTotal: results.length });
    }
    if (Object.keys(patch).length > 0) await this.store.updateTask(id, patch);
  }

  /** Reverts the commit the latest verifying run added (its tests), when it added one. Returns
   *  the escalation reason when the revert fails, else null. */
  private async undoVerifyingTests(id: string): Promise<string | null> {
    const runs = await this.store.listStageRuns(id);
    const verifying = runs.filter((r) => r.stage === "verifying" && r.outputCommit && r.outputCommit !== r.inputCommit).at(-1);
    const task = await this.store.getTask(id);
    if (!verifying?.outputCommit || !task?.worktreePath) return null;
    // Reverted already, on an earlier test change of the same card: a second revert has nothing to undo (git answers "nothing to commit").
    const commit = verifying.outputCommit;
    if ((await this.events(id)).some((e) => e.kind === "tests.reverted" && e.payload.commit === commit)) return null;
    // A commit not on the card's branch has nothing to undo: a reviewer's commit Verify kept off the branch, or one a rebuilt branch left behind
    // (DISCOVER-308 escalated on git's "bad object"). Only a sure "not on the branch" skips it; a head git cannot read reverts as before.
    const head = this.git.headCommit ? await this.git.headCommit(task.worktreePath).catch(() => null) : null;
    const onBranch = head && this.git.isAncestor ? await this.git.isAncestor(task.worktreePath, commit, head).catch(() => null) : null;
    if (onBranch === false) {
      await this.log(id, "tests.revert_skipped", { commit, stageRunId: verifying.id, reason: "the commit is not on the card's branch" });
      return null;
    }
    try {
      await this.revertCommit(task.worktreePath, verifying.outputCommit);
      await this.log(id, "tests.reverted", { commit: verifying.outputCommit, stageRunId: verifying.id });
      return null;
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      return `could not revert verifying's tests ${verifying.outputCommit}: ${message}`;
    }
  }

  /** The cards this card depends on in another repository that have an open PR: what each one changes, for Build. A part of a ticket across repositories
   *  starts once its dependency's PR is open (stack.ts), so it reads that PR's diff, not code its own checkout has. */
  async dependencyChanges(id: string): Promise<{ repo: string; pr: string; summary: string; diff: string }[]> {
    const task = await this.get(id);
    const out: { repo: string; pr: string; summary: string; diff: string }[] = [];
    for (const depId of cardOf(task).dependsOn ?? []) {
      const dep = await this.store.getTask(depId);
      if (!dep?.repoPath || dep.repoPath === task.repoPath) continue;
      const opened = (await this.store.listEvents(depId)).findLast((e) => e.kind === "stage.pr.opened" && Number.isInteger(e.payload.number));
      if (!opened) continue;
      const number = opened.payload.number as number;
      const brief = approvedPlan(await this.approvals(depId))?.brief;
      const diff = this.dependencyDiff ? await this.dependencyDiff(dep.repoPath, number).catch(() => "") : "";
      out.push({
        repo: dep.repo ?? dep.repoPath,
        pr: typeof opened.payload.url === "string" ? opened.payload.url : `#${number}`,
        summary: `${dep.title}\n\n${brief || dep.description}`.slice(0, 2000),
        diff: diff.slice(0, 24_000),
      });
    }
    return out;
  }

  /** The numbers of the PRs the machine opened for the card (its `pr.opened` rows), oldest first, so a stage can tell that one of them merged. */
  private async recordedPrs(id: string): Promise<number[]> {
    const numbers = (await this.store.listEvents(id)).flatMap((e) => (e.kind === "stage.pr.opened" && Number.isInteger(e.payload.number) ? [e.payload.number as number] : []));
    return [...new Set(numbers)];
  }

  /** What the draft PR's body is fed: the rows of the stages that ran before Deliver. */
  private async prFacts(id: string): Promise<NonNullable<StageContext["prFacts"]>> {
    const [task, runs, events] = await Promise.all([this.get(id), this.store.listStageRuns(id), this.store.listEvents(id)]);
    const parts = await this.partsOf(id);
    return { ...prFactsOf(task, runs, events, await this.store.listApprovals(id)), ...(parts ? { parts } : {}) };
  }

  /** A part of a ticket split across repositories: its position, its origin's Jira key and the other parts' open PRs, for its PR's body.
   *  Undefined for a card that is no part, or a part of a split whose parts all live in one repository. */
  async partsOf(id: string): Promise<{ n: number; of: number; ticket: string | null; others: Array<{ repo: string; pr: string }> } | undefined> {
    const task = await this.get(id);
    const card = cardOf(task);
    if (!card.splitFrom || !card.splitPart) return undefined;
    const origin = await this.store.getTask(card.splitFrom);
    if (!origin) return undefined;
    const others: Array<{ repo: string; pr: string }> = [];
    let across = false;
    for (const sibling of cardOf(origin).splitInto ?? []) {
      if (sibling === id) continue;
      const row = await this.store.getTask(sibling);
      if (!row) continue;
      if (row.repoPath !== task.repoPath) across = true;
      const opened = (await this.store.listEvents(sibling)).findLast((e) => e.kind === "stage.pr.opened" && typeof e.payload.url === "string");
      if (opened) others.push({ repo: row.repo ?? row.repoPath ?? "", pr: opened.payload.url as string });
    }
    return across ? { n: card.splitPart.n, of: card.splitPart.of, ticket: origin.jira?.key ?? null, others } : undefined;
  }

  /** The failures the browser run's or CI's loop may have before a person is asked: the repository's `verify.e2e_rounds` or `verify.ci_rounds`. */
  /** Whether the Build run that just finished committed more of the plan's slices than the Build run before it. Its own finish row is the
   *  newest (runStage writes it); a ledger with another slice count is another plan's, and counts from none. */
  private async buildProgressed(id: string): Promise<boolean> {
    const slicesOf = (row: EventRow | undefined) => {
      const slices = objectOf(objectOf(row?.payload.detail)?.slices);
      const done = Number(slices?.done);
      const total = Number(slices?.total);
      return Number.isFinite(done) && Number.isFinite(total) ? { done, total } : null;
    };
    const rows = (await this.store.findFinishedEvents(id)).filter((e) => e.payload.stage === "implementing");
    const now = slicesOf(rows[0]);
    if (!now) return false;
    const before = slicesOf(rows[1]);
    return now.done > (before && before.total === now.total ? before.done : 0);
  }

  /** Why a too_complex stop does not earn the stronger engine's one run, or null when it does (`strongerVerdict`). Logs the reason as a `build.stronger_skipped` row. */
  private async strongerSkipped(id: string, result: StageResult, progressed: boolean): Promise<string | null> {
    const task = await this.get(id);
    const { runs, events } = await this.budgetRows(id);
    const budget = buildBudget(runs, events, await this.buildLimitsOf(id, task.repoPath));
    // A spent budget replaces the run's result with its own, so the run's own finish row is read too: what the run found is on it.
    const last = (await this.store.findFinishedEvents(id)).find((e) => e.payload.stage === "implementing");
    const environmental = [result.detail ?? {}, objectOf(last?.payload.detail) ?? {}].some((detail) => detail.envBroken === true || detail.fault === "environment" || objectOf(detail.sweep)?.environmental === true);
    const verdict = strongerVerdict({ consecutiveReds: budget.consecutiveReds, progressed, environmental, budgetSpent: budget.spent });
    if (verdict.warranted) return null;
    await this.log(id, "build.stronger_skipped", { why: verdict.why, consecutiveReds: budget.consecutiveReds, progressed, environmental, ...(budget.spent ? { budget: budget.spent } : {}) });
    return verdict.why;
  }

  private async loopCap(id: string, stage: TaskState, result: StageResult): Promise<{ loopCap?: number }> {
    if (result.outcome !== "fail" || (stage !== "e2e" && stage !== "ci_watch")) return {};
    const { verify } = (await this.policyFor((await this.get(id)).repoPath)).factory;
    return { loopCap: stage === "ci_watch" ? verify.ci_rounds : verify.e2e_rounds };
  }

  /** What Verify's failure (and the e2e stage's design failure) tells the transition about its blocker findings: their set, and the rounds Build may have on one set (`verify.build_rounds`). */
  private async blockerSet(id: string, stage: TaskState, result: StageResult): Promise<{ findingSet?: string; buildRounds?: number; design?: true }> {
    // The e2e stage's design blockers (the parity review's, `step: "design"`) are counted in the same-set rounds; any other e2e failure keeps the browser loop's cap.
    const design = stage === "e2e" && result.detail?.step === "design";
    if ((stage !== "verifying" && !design) || result.outcome !== "fail") return {};
    const key = blockerSetKey(result.findings ?? []);
    if (!key) return design ? { design: true } : {};
    return { findingSet: key, buildRounds: (await this.policyFor((await this.get(id)).repoPath)).factory.verify.build_rounds, ...(design ? { design: true as const } : {}) };
  }

  /** What a failed Verify run names (`verifyItemsOf`), for the transition's progress rule (`verify.stall_rounds`), and the round as a `verify.round` row:
   *  what the fix round before it fixed, what failed again and what is new. A failure that was only the environment is `envOnly`; a run that never
   *  answered keeps its own path. */
  private async verifyRound(id: string, stage: TaskState, result: StageResult): Promise<{ items?: string[]; stallRounds?: number; envOnly?: true }> {
    if (stage !== "verifying" || result.outcome !== "fail") return {};
    if (result.detail?.runFailed === true && (result.findings ?? []).length === 0) return {};
    const { items, envOnly } = verifyItemsOf(result);
    if (envOnly) return { envOnly: true };
    if (items.length === 0) return {};
    const task = await this.get(id);
    const round = verifyProgress(task.retries.verifyItems, items);
    const cap = (list: string[]) => list.slice(0, 20);
    await this.log(id, "verify.round", { progress: round.progress, fixed: cap(round.fixed), still: cap(round.still), new: cap(round.new) });
    return { items, stallRounds: (await this.policyFor(task.repoPath)).factory.verify.stall_rounds };
  }

  /** `certainRepeat` over this card's runs of the stage: the answers of a person (a go-ahead, a plan, a test change) start the count again. */
  private async certainRepeatReason(id: string, stage: TaskState): Promise<string | null> {
    const answered = (await this.store.listApprovals(id)).filter((a) => a.decision !== null && a.decidedAt !== null && a.response?.by !== "machine").map((a) => a.decidedAt!.getTime());
    const task = await this.get(id);
    const head = this.headOf && task.worktreePath ? await this.headOf(task.worktreePath).catch(() => null) : null;
    return certainRepeat({ runs: await this.stageRuns(id), head, since: answered.length > 0 ? Math.max(...answered) : 0, stage });
  }

  /** The stuck detector's attempt-level rule: a stage that just failed for the third time in a
   *  row with the very same error is going nowhere; a human is cheaper than the rest of the
   *  retry cap. Returns the escalation reason, or null when the failures differ. */
  private async stuckReason(id: string, stage: TaskState): Promise<string | null> {
    // Counted from the last approved escalation: a person's go-ahead asks for a retry, so failures before it are not this loop's.
    const since = await this.lastGoAhead(id);
    const finished = (await this.store.findFinishedEvents(id)).filter((e) => e.at.getTime() > since);
    const errors: string[] = [];
    for (const event of finished) {
      if (event.payload.stage !== stage) continue;
      if (event.payload.status !== "failed") break;
      const detail = event.payload.detail as { error?: unknown } | undefined;
      const error = typeof detail?.error === "string" ? detail.error.trim() : typeof event.payload.error === "string" ? event.payload.error.trim() : "";
      if (!error) break;
      errors.push(error);
      if (errors.length === STUCK_REPEATS) break;
    }
    if (errors.length < STUCK_REPEATS || new Set(errors).size !== 1) return null;
    return `stuck: ${stage} failed the same way ${STUCK_REPEATS} times: ${errors[0]}`;
  }

  /** The findings the latest verifying, ci_watch or failed implementing run stored on its
   *  `stage.finished` event. */
  private async latestVerifyingFindings(id: string): Promise<Finding[]> {
    const finished = await this.store.findFinishedEvents(id);
    // Whichever failed last is what the implementer is being re-run for: a red gate, or its
    // own previous attempt (e.g. it changed a locked test file and the commit was undone).
    const latest = finished.find(
      (event) =>
        event.payload.stage === "verifying" ||
        event.payload.stage === "ci_watch" ||
        // A card sent back from the browser run is handed that run's own findings, not the last Verify pass's.
        (event.payload.stage === "e2e" && event.payload.status === "failed") ||
        // Deliver kept a merge that needs code: its findings say what (DISCOVER-307).
        (event.payload.stage === "delivering" && (event.payload.detail as { rebuild?: unknown } | undefined)?.rebuild === true) ||
        (event.payload.stage === "implementing" && event.payload.status === "failed"),
    );
    // A card sent back from the design sign-off is handed the gate's open design findings and the person's note, when that answer is newer than anything above.
    const signoff = (await this.approvals(id)).findLast((a) => a.kind === "awaiting_design" && a.decision === "sent_back" && a.decidedAt !== null);
    if (signoff?.decidedAt && (!latest || signoff.decidedAt.getTime() > latest.at.getTime())) {
      const open = (Array.isArray(objectOf(signoff.requested.design)?.findings) ? (objectOf(signoff.requested.design)!.findings as unknown[]) : []).filter((f) => objectOf(objectOf(f)?.resolution)?.status !== "waived") as Finding[];
      const note = signoff.reason?.trim() ?? "";
      const flat = note.replace(/\s+/g, " ").slice(0, 300);
      return [...open, ...(note ? [{ path: "design", line: 0, severity: "should_fix", title: `Design sign-off: ${flat}`, body: note, confidence: 1, category: "design" as const }] : [])];
    }
    // The pack runner reports findings at the result's top level; a stub or an older event
    // may carry them inside detail.
    const detail = latest?.payload.detail as { findings?: unknown } | undefined;
    const findings = latest?.payload.findings ?? detail?.findings;
    // Verify's unmet cases ride along as findings: the fix round reads exactly which cases do not hold.
    const unmet = latest?.payload.stage === "verifying" ? unmetCaseFindings(detail as Record<string, unknown> | undefined) : [];
    return [...(Array.isArray(findings) ? (findings as Finding[]) : []), ...unmet];
  }

  /** The decided reason of a Build escalation, or null when this move is not one. The move is previewed through the pure `transition` so that
   *  an escalation the machine makes (the run cap, the loop cap) is decided too. */
  private async decideBuildEscalation(id: string, result: StageResult, planned: PipelineEvent, why: { secondScopeRed: boolean; stuck: string | null; loopGuard: LoopStop | null }): Promise<{ decision: DecidedEscalation; reasonText: string; budgetSpent: boolean } | null> {
    if (planned.type !== "stage_done" || result.rateLimited) return null;
    const task = await this.get(id);
    if (task.route !== "feature") return null;
    let preview: Step | null = null;
    try {
      preview = transition(task, planned);
    } catch {
      return null;
    }
    if (planned.outcome !== "escalated" && preview.state !== "escalated") return null;
    const detail = result.detail ?? {};
    const text = (value: unknown): string => (typeof value === "string" ? value : "");
    const reasonText = text(planned.reason) || preview.reason || "Build escalated";
    const budget = objectOf(detail.budget);
    // The tests step and the parallel build flag a spent budget with `budgetSpent` and no numbers: the machine's result too, never the agent's (MA-003).
    const machineBudget = budget !== undefined || detail.budgetSpent === true;
    const last = (await this.store.findFinishedEvents(id)).find((e) => e.payload.stage === "implementing");
    const lastDetail = objectOf(last?.payload.detail);
    const agentReason = EscalationReason.safeParse(detail.escalation);
    const limits = await this.buildLimitsOf(id, task.repoPath);
    const decision = await withTask(id, async () => (namesSlack(task) && holdSlackText(), decideEscalation({
      stage: "implementing",
      summary: text(detail.summary) || reasonText,
      // A spent budget is the machine's own result, with no run behind it: no agent said it, so it is not "the agent's own words" (the numbers reach the judge as a fact).
      agent: machineBudget ? {} : { ...(agentReason.success ? { reason: agentReason.data } : {}), text: text(detail.reason) },
      output: text(detail.error) || text(detail.output) || text(lastDetail?.error) || text(lastDetail?.output),
      facts: {
        ...(why.secondScopeRed ? { scopeTwice: true } : {}),
        ...(detail.envBroken === true ? { envBroken: true } : {}),
        // Set by the pack runner when the ui-designer's end decided it (RFC 0013): the agent's own words never do.
        ...(detail.escalationFact === "merge_conflict" ? { mergeConflict: true } : {}),
        ...(detail.escalationFact === "design_budget" ? { designBudget: true } : {}),
        ...(detail.headMoved === true ? { headMoved: true } : {}),
        ...(detail.escalation === "guard_blocked" ? { guardBlocked: true } : {}),
        ...(why.loopGuard ? { loopGuard: why.loopGuard } : {}),
        ...(budget ? { budget: { spent: String(budget.spent), numbers: `${String(budget.iterations)} of ${limits.max_iterations} iterations, ${budget.tokens === null ? "tokens not counted" : `${String(budget.tokens)} of ${limits.max_tokens} tokens`}, ${String(budget.minutes)} of ${limits.max_minutes} minutes`, consecutiveReds: Number(budget.consecutiveReds ?? 0) } } : {}),
        notes: [
          ...(why.stuck ? ["the stuck detector stopped the same failure repeating"] : []),
          ...(!budget && detail.budgetSpent === true ? ["Build's budget is spent: the card has no minutes left for the next run"] : []),
          ...(planned.outcome !== "escalated" ? [`the machine escalated: ${preview.reason ?? "a cap was reached"}`] : []),
        ],
      },
      decide: this.escalationDecide.decide,
      repoPath: task.repoPath,
      overrides: (await this.policyFor(task.repoPath)).decisions,
    })));
    // Build's own budget flag (the pipeline's `budget`, or the tests step's `budgetSpent`): the gate this ends at is labelled `budget`, not by the decision.
    return { decision, reasonText, budgetSpent: machineBudget };
  }

  /** How many implementing runs of the card ended in a scope red (a blocker the scope check found). */
  /** Scope reds since a person last approved an escalation: an approval is the person's go-ahead, so the next run gets its fix pass again (DISC-53:
   *  four false reds, before the merge-base fix, made the first real one escalate at once). */
  private async scopeReds(id: string): Promise<number> {
    const since = await this.lastGoAhead(id);
    return (await this.store.findFinishedEvents(id)).filter((e) => e.payload.stage === "implementing" && objectOf(e.payload.detail)?.scopeRed === true && e.at.getTime() > since).length;
  }

  /** When a person last approved an escalation of this card (epoch ms; 0 for never): the loop guards count from there, since the approval asks for a retry. */
  private async lastGoAhead(id: string): Promise<number> {
    // The machine's own answers are no go-ahead: only a person's approve gives the guards their fresh start.
    const approved = (await this.store.listApprovals(id)).filter((a) => a.kind === "escalated" && a.decision === "approved" && a.decidedAt !== null && a.response?.by !== "machine").map((a) => a.decidedAt!.getTime());
    return approved.length > 0 ? Math.max(...approved) : 0;
  }

  /** The commit the card's first implementing run started from, from the machine's own `stage_runs` rows (the host read it before the container ran); undefined before any run has one. */
  private async firstInputCommitOf(id: string, task?: TaskRow): Promise<string | undefined> {
    const runs = (await this.stageRuns(id)).filter((r) => r.stage === "implementing" && (r.baseCommit ?? r.inputCommit) && /^[0-9a-f]{7,64}$/.test((r.baseCommit ?? r.inputCommit)!)).sort((a, b) => a.startedAt.getTime() - b.startedAt.getTime());
    // The run's base is the commit its first container started from; `inputCommit` alone would be the tests commit once the implementer began on it.
    const bases = runs.map((r) => (r.baseCommit ?? r.inputCommit)!);
    if (bases.length === 0) return undefined;
    // A card the machine moved to the latest default branch before it had commits of its own (pack-runner) starts again from there: the newest run
    // base at or under the branch's base. A tests commit or a card commit is never under it, so a card that was not moved keeps its first base.
    const { worktreePath, repoPath } = task ?? {};
    // A card the sweep rebased onto the latest default branch (its base was red too) starts from that new base while its branch still holds it.
    // A logged move whose base the branch does not hold never stuck (a run moved the card in its container, then stopped: DISCOVER-300), so the
    // newest move the branch holds wins.
    const moves = (await this.events(id)).filter((e) => e.kind === "build.rebased_on_default" || e.kind === "card.on_latest_default").map((e) => e.payload.base).filter((b): b is string => typeof b === "string" && /^[0-9a-f]{7,64}$/.test(b));
    const head = moves.length > 0 && worktreePath && this.git.headCommit ? await this.git.headCommit(worktreePath).catch(() => null) : null;
    if (head && worktreePath && this.git.isAncestor) {
      for (const base of [...moves].reverse()) {
        if (base === head || (await this.git.isAncestor(worktreePath, base, head).catch(() => false))) return base;
      }
    }
    const under = worktreePath && repoPath && this.git.branchBase && this.git.isAncestor ? await this.git.branchBase(worktreePath, repoPath).catch(() => null) : null;
    if (under && worktreePath) {
      for (const base of [...bases].reverse()) {
        if (base === under || (await this.git.isAncestor!(worktreePath, base, under).catch(() => false))) return base;
      }
    }
    return bases[0];
  }

  /** The sha of the tests commit the machine itself made, from the newest implementing finish row that kept one (a sha, nothing else); undefined when there is none. */
  /** Whether a plan was approved after the implementing run that made the tests commit: the first finish row that recorded a tests commit, then
   *  any plan approval after it in the stream. */
  private async planChangedSinceTestsOf(id: string): Promise<boolean> {
    const events = await this.events(id);
    const made = events.findIndex((e) => e.kind === "stage.finished" && e.payload.stage === "implementing" && typeof objectOf(objectOf(e.payload.detail)?.testsStep)?.commit === "string" && objectOf(objectOf(e.payload.detail)?.testsStep)?.resumed !== true);
    if (made === -1) return false;
    return events.slice(made + 1).some((e) => e.kind === "transition" && e.payload.from === "awaiting_approval" && e.payload.event === "approved");
  }

  /** The locked test files a person approved changing: those every test-change request names, each one a plan was approved after, and each
   *  existing test the approved plan names by its exact path (a change that retires code changes its tests, and the plan said so). They add
   *  up: approving a second request does not lock the first one's files again. The tests step's own tests stay locked unless a request names
   *  them, and a folder in the plan unlocks nothing. */
  /** The files outside the plan that the card's earlier Build runs declared, in runs whose scope check did not fail (DISC-53: a later run measures the
   *  card's whole change since its start, and an accepted declaration read as undeclared). */
  private async acceptedOutOfMapOf(id: string): Promise<string[]> {
    const paths = new Set<string>();
    for (const event of await this.store.findFinishedEvents(id)) {
      if (event.payload.stage !== "implementing") continue;
      const detail = objectOf(event.payload.detail);
      if (detail?.scopeRed === true) continue;
      const outOfMap = objectOf(detail?.answer)?.outOfMap;
      if (!Array.isArray(outOfMap)) continue;
      for (const entry of outOfMap) {
        const path = objectOf(entry)?.path;
        if (typeof path === "string" && path) paths.add(path);
      }
    }
    // What a parallel writer declared, when its commits landed: no finish row of its own carries it.
    for (const payload of await this.landedRows(id)) for (const path of landedOutOfMap(payload)) paths.add(path);
    // A file the machine settled in a conflict with the default branch (a merge round) is no change of the card's own: never out of scope.
    const settled = [...new Set((await this.events(id)).filter((e) => e.kind === "card.conflicts_settled").flatMap((e) => (Array.isArray(e.payload.files) ? e.payload.files : [])).filter((f): f is string => typeof f === "string" && f !== ""))];
    if (settled.some((f) => !paths.has(f))) await this.log(id, "scope.conflict_files", { files: settled.slice(0, 200), reason: "settled a conflict with the default branch" });
    for (const path of settled) paths.add(path);
    return [...paths];
  }

  /** Of the test files the loop guard named, those that are locked (the tests commit's files) and not unlocked since: the ones a person would have to approve changing. */
  private async lockedTestsHit(id: string, named: readonly string[]): Promise<string[]> {
    const events = await this.events(id);
    const locked = new Set(events.filter((e) => e.kind === "stage.finished" && e.payload.stage === "implementing").flatMap((row) => {
      const testsStep = objectOf(objectOf(row.payload.detail)?.testsStep);
      return Array.isArray(testsStep?.scenarioTests) ? testsStep.scenarioTests.map((t) => String(objectOf(t)?.file ?? "")) : [];
    }).filter(Boolean));
    const unlocked = new Set(await this.unlockedTestsOf(id));
    return [...new Set(named)].filter((file) => locked.has(file) && !unlocked.has(file));
  }

  private async unlockedTestsOf(id: string): Promise<string[]> {
    const events = await this.events(id);
    const isFinishedBuild = (e: EventRow) => e.kind === "stage.finished" && e.payload.stage === "implementing";
    // The tests commit's files, which a test named without its folder resolves against: from every Build finish, since a resumed run
    // whose plan was renumbered maps no scenario to a file, and only the run that wrote the tests recorded them all.
    const locked = [...new Set(events.filter(isFinishedBuild).flatMap((row) => {
      const testsStep = objectOf(objectOf(row.payload.detail)?.testsStep);
      return Array.isArray(testsStep?.scenarioTests) ? testsStep.scenarioTests.map((t) => String(objectOf(t)?.file ?? "")) : [];
    }).filter(Boolean))];
    const pairs = lockedPairsOf(events);
    const unlocked = new Set<string>();
    // Event ids are bigints as strings: order by position in the stream, never by comparing the ids as text.
    events.forEach((e, at) => {
      if (e.kind !== "transition" || e.payload.to !== "test_design" || e.payload.outcome !== "test_change") return;
      const approvedAfter = events.slice(at + 1).some((x) => x.kind === "transition" && x.payload.from === "awaiting_approval" && x.payload.event === "approved");
      if (!approvedAfter) return;
      // The request is on the Build finish row just before this move.
      // A request the loop guard raised on locked tests is a row of its own, logged after the finish row.
      const finished = events.slice(0, at).findLast((x) => (isFinishedBuild(x) && typeof objectOf(x.payload.detail)?.request === "string") || (x.kind === "build.test_change_request" && typeof x.payload.request === "string"));
      const request = finished?.kind === "build.test_change_request" ? finished.payload.request : objectOf(finished?.payload.detail)?.request;
      const named = testPathsIn(String(request ?? ""), locked);
      for (const path of named) unlocked.add(path);
      // A request that names scenarios and no file: the tests the tests commit tagged for those scenarios (a scenario named next to a file is only context).
      if (named.length === 0) for (const id of scenarioIdsIn(String(request ?? ""))) for (const t of pairs) if (t.scenario === id) unlocked.add(t.file);
    });
    // Test files a person unlocked when approving a stopped card.
    for (const e of events) if (e.kind === "tests.unlocked" && Array.isArray(e.payload.files)) for (const file of e.payload.files) if (typeof file === "string") unlocked.add(file);
    const approved = (await this.store.listApprovals(id)).findLast((a) => a.kind === "awaiting_approval" && a.decision === "approved");
    const plan = Plan.safeParse(approved?.requested.plan);
    const planned = plan.success ? plan.data.steps.flatMap((step) => step.touchpoints) : (Array.isArray(approved?.requested.slices) ? approved.requested.slices : []).flatMap((slice) => (Array.isArray(objectOf(slice)?.touchpoints) ? (objectOf(slice)!.touchpoints as unknown[]).map(String) : []));
    for (const path of planned) {
      const exactFile = /\/[^/]+\.[A-Za-z0-9]+$/.test(path) && !path.startsWith("/") && !path.includes("..");
      if (exactFile && looksLikeTestPath(path) && !locked.includes(path)) unlocked.add(path);
    }
    return [...unlocked];
  }

  /** The scenarios the tests step recorded as already holding, from the newest implementing finish row that kept a tests commit. */
  private async testsHoldsTodayOf(id: string): Promise<string[]> {
    for (const finished of await this.store.findFinishedEvents(id)) {
      if (finished.payload.stage !== "implementing") continue;
      const step = objectOf(objectOf(finished.payload.detail)?.testsStep);
      if (typeof step?.commit !== "string") continue;
      const held = Array.isArray(step.holdsToday) ? step.holdsToday : [];
      return held.map((h) => objectOf(h)?.scenario).filter((s): s is string => typeof s === "string");
    }
    return [];
  }

  /** The card's tests commit and start as its branch holds them (GitPort.cardAnchor), with the recorded tests commit as a hint; null with no
   *  worktree or no tests commit on the branch, where the records stay in force. */
  private async anchorOf(task: TaskRow): Promise<{ testsCommit: string; start: string } | null> {
    if (!task.worktreePath || !this.git.cardAnchor) return null;
    const hint = (await this.testsCommitOf(task.id)) ?? null;
    return this.git.cardAnchor(task.worktreePath, task.id.slice(0, 8), hint).catch(() => null);
  }

  private async testsCommitOf(id: string): Promise<string | undefined> {
    for (const finished of await this.store.findFinishedEvents(id)) {
      if (finished.payload.stage !== "implementing") continue;
      const commit = objectOf(objectOf(finished.payload.detail)?.testsStep)?.commit;
      if (typeof commit === "string" && /^[0-9a-f]{7,64}$/.test(commit)) return followTestsCommit(commit, await this.testsRenamesOf(id));
    }
    return undefined;
  }

  /** The renames of the tests commit the machine logged when it replayed the card (a move onto the latest default branch, the sweep's rebase, a
   *  remap in the tests step), oldest first. A finish row written during the run that moved may still name the old sha (DISCOVER-301). */
  private async testsRenamesOf(id: string): Promise<Array<{ from: string; to: string }>> {
    const sha = (v: unknown): v is string => typeof v === "string" && /^[0-9a-f]{7,64}$/.test(v);
    return (await this.events(id)).flatMap((e) => {
      if (e.kind === "card.on_latest_default" || e.kind === "build.rebased_on_default") return sha(e.payload.testsFrom) && sha(e.payload.testsCommit) ? [{ from: e.payload.testsFrom, to: e.payload.testsCommit }] : [];
      if (e.kind === "build.tests_commit_remapped") return sha(e.payload.from) && sha(e.payload.to) ? [{ from: e.payload.from, to: e.payload.to }] : [];
      return [];
    });
  }

  /** Build's budget now, counted from the last fresh budget: whether it is spent and the minutes left. Read between the fix runs of a failed sweep. */
  async buildBudgetState(id: string): Promise<{ spent: boolean; minutesLeft: number }> {
    const task = await this.get(id);
    const { runs, events } = await this.budgetRows(id);
    const budget = buildBudget(runs, events, await this.buildLimitsOf(id, task.repoPath));
    return { spent: budget.spent !== null, minutesLeft: budget.minutesLeft };
  }

  /** The card's design budget now (RFC 0013): the designer runs since the last `design.budget_reset`, against the repo's `design.budget`. */
  async designBudgetState(id: string): Promise<DesignBudget> {
    const task = await this.get(id);
    return designBudget(await this.events(id), designSettings((await this.policyFor(task.repoPath)).design).budget);
  }

  /** The shas the machine picked onto the card's branch for the ui-designer, from its own `build.helper_picked` rows (RFC 0013, phase 5). */
  async helperPicked(id: string): Promise<string[]> {
    return (await this.events(id)).filter((e) => e.kind === "build.helper_picked").flatMap((e) => (Array.isArray(e.payload.picked) ? e.payload.picked.filter((sha): sha is string => typeof sha === "string") : []));
  }

  /** The design findings a person waived on this card (id and a hash of what each said), from its own `design.waived` rows: a later round that raises the same difference again keeps it waived. A row with no hash is left out. */
  async designWaived(id: string): Promise<Waiver[]> {
    const rows = (await this.events(id)).filter((e) => e.kind === "design.waived").flatMap((e) => (typeof e.payload.id === "string" && typeof e.payload.hash === "string" && e.payload.hash !== "" ? [{ id: e.payload.id, hash: e.payload.hash }] : []));
    return rows.filter((r, i) => rows.findIndex((o) => o.id === r.id && o.hash === r.hash) === i);
  }

  /** Whether a person turned the designer agents off for this card (approving a `design_budget` escalation with design off). */
  async designCardOff(id: string): Promise<boolean> {
    return (await this.events(id)).some((e) => e.kind === "design.card_off");
  }

  /** Build's limits for this card: the repo's, scaled up by the approved plan's slices (scaledBuildLimits), so a big plan's budget fits it. */
  private async buildLimitsOf(id: string, repoPath: string | null): Promise<BuildLimits> {
    const limits = (await this.policyFor(repoPath)).factory.build;
    const approved = (await this.store.listApprovals(id)).findLast((a) => a.kind === "awaiting_approval" && a.decision === "approved");
    const slices = Array.isArray(approved?.requested.slices) ? approved.requested.slices.length : Array.isArray(objectOf(approved?.requested.plan)?.steps) ? (objectOf(approved?.requested.plan)!.steps as unknown[]).length : 0;
    return scaledBuildLimits(limits, slices);
  }

  /** The minutes of Build's budget the card has left. */
  private async buildMinutesLeft(id: string, repoPath: string | null): Promise<number> {
    const limits = await this.buildLimitsOf(id, repoPath);
    const { runs, events } = await this.budgetRows(id);
    return buildBudget(runs, events, limits).minutesLeft;
  }

  /** The rows Build's budget counts: all of them, or only those after the last `build.budget_reset` (the stronger model's one run starts a fresh budget, counted from its own start). */
  private async budgetRows(id: string): Promise<{ runs: StageRunRow[]; events: EventRow[] }> {
    const [runs, events] = await Promise.all([this.stageRuns(id), this.events(id)]);
    return budgetRowsOf(runs, events);
  }

  /** The result of a Build whose budget is spent (a person decides; no run is made), or null while there is budget. Logs the numbers as a `build.budget` row. */
  private async spentBuildBudget(id: string): Promise<StageResult | null> {
    const task = await this.get(id);
    if (task.route !== "feature") return null;
    const limits = await this.buildLimitsOf(id, task.repoPath);
    const { runs, events } = await this.budgetRows(id);
    const budget = buildBudget(runs, events, limits);
    if (!budget.spent) return null;
    const numbers = { iterations: budget.iterations, tokens: budget.tokens, minutes: budget.minutes, consecutiveReds: budget.consecutiveReds, limits };
    await this.log(id, "build.budget", { spent: budget.spent, ...numbers });
    const said = { iterations: `${budget.iterations} of ${limits.max_iterations} iterations`, tokens: `${budget.tokens} of ${limits.max_tokens} tokens`, minutes: `${budget.minutes} of ${limits.max_minutes} minutes` }[budget.spent];
    return { outcome: "escalated", detail: { reason: `Build's budget is spent: ${said} (${budget.spent}); ${budget.tokensCounted ? "" : "tokens not counted; "}a limit that was reached, not a sign the card is too complex; approving gives Build a fresh budget`, budget: { spent: budget.spent, ...numbers } } };
  }

  /** When the plan stage runs because a plan was found wrong (the last move into it was a `plan_wrong`): who raised it, why, and what the raising
   *  stage's last run said, flattened and capped (`replanOf`). Null for any other run of the plan stage. */
  private async replanEvidence(id: string): Promise<ReturnType<typeof replanOf> | null> {
    // A person retrying an escalated plan stage moves it in from `escalated`, and one sending a re-plan back moves it in from its gate: the move that
    // brought the replan in is the one before, and its evidence still holds.
    const entry = (await this.events(id)).findLast((e) => e.kind === "transition" && e.payload.to === "test_design" && e.payload.from !== "escalated" && e.payload.from !== "awaiting_approval");
    // A test change the implementer asked for is evidence too: the planner and the person at the plan gate read the request.
    if (entry && entry.payload.outcome === "test_change") {
      const finished = (await this.store.findFinishedEvents(id)).find((e) => e.payload.stage === "implementing");
      const guardRequest = (await this.events(id)).findLast((e) => e.kind === "build.test_change_request")?.payload.request;
      const asked = objectOf(finished?.payload.detail)?.request;
      // Who raised it: the implementer's own request, or the machine's text from the loop guard (a guard stop has no request of the run's).
      const fromGuard = typeof asked !== "string" && typeof guardRequest === "string";
      const request = asked ?? guardRequest;
      const replan = replanOf({
        raisedBy: fromGuard ? "loop guard (implementing)" : "implementing (a test change)",
        reason: typeof request !== "string" ? "the implementer asks to change a locked test" : fromGuard ? request : `The implementer asks to change a locked test: ${request}`,
        finished: null,
      });
      // A request that names locked tests or scenarios that resolve against the approved plan is a narrow change: the designer answers for those scenarios only.
      const events = await this.events(id);
      const pairs = lockedPairsOf(events);
      if (typeof request !== "string") return replan;
      const narrow = onlyTestsOf({ request, paths: testPathsIn(request, [...new Set(pairs.map((t) => t.file))]), locked: pairs, approved: approvedScenarios(await this.approvals(id)) });
      if (narrow.ok) return { ...replan, only_tests: narrow.only };
      // The full re-plan runs, and the log says why: a refusal nobody could see cost a real card its fast path three times.
      await this.log(id, "plan.narrow_refused", { why: narrow.why });
      return { ...replan, narrow_refused: narrow.why };
    }
    if (!entry || entry.payload.escalation !== "plan_wrong" || typeof entry.payload.from !== "string") return null;
    const from = entry.payload.from;
    const finished = (await this.store.findFinishedEvents(id)).find((e) => e.payload.stage === from);
    const detail = finished?.payload.detail;
    const missing = objectOf(detail)?.entryContract;
    return replanOf({
      raisedBy: Array.isArray(missing) ? "the machine's check before the build" : from,
      reason: typeof entry.payload.reason === "string" ? entry.payload.reason : "the plan was found wrong",
      finished: finished ? { detail: objectOf(detail) ?? null, findings: finished.payload.findings ?? objectOf(detail)?.findings } : null,
    });
  }

  private async runStage(id: string, stage: TaskState, signal: AbortSignal, resume?: Resume, fallback?: { engine: EngineId; reason: string }): Promise<StageResult> {
    // A new run whose normal engine is at its usage limit starts on the other family; a run in progress is never moved.
    if (!fallback && !resume) fallback = (await this.latchedStandIn(await this.get(id), stage)) ?? undefined;
    // Re-attaching after a restart: the run row and its container already exist.
    const attempt = resume?.attempt ?? (await this.store.countStageRunAttempts(id, stage)) + 1;
    const runId = resume?.runId ?? (await this.store.insertStageRun({ taskId: id, stage, attempt }));
    if (!resume) await this.log(id, "stage.started", { stage, attempt }, runId);
    // A stage starting is the card resuming: whatever an earlier escalation kept besides the clone goes.
    if (!resume) await this.releaseKept?.(id).catch((error: unknown) => console.error(`could not release the kept sandbox of ${id}`, error));
    if (fallback) await this.log(id, "stage.engine", { stage, pack: packForState(stage), engine: fallback.engine, reason: fallback.reason }, runId);

    const t0 = Date.now();
    const span: RunSpan = this.telemetry.run({ kind: "stage", pack: packForState(stage), engine: fallback?.engine ?? resume?.engine ?? null, sessionId: id, taskId: id, stage, attempt });
    if (fallback) span.event("engine", { engine: fallback.engine, reason: fallback.reason });
    let repo: string | null = null;

    let result: StageResult;
    let error: string | undefined;
    /** The engine the run is on, as the runner says when it starts: what its cost counts against. */
    let ranOn: EngineId | null = fallback?.engine ?? resume?.engine ?? null;
    try {
      const [task, approvals, priorFindings, replan] = await Promise.all([
        this.get(id),
        this.approvals(id),
        stage === "implementing" ? this.latestVerifyingFindings(id) : Promise.resolve([]),
        stage === "test_design" ? this.replanEvidence(id) : Promise.resolve(null),
      ]);
      repo = task.repoPath;
      // A card that came from Slack: no trace of this stage, or of a pack it asks, carries its text by default.
      if (namesSlack(task)) {
        span.holdsSlackText();
        holdSlackText();
      }
      const budgetMinutes = stage === "implementing" && task.route === "feature" ? await this.buildMinutesLeft(id, task.repoPath) : undefined;
      // The branch decides the card's tests commit and start; a record can be stale after the machine replays the card (DISCOVER-300).
      const anchor = (stage === "implementing" || stage === "verifying" || stage === "e2e") && task.route === "feature" ? await this.anchorOf(task) : null;
      const testsCommit = (stage === "implementing" || stage === "verifying") && task.route === "feature" ? (anchor?.testsCommit ?? (await this.testsCommitOf(id))) : undefined;
      const testsHoldsToday = testsCommit && stage === "implementing" ? await this.testsHoldsTodayOf(id) : [];
      const planChangedSinceTests = testsCommit && stage === "implementing" ? await this.planChangedSinceTestsOf(id) : false;
      const unlockedTests = stage === "implementing" ? await this.unlockedTestsOf(id) : [];
      const grantedCommands = stage === "implementing" ? await this.takeGrant(id) : [];
      const dependencyChanges = stage === "implementing" ? await this.dependencyChanges(id).catch(() => []) : [];
      const acceptedOutOfMap = stage === "implementing" ? await this.acceptedOutOfMapOf(id) : [];
      const passedBuildCommit = stage === "implementing" ? (await this.store.listStageRuns(id)).findLast((r) => r.stage === "implementing" && r.outcome === "pass" && r.outputCommit)?.outputCommit : undefined;
      // Verify and the browser stage need it too: they measure the card's change from its own start, never from the fork point of the user's
      // checkout, where the default branch's own commits read as the card's (DISCOVER-301).
      const firstInputCommit = (stage === "implementing" || stage === "verifying" || stage === "e2e") && task.route === "feature" ? (anchor?.start ?? (await this.firstInputCommitOf(id, task))) : undefined;
      // The entry contract of Build: the feature route builds only from what Plan hands over; what is missing goes back to the planner (once per card), then to a person.
      const entry = stage === "implementing" && task.route === "feature" && !resume ? buildEntryOf(approvals, task.record) : null;
      if (entry && !entry.ok) {
        await this.log(id, "build.entry_contract", { ok: false, missing: entry.missing, readAs: entry.readAs }, runId);
        const reason = `Build cannot start: missing ${entry.missing.join("; ")}`;
        result = { outcome: "escalated", detail: { escalation: "plan_wrong", reason, entryContract: entry.missing } };
      } else result = await this.runnerFor(stage)({
        task: await this.equipped(task, { reads: stage === "triage" || stage === "test_design" }),
        stage,
        attempt,
        runId,
        approvals,
        priorFindings,
        ...(stage === "delivering" ? { prFacts: await this.prFacts(id) } : {}),
        ...((stage === "delivering" || stage === "ci_watch") && task.route === "feature" ? { recordedPrs: await this.recordedPrs(id) } : {}),
        ...(replan ? { replan } : {}),
        ...(budgetMinutes !== undefined ? { budgetMinutes } : {}),
        ...(testsCommit ? { testsCommit } : {}),
        ...(testsHoldsToday.length ? { testsHoldsToday } : {}),
        ...(planChangedSinceTests ? { planChangedSinceTests } : {}),
        ...(unlockedTests.length ? { unlockedTests } : {}),
        ...(grantedCommands.length ? { grantedCommands } : {}),
        ...(dependencyChanges.length ? { dependencyChanges } : {}),
        ...(acceptedOutOfMap.length ? { acceptedOutOfMap } : {}),
        ...(passedBuildCommit ? { passedBuildCommit } : {}),
        ...(firstInputCommit ? { firstInputCommit } : {}),
        signal,
        ...(resume ? { resume: { container: resume.container, inputCommit: resume.inputCommit, engine: resume.engine } } : {}),
        ...(fallback ? { engine: fallback.engine } : {}),
        started: (facts) => {
          ranOn = facts.engine ?? ranOn;
          span.event("started", { container: facts.container, engine: facts.engine ?? null });
          return this.store.markStageRunStarted(runId, { containerId: facts.container, inputCommit: facts.inputCommit, ...(facts.engine ? { engine: facts.engine } : {}) });
        },
        subStarted: (facts) => this.log(id, "stage.sub_container", { container: facts.container }, runId),
        note: (text) => this.log(id, "stage.note", { stage, note: text }, runId),
        emit: async (kind, payload) => {
          // Checked at run time too: the type is no guard against a caller that casts.
          if (!(EMITTABLE as readonly string[]).includes(kind)) return console.warn(`stage ${stage} tried to log "${String(kind).slice(0, 60)}": not an event a stage may emit; dropped`);
          await this.log(id, kind, payload, runId);
        },
        traceEnv: span.childEnv(),
      });
    } catch (thrown) {
      error = thrown instanceof Error ? thrown.message : String(thrown);
      // A service that never became ready is the environment's fault, a fact the escalation reason does not ask a model about.
      // A container name still taken, the egress proxy's protocol error: the environment hiccuped, and the loop runs the stage again before it counts a failure.
      const transient = transientError(error);
      result = { outcome: "fail", ...(thrown instanceof Error && thrown.name === "ServiceNotReadyError" ? { detail: { envBroken: true } } : transient ? { detail: { transient, error: safe(error).slice(0, 500) } } : {}) };
    }

    const status = signal.aborted
      ? "aborted"
      : result.rateLimited
        ? "paused"
        : result.outcome === "fail" || result.outcome === "escalated"
          ? "failed"
          : "passed";
    const outcome = result.rateLimited ? "rate_limited" : result.outcome;
    // The error a result carries in its detail goes into the finish row too: not cut (the replan reads the tail of it), but fit for Postgres.
    if (typeof result.detail?.error === "string") result = { ...result, detail: { ...result.detail, error: wellFormedText(result.detail.error) } };
    const runError = (() => {
      const text = error ?? (typeof result.detail?.error === "string" ? result.detail.error : null);
      return text === null ? null : runErrorText(text);
    })();
    await this.store.updateStageRun(runId, {
      status,
      outcome,
      ended: true,
      // The container and input commit were stored when the stage started (`started`); a
      // result that names them again wins, one that does not leaves them be.
      ...(result.run?.containerId ? { containerId: result.run.containerId } : {}),
      ...(result.run?.inputCommit ? { inputCommit: result.run.inputCommit } : {}),
      transcriptPath: result.run?.transcriptPath ?? null,
      outputCommit: result.run?.outputCommit ?? null,
      ...(result.usage ? { turns: result.usage.turns, costUsd: result.usage.costUsd?.toString() ?? null } : {}),
      ...(result.usage?.tokens ? { tokens: { input: result.usage.tokens.input, output: result.usage.tokens.output } } : {}),
      ...(runError !== null ? { error: runError } : {}),
      ...(stage === "verifying" ? { cases: casesOf(result.detail) } : {}),
      ...runFacts(result.run?.info),
    });
    if (result.rateLimited) span.event("rate_limited", { resetsAt: result.detail?.resetsAt ?? null });
    if (result.outcome === "escalated") span.event("escalated", { reason: result.detail?.reason ?? null });
    for (const item of result.events ?? []) span.event(item.kind.replace(/^stage\./, ""), item.payload);
    await span.end({
      outcome,
      status,
      engine: ranOn,
      error: runError,
      summary: typeof result.detail?.summary === "string" ? result.detail.summary : null,
      repo,
      model: result.run?.info?.modelId ?? null,
      turns: result.usage?.turns ?? null,
      costUsd: result.usage?.costUsd ?? null,
      tokens: result.usage?.tokens ?? null,
      durationMs: Date.now() - t0,
      info: result.run?.info ?? null,
      transcriptPath: result.run?.transcriptPath ?? null,
    });
    if (result.usage?.costUsd) {
      await this.raiseAlerts(id);
      if (ranOn && this.engineBudgets) await this.engineBudgets.afterRun(ranOn, { taskId: id, repo: (await this.store.getTask(id))?.repoPath ?? null });
    }
    for (const artifact of result.artifacts ?? []) {
      await this.store.insertArtifact({ taskId: id, stageRunId: runId, ...artifact });
    }
    for (const item of result.events ?? []) {
      const kind = item.kind.startsWith("stage.") ? item.kind : `stage.${item.kind}`;
      await this.log(id, kind, { ...item.payload, at: item.at }, runId);
    }
    if (result.workspace) {
      await this.store.updateTask(id, { branch: result.workspace.branch, worktreePath: result.workspace.worktreePath });
    }
    await this.recordTriad(id, stage, status, result);
    const report = status === "passed" ? await this.reportFor(id, stage, { stage, attempt, status, outcome, ...(result.usage?.tokens ? { tokens: result.usage.tokens } : {}), ...(result.detail ? { detail: result.detail } : {}) }).catch(() => null) : null;
    await this.log(
      id,
      "stage.finished",
      {
        stage,
        attempt,
        status,
        outcome,
        ...(error ? { error: runErrorText(error) } : {}),
        ...(result.usage?.tokens ? { tokens: result.usage.tokens } : {}),
        ...(result.detail || report ? { detail: { ...result.detail, ...(report ? { report } : {}) } } : {}),
        // What the next implementing attempt is handed as prior findings (see latestVerifyingFindings).
        ...(result.findings?.length ? { findings: result.findings } : {}),
      },
      runId,
    );
    // Facts the run knew that had no row of their own: logged once, beside the finish, under the diagram's name.
    for (const fact of stageFactRows(stage, status, result)) await this.log(id, fact.kind, fact.payload, runId);
    return result;
  }

  /** The v2.2 report a passing finish carries: Build's on `implementing`, Verify's on `ci_watch` (the last step of verify). */
  private async reportFor(id: string, stage: TaskState, finishing: Record<string, unknown>): Promise<BuildReport | VerifyReport | null> {
    if (stage !== "implementing" && stage !== "ci_watch") return null;
    const [task, runs, events] = await Promise.all([this.get(id), this.store.listStageRuns(id), this.store.listEvents(id)]);
    // This run's finish is not logged yet: it is the newest row.
    const current: EventRow = { id: "0", taskId: id, stageRunId: null, kind: "stage.finished", payload: finishing, at: new Date() };
    return stage === "implementing" ? buildReportOf(task, runs, [...events, current], await this.buildLimitsOf(id, task.repoPath)) : verifyReportOf(task, runs, [...events, current], await this.store.listApprovals(id));
  }

  /** Build's progress while it runs (for the board's detail): null for a card that has not begun to build. Counts from the last fresh budget. */
  async buildProgress(id: string): Promise<BuildProgress | null> {
    const task = await this.get(id);
    if (task.route !== "feature") return null;
    const [runs, events] = await Promise.all([this.stageRuns(id), this.events(id)]);
    return buildProgressOf(runs, events, await this.buildLimitsOf(id, task.repoPath));
  }

  /** The task's Build and Verify Reports, each null until its stage has passed; `GET /tasks/:id` shows them. */
  async reports(id: string): Promise<TaskReports> {
    const [task, runs, events] = await Promise.all([this.get(id), this.store.listStageRuns(id), this.store.listEvents(id)]);
    const build = buildReportOf(task, runs, events, await this.buildLimitsOf(id, task.repoPath));
    const ciPassed = runs.some((r) => r.stage === "ci_watch" && r.status === "passed");
    return { build, verify: ciPassed ? verifyReportOf(task, runs, events, await this.store.listApprovals(id)) : null };
  }

  /** A repository image's event as a row on the card that needed it: started, built, refused or failed (text already flattened and capped). */
  async recordImageEvent(taskId: string, event: { kind: string } & Record<string, unknown>): Promise<void> {
    const { kind, taskId: _t, ...payload } = event;
    await this.log(taskId, kind, payload);
  }

  private async log(
    taskId: string,
    kind: string,
    payload: Record<string, unknown>,
    stageRunId: string | null = null,
  ): Promise<void> {
    this.onEvent(await this.store.recordEvent({ taskId, kind, payload, stageRunId }));
  }
}

/** A card whose text came from a stranger or from the notch: the machine never answers its stops. */
function gateUntrusted(task: TaskRow): boolean {
  return trustOf(task) === "untrusted" || task.source?.kind === "notch" || bySession(task);
}

/** No source, or only Luna's own: nobody outside reported the card. */
const operatorsOwn = (sources: readonly object[]): boolean => sources.every((source) => (source as { kind?: unknown }).kind === "luna");

/** A ticket a session wrote (`luna`, by the session), or wrote part of with no person's edit or approval since: no clock answers its gates. */
const bySession = (task: Pick<TaskRow, "source" | "editedBySession">): boolean => (task.source?.kind === "luna" && task.source.by === "session") || Object.keys(task.editedBySession ?? {}).length > 0;

/** A batch whose rows wait for each other would never start. */
function refuseCycles(orders: ReadonlyArray<{ ref: string; dependsOnRefs?: string[] }>): void {
  const refs = new Map(orders.map((o) => [o.ref, o.dependsOnRefs ?? []]));
  const done = new Set<string>();
  const visit = (ref: string, path: readonly string[]): void => {
    if (path.includes(ref)) throw new Refusal(400, "invalid_request", `dependsOnRefs of the batch go in a circle: ${[...path.slice(path.indexOf(ref)), ref].join(", ")}`);
    if (done.has(ref)) return;
    for (const next of refs.get(ref) ?? []) if (refs.has(next)) visit(next, [...path, ref]);
    done.add(ref);
  };
  for (const ref of refs.keys()) visit(ref, []);
}

/** The test files a person may unlock by name: plain relative paths of test files, at most 50; anything else is dropped. */
export function unlockablePaths(given: readonly unknown[]): string[] {
  const paths = given.filter((p): p is string => typeof p === "string").map((p) => p.trim());
  return [...new Set(paths.filter((p) => p.length > 0 && p.length <= 500 && !p.startsWith("/") && !p.split("/").includes("..") && looksLikeTestPath(p)))].slice(0, 50);
}

/** Whether an escalation's gate is Build's spent budget: the pipeline's own check (`budget.spent`) or the tests step's (`budgetSpent`). */
function budgetWasSpent(requested: Record<string, unknown>): boolean {
  const budget = requested.budget as { spent?: unknown } | undefined;
  const decided = (requested.escalationDecision as { reason?: unknown } | undefined)?.reason;
  return requested.escalation === "budget" || decided === "budget" || requested.budgetSpent === true || (typeof budget?.spent === "string" && budget.spent !== "");
}

/** The scenario ids a request names (`S12`), each once. */
function scenarioIdsIn(request: string): string[] {
  return [...new Set(request.match(/(?<![A-Za-z0-9_])S\d+(?![A-Za-z0-9_])/g) ?? [])];
}

/** Each locked test's file with the scenario its tag names, from every Build finish: the tests commit's own record. */
function lockedPairsOf(events: readonly EventRow[]): LockedTest[] {
  const seen = new Set<string>();
  return events
    .filter((e) => e.kind === "stage.finished" && e.payload.stage === "implementing")
    .flatMap((row) => {
      const tests = objectOf(objectOf(row.payload.detail)?.testsStep)?.scenarioTests;
      return Array.isArray(tests) ? tests.map((t) => ({ scenario: String(objectOf(t)?.scenario ?? ""), file: String(objectOf(t)?.file ?? "") })) : [];
    })
    .filter((t) => t.scenario && t.file && !seen.has(`${t.scenario}\u0000${t.file}`) && !!seen.add(`${t.scenario}\u0000${t.file}`));
}

/** The test files a test-change request names (repo-relative paths that look like tests), each once. */
/** The test files a request names. `locked`: the tests commit's files. A file named without its folder (`app.test.ts`) is the locked file of
 *  that name when exactly one has it: an implementer names tests the way it reads them, and an unresolved name unlocked nothing. */
export function testPathsIn(request: string, locked: readonly string[] = []): string[] {
  // A path starts where no path character is before it: `/abs/y.test.ts` is not `abs/y.test.ts`, and `../x` is refused below.
  const paths = request.match(/(?<![A-Za-z0-9_@.\/-])[A-Za-z0-9_@.\-]+(?:\/[A-Za-z0-9_@.\-]+)+\.[A-Za-z0-9]+/g) ?? [];
  const bare = request.match(/(?<![A-Za-z0-9_@.\/-])[A-Za-z0-9_@\-][A-Za-z0-9_@.\-]*\.[A-Za-z0-9]+(?![A-Za-z0-9_@\/-])/g) ?? [];
  const byName = bare.flatMap((name) => {
    const matches = locked.filter((path) => path.split("/").at(-1) === name);
    return matches.length === 1 ? matches : [];
  });
  return [...new Set([...paths, ...byName].filter((p) => !p.startsWith("/") && !p.includes("..") && looksLikeTestPath(p)))];
}

