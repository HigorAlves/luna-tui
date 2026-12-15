// Plain domain types for a task and everything attached to it. No TypeORM here — see
// ../adapters/persistence/schemas.ts for the persistence mapping of these same shapes.
import type { ArchiveReason, CardFields, ArtifactKind, EngineId, JiraLink, RunInfo, StageEngines, StageRunCase, TaskClassification, TaskRoute, TaskSource, TaskState, EvidencePack, TriageRecord, TaskExecution, TaskSession, TicketComments } from "@hardness/contracts";

import type { Retries } from "./transition.ts";

export interface Handoff {
  branch: string | null;
  note: string | null;
  at: string;
  pending: boolean;
}

export interface TaskHints {
  /** Already fed: people's comments only, cut, marked untrusted and within the budget. */
  comments: TicketComments;
  labels: Array<{ id: string; name: string }>;
  set: { estimateMinutes: boolean; labels: boolean };
}

export interface TaskRow {
  id: string;
  title: string;
  description: string;
  criteria: string[];
  repoPath: string | null;
  /** The tracker item or PR the task came from. */
  source: TaskSource | null;
  /** The graph the task walks; `feature` is the full pipeline. */
  route: TaskRoute;
  branch: string | null;
  worktreePath: string | null;
  state: TaskState;
  retries: Retries;
  /** Where a paused or escalated task continues. */
  resumeTo: TaskState | null;
  /** Why the task is escalated, shown on the board. */
  reason: string | null;
  /** Why the task was archived; null for any other state. */
  archiveReason: ArchiveReason | null;
  /** Ready to run but waiting for a free concurrency slot. */
  queued: boolean;
  /** When it joined the queue: claims go in this order, so editing a queued ticket keeps its place. */
  queuedAt: Date | null;
  /** The branch's diff against its base after the last writable run; null until one ran. */
  diffAdded: number | null;
  diffRemoved: number | null;
  /** Verifying's results, passed over total, from its latest run; null until it ran. */
  testsPassed: number | null;
  testsTotal: number | null;
  /** The linked Jira issue as last seen; null when the task has none. */
  jira: JiraLink | null;
  /** When the task entered its current state (its latest transition; creation for a draft). Null only on rows older than the column. */
  stateSince: Date | null;
  /** The `Idempotency-Key` the work order that made the task came with, and a hash of its body. */
  idempotencyKey: string | null;
  requestHash: string | null;
  /** The task's own engine per pack, over luna.yaml's and the pack's default; a pack's entry is fixed once its stage starts. */
  stages: StageEngines;
  /** What triage_signals said about the issue the task came from; null when intake did not run it. */
  classification: TaskClassification | null;
  /** What triage decided about the ticket and why; null before it ran. */
  record: TriageRecord | null;
  /** The evidence pack of the task's change; null before verifying made one. */
  evidence: EvidencePack | null;
  /** What the card keeps of the entry contract; null on a row from before wave 14 (`cardOf` reads it as one source). */
  card?: CardFields | null;
  /** Its number in its planner project; absent on a row read before the column. */
  number?: number | null;
  /** The repository as `host/owner/name`. */
  repo?: string | null;
  /** Who does the work: the machine's stages, or a session on someone's Mac. */
  execution?: TaskExecution;
  session?: TaskSession | null;
  /** What a session left for the pipeline's first stage. `pending` until that start has been tried, so a machine that stops in between starts it on its next pass. */
  handoff?: Handoff | null;
  /** What a session wrote of it that no person has edited or approved since, field by field with when. */
  editedBySession?: Record<string, string> | null;
  /** The ticket's recipe as its stages read it; put on the row a stage is handed, never stored. */
  recipe?: { name: string; text: string };
  /** The planner side of the ticket as triage and plan read it: the comments on it, its project's labels, and what a person set; put on the row a stage is handed, never stored. */
  hints?: TaskHints;
  /** The task's place in the change sequence (`task_seq`), bigint as pg returns it. */
  seq: string;
  /** The sequence number each column (and `gate`, the open approval) last changed at, by its Postgres name; a column never changed since the row was made is absent. Kept by the trigger. */
  fieldSeq?: Record<string, number>;
  createdAt: Date;
  updatedAt: Date;
}

export type StageRunStatus = "running" | "passed" | "failed" | "paused" | "aborted";

export interface StageRunRow {
  id: string;
  taskId: string;
  stage: TaskState;
  attempt: number;
  status: StageRunStatus;
  outcome: string | null;
  /** numeric, returned by pg as a string. */
  costUsd: string | null;
  turns: number | null;
  containerId: string | null;
  inputCommit: string | null;
  /** The commit the run first started from, written once; `inputCommit` follows the run's latest container. Null on rows from before. */
  baseCommit?: string | null;
  outputCommit: string | null;
  transcriptPath: string | null;
  /** Verifying only: one verdict per approved case, when the run reported them. */
  cases: StageRunCase[] | null;
  /** The engine the run started on; null for a host-only stage, or a run from before engines. */
  engine: EngineId | null;
  /** What the run's result named it ran on; null until it ends, and on rows from before. */
  runtime: string | null;
  modelId: string | null;
  sdkVersion: string | null;
  fingerprint: string | null;
  /** The effort the run ran at, as its result named it; null on runs from before it was recorded. */
  effort: string | null;
  /** What the runtime counted for the run; null where it cannot, and on runs from before it was recorded. */
  tokens: { input: number; output: number } | null;
  /** What ended the run: the text of the error it threw, else the one its result named; null for a run that did not fail so. */
  error: string | null;
  startedAt: Date;
  endedAt: Date | null;
}

/** What a run record keeps of the result's `run` (RFC 0003 §7). */
export interface RunFacts {
  runtime?: string;
  modelId?: string;
  sdkVersion?: string;
  fingerprint?: string;
  effort?: string;
}

/** The run's runtime, pinned model, SDK version and fingerprint; nothing for a result that named
 *  none (a script pack, an older runner). */
export const runFacts = (info: RunInfo | null | undefined): RunFacts =>
  info ? { runtime: info.runtime, modelId: info.modelId, sdkVersion: info.sdk.version, fingerprint: info.fingerprint, ...(info.effort ? { effort: info.effort } : {}) } : {};

/** The longest an error text is kept on a run and in its finish row. */
export const RUN_ERROR_MAX = 2000;

/** Text Postgres takes in text and jsonb: no NUL, and no half of a surrogate pair (it would not survive as UTF-8). */
export const wellFormedText = (text: string): string => text.replaceAll("\u0000", "").replace(/[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]/g, "\ufffd");

/** An error's text as a run keeps it: well formed, no NUL (Postgres refuses one in text and jsonb), cut at `RUN_ERROR_MAX` characters and never inside a pair. The same line goes to the run and to its `stage.finished` row. */
export const runErrorText = (text: string): string => {
  const clean = wellFormedText(text);
  const cut = clean.slice(0, RUN_ERROR_MAX);
  // Never inside a surrogate pair: a cut that leaves a high half alone drops it.
  return /[\ud800-\udbff]$/.test(cut) && clean.length > cut.length ? cut.slice(0, -1) : cut;
};

export interface EventRow {
  /** bigint, returned by pg as a string. */
  id: string;
  taskId: string;
  stageRunId: string | null;
  kind: string;
  payload: Record<string, unknown>;
  at: Date;
}

export interface ArtifactRow {
  id: string;
  stageRunId: string;
  taskId: string;
  kind: ArtifactKind;
  /** Relative to the run's output folder. */
  path: string;
  label: string;
  sha256: string;
  createdAt: Date;
}

export type Decision = "approved" | "sent_back" | "rejected" | "answered";

export interface ApprovalRow {
  id: string;
  taskId: string;
  /** The gate state this approval belongs to, e.g. `awaiting_approval`. */
  kind: TaskState;
  requested: Record<string, unknown>;
  decision: Decision | null;
  reason: string | null;
  /** What you sent with the decision, e.g. answers to triage questions. */
  response: Record<string, unknown> | null;
  createdAt: Date;
  decidedAt: Date | null;
}

export class TaskNotFoundError extends Error {
  constructor(id: string) {
    super(`task ${id} not found`);
    this.name = "TaskNotFoundError";
  }
}

/** The task has a stage running, so it cannot be deleted until you abort it. */
/** The task is no longer in a state the caller required: a tick decided on a stale row. */
export class TaskMovedError extends Error {
  constructor(id: string, state: TaskState, expected: Iterable<TaskState>) {
    super(`task ${id} is ${state}, not ${[...expected].join(" or ")}`);
    this.name = "TaskMovedError";
  }
}

export class TaskBusyError extends Error {
  constructor(id: string, state: TaskState) {
    super(`task ${id} is ${state}; abort it first`);
    this.name = "TaskBusyError";
  }
}

/** A card's clone holds commits no remote has: removing it would drop them. */
export class WorktreeUnpushedError extends Error {
  constructor(id: string, public readonly commits: number) {
    super(`task ${id}'s workspace holds ${commits} unpushed commit(s); push them, or remove it with discard`);
    this.name = "WorktreeUnpushedError";
  }
}

/** Feedback on an Evidence Pack the card does not have. */
export class NoEvidenceError extends Error {
  constructor(id: string) {
    super(`task ${id} has no Evidence Pack to give feedback on`);
    this.name = "NoEvidenceError";
  }
}

/** No plan to edit: the ticket is neither awaiting the plan's approval nor at the test check. */
export class NoPlanToEditError extends Error {
  constructor(id: string) {
    super(`task ${id} has no plan awaiting approval`);
    this.name = "NoPlanToEditError";
  }
}

/** No record to correct: the card has none yet, or it is not waiting at a gate (a stage is working on it, or it ended). */
export class RecordNotEditableError extends Error {
  constructor(id: string, why: string) {
    super(`the triage record of task ${id} cannot be corrected: ${why}`);
    this.name = "RecordNotEditableError";
  }
}

/** No questions to post: the card is not waiting for answers, or the open gate holds none. */
export class NoQuestionsToPostError extends Error {
  constructor(id: string, why = "the card has no open questions") {
    super(`task ${id}: ${why}`);
    this.name = "NoQuestionsToPostError";
  }
}

/** The open questions carry a token-shaped string: they are never posted, whoever taps. */
export class QuestionsCarrySecretError extends Error {
  constructor(id: string) {
    super(`task ${id}: a question carries a secret-shaped token and is not posted`);
    this.name = "QuestionsCarrySecretError";
  }
}

/** A work order reused an `Idempotency-Key` with another body. */
export class IdempotencyConflictError extends Error {
  /** The task the key already made, for the client to follow. */
  constructor(key: string, readonly taskId: string) {
    super(`Idempotency-Key "${key}" already made task ${taskId} from another body`);
    this.name = "IdempotencyConflictError";
  }
}

/** A task's engine for a pack cannot change once that pack's stage has run or is running. */
export class StageStartedError extends Error {
  constructor(id: string, pack: string) {
    super(`task ${id} has already run ${pack}; its engine is fixed`);
    this.name = "StageStartedError";
  }
}

/** A plan of High risk needs two distinct approvers, and this approval named none. */
export class ApproverRequiredError extends Error {
  constructor(id: string, gate: "plan" | "ship" = "plan", needed = 2) {
    super(
      gate === "ship"
        ? needed > 1
          ? `task ${id}: a pack of High risk ships only with a ship approver who did not approve the plan; send your name as the approver`
          : `task ${id}: this release needs one of the gate's release owners; send your name as the approver`
        : `task ${id}: this plan needs ${needed} named approvers; send your name as the approver`,
    );
    this.name = "ApproverRequiredError";
  }
}

/** A plan that needs an approver from outside the code map's owners, and the names so far are all owners. */
export class OutsideApproverRequiredError extends Error {
  constructor(id: string, approver: string) {
    super(`task ${id}: ${approver} is among the code map's owners and so are the approvers so far; a High-risk plan needs at least one approver from outside them (an attestation: the names are taken as given)`);
    this.name = "OutsideApproverRequiredError";
  }
}

/** An edit of what Build may touch (steps, risk, code map, rollback) after the plan was approved: a plan that must change goes back through the plan gate. */
export class PlanApprovedError extends Error {
  constructor(id: string) {
    super(`task ${id}: the plan is approved; its steps, risk, code map and rollback change only by sending it back through the plan gate`);
    this.name = "PlanApprovedError";
  }
}

/** An approval of a plan gate whose coverage report still has criteria no scenario names (and nobody excused): Build's entry contract would refuse the plan seconds later and send it back. */
export class CoverageGapsError extends Error {
  constructor(id: string, readonly gaps: string[]) {
    super(`task ${id}: the plan has criteria no scenario names (${gaps.join(", ")}); mark them untestable with the approval (\`untestable\`) or ask for changes`);
    this.name = "CoverageGapsError";
  }
}

/** A decision on a gate that is no longer the open one: what the person was looking at has been replaced or answered since. */
export class StaleGateError extends Error {
  constructor(id: string, open: boolean) {
    super(`task ${id}: ${open ? "the gate you answered has been replaced; read the task again" : "the gate you answered is closed"}`);
    this.name = "StaleGateError";
  }
}

/** An edit of the drafted PR review that cannot be applied: `edits_need_approval` (not an approval), `no_review_to_edit` (the gate carries no review), `unknown_thread` (a reply to a thread the draft has none for). */
export class ReviewEditError extends Error {
  constructor(
    readonly code: "edits_need_approval" | "no_review_to_edit" | "unknown_thread",
    message: string,
  ) {
    super(message);
    this.name = "ReviewEditError";
  }
}

/** A rejection anywhere but the plan gate: only a plan is rejected, and only while it waits. */
export class RejectNotAllowedError extends Error {
  constructor(id: string, state: string) {
    super(`task ${id} is ${state}: a card is rejected only at the plan gate or the release question`);
    this.name = "RejectNotAllowedError";
  }
}

/** A High-risk release approved by someone the gate's release owners do not name. */
export class FindingNotFoundError extends Error {
  constructor(readonly findingId: string) {
    super("the last Verify did not report that finding");
    this.name = "FindingNotFoundError";
  }
}

export class NotReleaseOwnerError extends Error {
  constructor(id: string, approver: string) {
    super(`task ${id}: ${approver} is not one of the release owners this question names`);
    this.name = "NotReleaseOwnerError";
  }
}

/** The same approver twice on a plan that needs two. */
export class SameApproverError extends Error {
  constructor(id: string, approver: string, gate: "plan" | "ship" = "plan") {
    super(
      gate === "ship"
        ? `task ${id}: ${approver} approved the plan; the ship approver of a High-risk pack must be someone else`
        : `task ${id}: ${approver} already approved this plan; a second, different approver must`,
    );
    this.name = "SameApproverError";
  }
}

/** No open `awaiting_test_check` gate, so there are no test cases to edit right now. */
export class NoCasesToEditError extends Error {
  constructor(id: string) {
    super(`task ${id} has no test cases awaiting your check`);
    this.name = "NoCasesToEditError";
  }
}

/** No open escalated gate, so there is no reason to correct (409 `no_escalation`). */
export class NoEscalationToCorrectError extends Error {
  constructor(id: string) {
    super(`task ${id} is not waiting on an escalation`);
    this.name = "NoEscalationToCorrectError";
  }
}

/** The corrected reason is not one of the six (400 `invalid_reason`). */
export class InvalidEscalationReasonError extends Error {
  constructor() {
    super("reason must be one of plan_wrong, env_broken, flaky_tests, too_complex, undeclared_scope, other");
    this.name = "InvalidEscalationReasonError";
  }
}

/** `PATCH /tasks/:id` naming another source: where a task came from never changes (400 `source_immutable`). */
export class SourceImmutableError extends Error {
  constructor(id: string) {
    super(`task ${id}'s source cannot change after it is created`);
    this.name = "SourceImmutableError";
  }
}

/** Triage found a card out of scope for its repository, its Jira project has several other repositories and the answer named none of them (409 `reroute_choice`). */
export class RerouteChoiceError extends Error {
  constructor(id: string, readonly choices: string[]) {
    super(`task ${id} belongs in another repository of its Jira project: name one of ${choices.join(", ")} in the answer`);
    this.name = "RerouteChoiceError";
  }
}

/** `PATCH /tasks/:id` moving the checkout of a task that already has a worktree or branch (409 `has_worktree`). */
export class RepoPathLockedError extends Error {
  constructor(id: string, branch: string | null) {
    super(`task ${id} already works on ${branch ?? "a worktree"}; its checkout cannot change`);
    this.name = "RepoPathLockedError";
  }
}

/** Two sources are the same when their fields are, in any order; an absent field equals null. */
export function sameSource(a: unknown, b: unknown): boolean {
  const canonical = (value: unknown): unknown => {
    if (Array.isArray(value)) return value.map(canonical);
    if (value === null || typeof value !== "object") return value ?? null;
    return Object.fromEntries(
      Object.entries(value)
        // `labels` are what intake saw, never part of a source's identity; a Jira source's `site` is its url's host, which a source from before sites lacks.
        .filter(([k, v]) => k !== "labels" && k !== "site" && v !== undefined && v !== null)
        .sort(([x], [y]) => (x < y ? -1 : 1))
        .map(([k, v]) => [k, canonical(v)]),
    );
  };
  return JSON.stringify(canonical(a)) === JSON.stringify(canonical(b));
}

/** The longest `lastRun.summary` a task snapshot carries. */
export const SUMMARY_MAX = 2000;

/** What a stage run said, from its `stage.finished` payload: the pack's summary, else its error, else triage's brief. */
export function runSummary(finished: Record<string, unknown> | null): string | null {
  const detail = finished?.detail && typeof finished.detail === "object" ? (finished.detail as Record<string, unknown>) : {};
  const said = [detail.summary, finished?.error, detail.error, detail.brief].find((value): value is string => typeof value === "string" && value.trim() !== "");
  return said === undefined ? null : said.slice(0, SUMMARY_MAX);
}
