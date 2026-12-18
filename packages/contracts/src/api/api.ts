// HTTP and SSE shapes between the machine and the board. Requests are validated with
// these schemas; responses follow the interfaces.
import { z } from "zod";

import type { A11yAuditAnswer } from "../design/a11y.ts";
import type { DesignContext } from "../design/design.ts";
import type { DesignSpec } from "../design/design-spec.ts";
import type { Column, TaskState } from "../index.ts";
import type { Tokens } from "../economy/economy.ts";
import type { PrActivity, PrSnapshot } from "../github/github.ts";
import type { SlackSnapshot } from "../slack/slack.ts";
import type { JiraLink, TaskSla } from "../jira/jira.ts";
import type { AgentPack, AgentRole, Pack } from "../packs/packs.ts";
import { type CredentialOwner, EngineId } from "../engines/engines.ts";
import { EffortId, type ModelEntry, type RuntimeId } from "../models.ts";
import type { TaskHold } from "../planner/budgets.ts";
import { type CardFields, CardEntryFields } from "../card/card.ts";
import type { CardEventName } from "../card/card-events.ts";
import { type ItemAction, type PlanFields, PlanFieldsInput } from "../planner/planner.ts";
import type { TaskReports } from "../stage/reports.ts";
import { EditedBy, RepoAddress, type TaskExecution, type TaskSession } from "../card/session.ts";
import type { EntityMessage, Invalidation, ResetMessage, RunMessage } from "./stream.ts";
import { type ArtifactKind, type Finding, PackId, StageEngines, StageOutcome, type TaskClassification, type TaskRoute, TaskSource, TestCase, ArchiveReason, type EvidencePack, type TriageRecord } from "../stage/stage.ts";

export const NewTaskInput = z.object({
  title: z.string().trim().min(1),
  description: z.string().optional(),
  criteria: z.array(z.string().trim().min(1)).optional(),
  repoPath: z.string().nullable().optional(),
  source: TaskSource.nullable().optional(),
  /** Start the pipeline in the same call, as `POST /tasks/:id/start` would. */
  start: z.boolean().optional(),
  /** The engine per pack for this task, over the repo's luna.yaml and the pack's default. */
  stages: StageEngines.optional(),
  /** The ticket's id, chosen by the client (RFC 0015). One that is in use, or was, is 409 `id_taken`. */
  id: z.uuid().optional(),
  /** `host/owner/name`; the machine finds its checkout. */
  repo: RepoAddress.nullable().optional(),
  // The planner's fields (planner.ts), kept beside the card.
  ...PlanFieldsInput.shape,
  // The v2.2 entry contract (card.ts). Accepted and ignored in wave 8; wave 14 stores them.
  ...CardEntryFields,
});

/** One row of `POST /tasks/batch`. */
export const BatchTicketInput = NewTaskInput.extend({
  ref: z.string().min(1).max(200),
  idempotencyKey: z.string().min(1).max(200),
  /** Refs of this body, or keys of tickets made before: the new card depends on them. */
  dependsOnRefs: z.array(z.string().min(1).max(200)).max(20).optional(),
});
export type BatchTicketInput = z.infer<typeof BatchTicketInput>;
export const BatchInput = z.strictObject({ tickets: z.array(BatchTicketInput).min(1).max(50) });
export type BatchInput = z.infer<typeof BatchInput>;
export interface BatchResult {
  tickets: Array<{ ref: string; id: string; number: number | null; created: boolean; start: { ok: true; state: TaskState } | { ok: false; error: string; message: string } | null }>;
}

/** `POST /tasks/:id/move`: the column a drag ends in. Only a draft moves, from Intake: to its entry column it starts, to Done it is cancelled (after `confirm`). */
export const MoveInput = z.strictObject({
  to: z.string().max(20),
  confirm: z.boolean().optional(),
});
export type MoveInput = z.infer<typeof MoveInput>;

/** Where a ticket may be moved, and why not. */
export interface TaskMove {
  to: Column;
  allowed: boolean;
  reason: string | null;
  confirm: string | null;
}

/** The `create_card` entry contract of the v2.2 diagram: `NewTaskInput` with its optional sources,
 *  reporter, hints, origin machine and attachments. One schema, so a task created today parses as a card. */
export const CreateCardInput = NewTaskInput;
export type CreateCardInput = z.infer<typeof CreateCardInput>;

/** `PATCH /tasks/:id/stages`: the engine per pack to set; null goes back to luna.yaml's, else the pack's default. */
export const EditStagesInput = z.object({ stages: z.partialRecord(PackId, EngineId.nullable()) });
export type EditStagesInput = z.infer<typeof EditStagesInput>;

/** `POST /runs`: one context-only pack (it runs in no task state) on data the client sends.
 *  `context` holds the pack's own key of the stage input's context (`chat`, `issue`, `jira`,
 *  `slack`) and nothing else; the machine checks it against that key's schema. */
export const RunInput = z.object({
  pack: PackId,
  /** One of the pack's `engines.allowed`; absent means its default. */
  engine: EngineId.optional(),
  context: z.record(z.string(), z.unknown()),
});
export type RunInput = z.infer<typeof RunInput>;

/** What `POST /runs` answers: the pack's answer, validated against its schema, and what the run cost. */
export interface RunResult {
  answer: Record<string, unknown>;
  usage: { model: string; engine: EngineId; turns: number; durationMs: number; costUsd: number | null; /** The runtime's own count when the run reported one (the economy prices its overhead by it). Host use. */ tokens?: Tokens | null };
  /** The decision record this call left (a decision pack with records on), so a later fact can name it. Host use. */
  recordId?: string;
}

/** `POST /design/spec` (RFC 0013): the repository (an absolute path of a checkout the machine knows) and a Figma link. The machine finds the design reference in the link. */
export const DesignSpecRunInput = z.object({ repo: z.string().min(1), link: z.string().url().max(2000), engine: EngineId.optional() });
export type DesignSpecRunInput = z.infer<typeof DesignSpecRunInput>;

/** `POST /design/audit`: the repository and the name of one of its declared `qa_targets`. The machine holds the target's URL, hosts and credential; a client never sends them. */
export const A11yRunInput = z.object({ repo: z.string().min(1), target: z.string().min(1).max(100), engine: EngineId.optional() });
export type A11yRunInput = z.infer<typeof A11yRunInput>;

/** What `POST /design/spec` answers. The machine keeps nothing of it. */
export interface DesignSpecReport {
  kind: "spec";
  ref: DesignContext;
  spec: DesignSpec;
}

/** What `POST /design/audit` answers: the audit's findings as review findings at the repository's level and mode. The machine keeps nothing of it. */
export interface A11yReport {
  kind: "audit";
  target: string;
  level: "AA" | "AAA";
  mode: "gate" | "advisory";
  findings: Finding[];
  pages: A11yAuditAnswer["pages"];
  notes: string[];
}

export type DesignReport = DesignSpecReport | A11yReport;

/** `GET /economy?repo=`, and the body of the economy's POST routes: the repository is an absolute path of a checkout the machine knows. */
export const EconomyRepoInput = z.object({ repo: z.string().trim().min(1) });
export type EconomyRepoInput = z.infer<typeof EconomyRepoInput>;

/** `POST /economy/mask/approve`: approve the tools proposed for the pack. */
export const EconomyApproveInput = EconomyRepoInput.extend({ pack: PackId });
export type EconomyApproveInput = z.infer<typeof EconomyApproveInput>;

/** `POST /economy/mask/restore`: bring a unit of the pack back (`web`, `agent`, `skill:<name>`, `luna:<tool>`). */
export const EconomyRestoreInput = EconomyApproveInput.extend({ unit: z.string().trim().min(1).max(100) });
export type EconomyRestoreInput = z.infer<typeof EconomyRestoreInput>;

/** What `POST /economy/facts/:id/drop` answers: false for a fact id the repository does not hold. */
export const EconomyDropped = z.object({ dropped: z.boolean() });
export type EconomyDropped = z.infer<typeof EconomyDropped>;

/** What `POST /economy/mask/approve` answers: false when the pack has no proposal. */
export const EconomyApproved = z.object({ approved: z.boolean() });
export type EconomyApproved = z.infer<typeof EconomyApproved>;

/** What `POST /economy/mask/restore` answers: false for a unit the pack does not have. */
export const EconomyRestored = z.object({ restored: z.boolean() });
export type EconomyRestored = z.infer<typeof EconomyRestored>;

/** What `POST /economy/import` answers: the runs it folded (0 on a second call). */
export const EconomyImported = z.object({ runs: z.number().int().nonnegative() });
export type EconomyImported = z.infer<typeof EconomyImported>;

/** `POST /repos/setup`: have the setup pack propose a luna.yaml for the checkout at `repoPath`. */
export const SetupRepoInput = z.object({ repoPath: z.string().trim().min(1) });
export type SetupRepoInput = z.infer<typeof SetupRepoInput>;

/** One scorecard row for `POST /repos/proposals`: an engine at an effort (null for a decision pack) over `n` cases. `quality` is the pass rate (agent pack) or the acted-on accuracy (decision pack). */
export const ProposalCandidate = z.object({
  engine: EngineId,
  effort: EffortId.nullable(),
  n: z.number().int().min(0),
  quality: z.number().min(0).max(1),
  costPerCase: z.number().min(0),
  at: z.string().min(1),
  /** The model ID the scorecard measured (its `model`). The machine refuses a row whose model is not the engine's current catalog model. A decision scorecard keeps none. */
  model: z.string().min(1).nullable().optional(),
});
export type ProposalCandidate = z.infer<typeof ProposalCandidate>;

/** `POST /repos/proposals`: the scorecards for a repo; the machine adds the repo's own run signals and its luna.yaml. The machine's own clock sets the windows. */
export const ProposalsInput = z.object({
  repo: z.string().trim().min(1),
  candidates: z.partialRecord(PackId, z.array(ProposalCandidate)),
});
export type ProposalsInput = z.infer<typeof ProposalsInput>;

/** A luna.yaml's text to check (`POST /repos/config/check`): at most 256 KiB, as the machine reads the file. */
export const ConfigCheckInput = z.object({ text: z.string().max(256 * 1024) });
export type ConfigCheckInput = z.infer<typeof ConfigCheckInput>;
export type NewTaskInput = z.infer<typeof NewTaskInput>;

/** `PATCH /tasks/:id`: only the fields given change. */
export const UpdateTaskInput = z.object({
  title: z.string().trim().min(1).optional(),
  description: z.string().optional(),
  criteria: z.array(z.string().trim().min(1)).optional(),
  repoPath: z.string().nullable().optional(),
  repo: RepoAddress.nullable().optional(),
  source: TaskSource.nullable().optional(),
  /** The edit is a session's (`editedBySession`); absent, a person's. */
  editedBy: EditedBy.optional(),
});
export type UpdateTaskInput = z.infer<typeof UpdateTaskInput>;

/** `PATCH /tasks/:id/plan`: edits triage's plan while it awaits your approval, or later at
 * the test check (nothing is built yet, so the approved plan may still move). Every field is
 * optional, but at least one must be given — the slices stay untouched either way. Each edit
 * appends a `PlanRevision` to the approval's `requested.revisions` instead of overwriting silently. */
export const EditPlanInput = z
  .object({
    brief: z.string().optional(),
    criteria: z.array(z.string()).optional(),
    assumptions: z.array(z.string()).optional(),
    /** The plan's steps; the slices Build reads follow them. */
    steps: z.array(z.object({ description: z.string().min(1).max(500), files: z.array(z.string().min(1).max(300)).max(50), done_when: z.array(z.string().max(500)).max(20), est_loc: z.number().int().min(0).max(100_000) })).max(30).optional(),
    rollback: z.string().max(4000).optional(),
    /** The plan's risk level. The machine's own level is a floor: a higher one applies at once, a lower one is kept with its reason and shown. */
    risk: z.object({ level: z.enum(["low", "medium", "high"]), reason: z.string().min(1).max(500) }).optional(),
    /** The code map, corrected; kept with its reason as ground truth. */
    map: z
      .object({
        components: z.array(z.string().max(200)).max(50).optional(),
        files: z.array(z.object({ path: z.string().min(1).max(300), role: z.enum(["change", "read", "test"]) })).max(200),
        entry_points: z.array(z.string().max(300)).max(50).optional(),
        owners: z.array(z.string().max(200)).max(50).optional(),
        reason: z.string().min(1).max(500),
      })
      .optional(),
  })
  .refine((input) => Object.keys(input).length > 0, { message: "give at least one field to edit" });
export type EditPlanInput = z.infer<typeof EditPlanInput>;

/** One plan edit, kept on the approval's `requested.revisions`: only the fields that changed. */
export interface PlanRevision {
  at: string;
  before: Partial<EditPlanInput>;
  after: Partial<EditPlanInput>;
}

/** `PATCH /tasks/:id/record`: a person's correction of the Triage Record while the card waits at a gate. Enum values only, so nothing a
 *  client types reaches a prompt; at least one field. */
export const EditRecordInput = z
  .object({
    kind: z.enum(["bug", "feature", "task", "chore", "question", "incident"]).optional(),
    typeOfWork: z.enum(["frontend", "backend", "infra", "data", "docs", "mixed"]).optional(),
    size: z.enum(["XS", "S", "M", "L", "XL"]).optional(),
    riskPrelim: z.enum(["low", "medium", "high"]).optional(),
    priority: z.enum(["P0", "P1", "P2", "P3"]).optional(),
  })
  .strict()
  .refine((input) => Object.values(input).some((v) => v !== undefined), { message: "give at least one field to correct" });
export type EditRecordInput = z.infer<typeof EditRecordInput>;

/** `PATCH /tasks/:id/cases`: replaces test_design's cases while the test check is open. */
export const EditCasesInput = z.object({
  cases: z.array(TestCase).min(1),
});
export type EditCasesInput = z.infer<typeof EditCasesInput>;

/** `GET /tasks/:id/diff`: the task branch against its base, one row per file; `patch` only with `?file=`. */
export interface TaskDiff {
  /** The merge base the branch is diffed against. */
  base: string;
  /** The worktree's HEAD. */
  head: string;
  files: TaskDiffFile[];
  /** The one file's patch; at most 512 KB of it. */
  patch?: string;
  /** Set when `patch` was cut at the cap. */
  truncated?: boolean;
}

export interface TaskDiffFile {
  path: string;
  status: "A" | "M" | "D" | "R";
  added: number;
  removed: number;
}

/** `POST /tasks/:id/context`: what a person gives Intake's context gate. Any one of them; the card is checked again. `reporterChannel` is the channel the card's reporter can be reached on, for a card whose reporter has none. */
export const ContextInput = z.object({
  repoPath: z.string().trim().min(1).max(1000).optional(),
  project: z.string().trim().min(1).max(120).optional(),
  text: z.string().trim().min(1).max(20_000).optional(),
  reporterChannel: z.string().trim().min(1).max(200).optional(),
});
export type ContextInput = z.infer<typeof ContextInput>;

/** `POST /tasks/:id/merge`: the task is a duplicate of `into`. */
export const MergeCardInput = z.object({ into: z.string().uuid() });
export type MergeCardInput = z.infer<typeof MergeCardInput>;

/** `POST /tasks/:id/dedup`: a person's answer at the dedup gate. `of` names listed candidates only. */
export const DedupAnswerInput = z.object({ choice: z.enum(["duplicate", "related", "neither"]), of: z.array(z.string().uuid()).max(5).optional() });
export type DedupAnswerInput = z.infer<typeof DedupAnswerInput>;

/** A person's answer on whether an Evidence Pack was useful: a boolean from the fixed set, and a short note that is flattened before anything keeps it. */
/** A person dismisses a finding Verify reported (the card waits at awaiting_ship): the reason stays out of the stream. */
export const DismissFindingInput = z.object({ reason: z.string().max(500).optional() });
export type DismissFindingInput = z.infer<typeof DismissFindingInput>;
/** A person adds a finding Verify missed. */
export const AddFindingInput = z.object({ title: z.string().min(1).max(200), severity: z.enum(["blocker", "should_fix", "nit"]), path: z.string().max(300).optional(), line: z.number().int().min(1).max(1_000_000).optional() });
export type AddFindingInput = z.infer<typeof AddFindingInput>;
export const EvidenceFeedbackInput = z.object({ useful: z.boolean(), note: z.string().max(500).optional() });
export type EvidenceFeedbackInput = z.infer<typeof EvidenceFeedbackInput>;

/** `split` is the machine's alone: only the approval of a split archives a card with it. `cancelled` is the board's move of a draft to Done (`POST /tasks/{id}/move`), which only a draft takes. */
export const ArchiveInput = z.object({ reason: ArchiveReason.exclude(["split", "cancelled", "alert_closed"]) });
export type ArchiveInput = z.infer<typeof ArchiveInput>;

/** What a person may change in the review the machine drafted (`pr_review_post`), at the gate that carries it. Each part is optional and replaces the drafted one whole; `headSha` and the machine's own marks are not editable. */
export const ReviewEdits = z.strictObject({
  event: z.enum(["APPROVE", "REQUEST_CHANGES", "COMMENT"]).optional(),
  /** GitHub's review body limit. */
  body: z.string().max(65_536).optional(),
  /** At most as many as a draft holds (`MAX_INLINE_COMMENTS`). */
  comments: z.array(z.strictObject({ path: z.string().min(1).max(500), line: z.number().int().min(1).max(1_000_000), side: z.enum(["LEFT", "RIGHT"]).optional(), body: z.string().min(1).max(65_536) })).max(15).optional(),
  /** Only threads the draft already replies to. */
  threadReplies: z.array(z.strictObject({ threadId: z.string().min(1).max(200), body: z.string().max(65_536), resolve: z.boolean() })).max(100).optional(),
});
export type ReviewEdits = z.infer<typeof ReviewEdits>;

export const DecisionInput = z.object({
  /** `changes_requested` is `sent_back` under its diagram name (both are kept); `rejected` ends the card and is the plan gate's alone. */
  decision: z.enum(["approved", "changes_requested", "rejected", "sent_back"]),
  // Clients may send `null` for "no reason" rather than omitting the field.
  reason: z.string().max(2000).nullable().optional(),
  /** The same thing under the diagram's word: a comment with the decision. `reason` wins when both are given. */
  comment: z.string().max(2000).nullable().optional(),
  /** The id of the gate you are answering (`gate.id` as the task is served). Given and no longer the open gate: `409 stale_gate`, and nothing changes. Left out, the decision answers whatever is open. */
  gate: z.string().max(100).optional(),
  /** At the memory review gate: false approves without writing the proposed rules. */
  applyRules: z.boolean().optional(),
  /** At a split gate: true keeps the card whole, which is a person's recorded answer (it lifts the size guard for this card). Dropped at any other gate. */
  keepWhole: z.boolean().optional(),
  /** At the plan gate: criterion ids with no scenario that the approver excuses as untestable. An approval with any other open gap is refused (`409 coverage_gaps`). */
  untestable: z.array(z.string().max(40)).max(100).optional(),
  /** At a `design_budget` escalation: `off` approves and turns the designer agents off for this card (RFC 0013, D10). Dropped anywhere else. */
  design: z.literal("off").optional(),
  /** At an escalation, with `approved`: locked test files (plain relative paths) the person approves changing for this card; the scope check takes their change as approved from then on. Anything that is not a plain test path is dropped; ignored at any other gate. */
  unlockTests: z.array(z.string().max(500)).max(50).optional(),
  /** The id of the gate the person was looking at. When it is not the card's open gate the machine answers 409 `stale_gate` and changes nothing; left out, the decision answers whatever gate is open (older clients). */
  approval: z.string().min(1).max(100).optional(),
  /** At a gate that carries a drafted PR review: the person's changes to it, posted instead of the draft. Only with `approved` (else 400 `edits_need_approval`); 409 `no_review_to_edit` at any other gate; 400 `unknown_thread` for a reply to a thread the draft has none for. */
  edits: ReviewEdits.optional(),
  /** Who is deciding, by name. A plan of High risk needs two distinct names; any decision keeps its own. */
  approver: z
    .string()
    .trim()
    .min(1)
    .max(100)
    .refine((name) => ["Latin", "Cyrillic", "Greek"].filter((script) => new RegExp(`\\p{Script=${script}}`, "u").test(name)).length <= 1, { message: "a name mixes letters of different scripts" })
    .optional(),
});
export type DecisionInput = z.infer<typeof DecisionInput>;

/** `POST /tasks/:id/design/findings/:findingId/waive` at the design sign-off (RFC 0013): `not_a_difference` says the reviewer was wrong, `accepted` says the difference is real and allowed. A reason is required. */
export const WaiveDesignFindingInput = z.object({ kind: z.enum(["not_a_difference", "accepted"]), reason: z.string().trim().min(3).max(500) });
export type WaiveDesignFindingInput = z.infer<typeof WaiveDesignFindingInput>;

/** `POST /tasks/:id/escalation-reason`: a person corrects the reason Build's escalation was decided with. The six reasons only; the correction labels the decision record and moves nothing. */
export const EscalationReasonInput = z.object({ reason: z.enum(["plan_wrong", "env_broken", "flaky_tests", "too_complex", "undeclared_scope", "other"]) });
export type EscalationReasonInput = z.infer<typeof EscalationReasonInput>;

export const AnswersInput = z.object({
  answers: z.record(z.string(), z.string()),
});
export type AnswersInput = z.infer<typeof AnswersInput>;

/** Dev only: queue results for a stub stage, e.g. three failures for `verifying`. */
export const StubPlanInput = z.object({
  stage: z.string(),
  results: z
    .array(
      z.object({
        outcome: StageOutcome,
        rateLimited: z.boolean().optional(),
        detail: z.record(z.string(), z.unknown()).optional(),
      }),
    )
    .min(1),
});
export type StubPlanInput = z.infer<typeof StubPlanInput>;

export interface Retries {
  verify: number;
  e2e: number;
  ci: number;
  total: number;
  /** Implementer runs taken on a stronger engine after a too_complex escalation. */
  stronger?: number;
  /** The next implementing run is that one shot. */
  strongerNext?: boolean;
  /** Build runs taken after a too_complex escalation that committed slices (a big plan, a few slices a run). */
  continued?: number;
}

/** The ceiling in money in force for a card: null when nothing limits it (no ceiling, or exempt). */
export interface TaskBudget {
  ceilingUsd: number | null;
  exempt: boolean;
  /** What approves at the budget gate added to the ceiling. */
  grantedUsd: number;
}

export interface Task extends CardFields, PlanFields {
  /** The ceiling in force, with what was granted; absent from machines that predate it. */
  budget?: TaskBudget;
  id: string;
  title: string;
  description: string;
  criteria: string[];
  repoPath: string | null;
  /** The tracker item or PR this task came from, if any. */
  source: TaskSource | null;
  /** The graph the task walks; `feature` is the full pipeline. */
  route: TaskRoute;
  branch: string | null;
  worktreePath: string | null;
  state: TaskState;
  column: Column;
  /** The task is at a gate (or escalated) and waits for you. */
  waitingOnYou: boolean;
  /** A stage is running right now. */
  running: boolean;
  /** Ready to run, but waiting for a free concurrency slot. */
  queued: boolean;
  retries: Retries;
  resumeTo: TaskState | null;
  reason: string | null;
  /** Why the task was archived; null for any other state. */
  archiveReason: ArchiveReason | null;
  /** What every stage run of this task has cost so far; null when unknown or nothing ran. */
  spentUsd: number | null;
  /** Wall time its stage runs took so far; null when unknown. */
  workedMs: number | null;
  /** The branch's diff against its base after the last writable run. */
  diff: { added: number; removed: number } | null;
  /** Verifying's results, passed over total, from its latest run. */
  tests: { passed: number; total: number } | null;
  /** The linked Jira issue, as the machine last saw it; null when the task has none. */
  jira: JiraLink | null;
  /** The ticket's SLA clocks, computed at snapshot time; null when none applies. */
  sla: TaskSla | null;
  /** The task's own engine per pack (`PATCH /tasks/:id/stages`); a pack left out runs on luna.yaml's, else its default. */
  stages: StageEngines;
  /** What triage_signals said about the issue the task came from; null when intake did not run it. */
  classification: TaskClassification | null;
  /** What triage decided and why; null before it ran. */
  record: TriageRecord | null;
  /** What shows the change does what the ticket asked; null before verifying made it. */
  evidence: EvidencePack | null;
  /** The task's place in the change sequence: every change to it takes a higher one (`GET /events?since=`). */
  seq: number;
  /** The latest stage run that ended, and what it said; null before one has. */
  lastRun: TaskLastRun | null;
  /** The gate the task waits at, with what it asks (the open approval's `requested`); null when it waits at none. */
  gate: TaskGate | null;
  /** Its number in its planner project (`<prefix>-<number>`); null with no project. Only the machine gives one, and never twice. */
  number: number | null;
  /** `<prefix>-<number>` (LUNA-14); null without a project that has a prefix, or without a number. */
  identifier: string | null;
  /** The project `projectId` names; null with none. */
  projectRef: ProjectRef | null;
  /** The labels `labels` names, in the same order. */
  labelRefs: LabelRef[];
  commentCount: number;
  subtaskCount: number;
  subtasksDone: number;
  /** The acceptance criteria that passed Verify, of all of them (what `criteriaStatus` of the detail counts as `pass`, of its rows). */
  criteriaDone: number;
  criteriaTotal: number;
  /** Build while it runs or after it last ran: the plan's slices committed, of the plan's steps, and the slice it is on; null before a Build run, or without a plan. */
  buildPhase: BuildPhase | null;
  /** What the running stage does now, in one short line (the ship watch's merge, rebase or fix); null when no stage runs, or when the running stage has said nothing since it started. */
  activity: TaskActivity | null;
  /** In Ship, what the watch waits for: `ready` when nothing is left for the machine and a person merges, else the blockers it waits on (`why`, the machine's words); null outside Ship or before the running watch said it. */
  shipWait: ShipWait | null;
  /** When the running stage run started (ISO); null when no stage runs. */
  runningSince: string | null;
  /** The latest Evidence Pack in short: its media, and whether the person rated that very pack (`POST /tasks/{id}/evidence/feedback`, the only record of it; `seen` is the card's tick, not a read receipt); null without a pack. `evidence` keeps the whole pack. */
  evidenceSummary: EvidenceSummary | null;
  /** Up to three files of the latest Evidence Pack for the card to show (pictures first: cover, screenshots, then video), each by the evidence route (`GET /tasks/{id}/evidence/{sha}/{index}`), never a path. Empty without a pack or without a file the machine keeps here. */
  evidenceThumbs: EvidenceThumb[];
  /** The first check that failed in the latest CI watch of the ticket's pull request (its name, as GitHub gives it); null when it passed, no watch ran, or the machine kept only counts. */
  failedCheck: string | null;
  /** The repository as `host/owner/name`; null when the machine does not know it by one. */
  repo: string | null;
  execution: TaskExecution;
  session: TaskSession | null;
  /** The fields a session wrote that no person has edited or approved since; while there are any, no clock answers its gates. */
  editedBySession: string[];
  /** Why it is paused for money; null when it is not. */
  hold: TaskHold | null;
  /** When it ended. */
  completedAt: string | null;
  /** What it can be asked now (a prompt's `confirm` and `needsReason` come from here), and where a drag may take it (from Intake only); each with why not. */
  actions: ItemAction[];
  moves: TaskMove[];
  createdAt: string;
  updatedAt: string;
}

/** A task's project as a row of the board draws it. */
export interface ProjectRef {
  id: string;
  name: string;
  prefix: string | null;
  hue: number;
}

/** A task's label as a row of the board draws it. */
export interface LabelRef {
  id: string;
  name: string;
  hue: number;
}

/** Where Build stands in the plan, for a card. */
export interface BuildPhase {
  /** Slices committed so far. */
  n: number;
  /** The plan's steps. */
  of: number;
  /** The slice Build is on (or last was on), else the next step's. */
  name: string;
}

/** The running stage's own line about what it does now, for a card. */
export interface TaskActivity {
  /** One plain line, at most 160 characters. */
  label: string;
  /** When the stage said it (ISO). */
  at: string;
}

/** What a card's Ship watch waits for. */
export interface ShipWait {
  /** True when the PR is ready and a person merges it; false while it waits on a blocker. */
  ready: boolean;
  /** The machine's words: why a person merges, or the blockers. */
  why: string;
  /** When the watch said it (ISO). */
  at: string;
}

/** One file of the Evidence Pack the card shows small. */
export interface EvidenceThumb {
  /** `/tasks/{id}/evidence/{sha}/{index}` */
  href: string;
  kind: "cover" | "screenshot" | "video";
  label: string;
}

export interface EvidenceSummary {
  count: number;
  /** The person rated this pack (the card's tick). */
  seen: boolean;
}

/** What a task's rows carry beside the planner fields: its project and labels as references, and its comment and subtask counts. */
export type TaskRefs = Pick<Task, "projectRef" | "labelRefs" | "commentCount" | "subtaskCount" | "subtasksDone">;

/** What the board's card says of the task's criteria, Build and Evidence Pack, read off rows the machine already keeps. */
export type TaskCardFacts = Pick<Task, "criteriaDone" | "criteriaTotal" | "buildPhase" | "activity" | "shipWait" | "runningSince" | "evidenceSummary" | "evidenceThumbs" | "failedCheck">;

export const NO_REFS: TaskRefs = { projectRef: null, labelRefs: [], commentCount: 0, subtaskCount: 0, subtasksDone: 0 };

/** The latest ended stage run on a task, as a snapshot carries it. */
export interface TaskLastRun {
  stage: TaskState;
  engine: EngineId | null;
  /** The stage's outcome (`pass`, `fail`, …), else how the run ended (`aborted`). */
  outcome: string | null;
  /** What it said: the pack's `summary`, else its error, else triage's `brief`; at most 2000 characters. */
  summary: string | null;
  /** When it ended. */
  at: string;
}

/** The open approval a task waits at. */
export interface TaskGate {
  /** The approval's id. */
  id?: string;
  state: TaskState;
  requested: Record<string, unknown>;
}

export interface StageRun {
  id: string;
  stage: TaskState;
  attempt: number;
  status: "running" | "passed" | "failed" | "paused" | "aborted";
  outcome: string | null;
  /** Null until a stage run reports usage. */
  costUsd: number | null;
  turns: number | null;
  /** Verifying only: one verdict per approved case, when the run reported them; null otherwise. */
  cases: StageRunCase[] | null;
  /** The engine the run started on; null for a host-only stage, or a run from before engines. */
  engine: EngineId | null;
  /** What the run's result named it ran on (RFC 0003 §7): its runtime, the pinned model ID, the
   *  SDK version and the fingerprint of the harness it ran. Null for a host-only stage, a run still
   *  going, or a run from before fingerprints. */
  runtime: string | null;
  modelId: string | null;
  sdkVersion: string | null;
  fingerprint: string | null;
  /** The effort the run ran at; recorded from the version that added it on, so null on older runs. */
  effort: string | null;
  /** What the runtime counted for the run (input and output, cached reads apart); null where it cannot, and on older runs. */
  tokens: { input: number; output: number } | null;
  /** The error text a failed run ended with (the `stage.finished` event's, kept so it outlives the event window); null when none. */
  error: string | null;
  /** How long the run took; null while it runs. */
  durationMs: number | null;
  startedAt: string;
  endedAt: string | null;
}

export interface StageRunCase {
  title: string;
  ok: boolean;
}

/** A file a stage run produced, e.g. a screenshot or the QA manifest. */
export interface Artifact {
  id: string;
  stageRunId: string;
  kind: ArtifactKind;
  /** Where the machine keeps it; until B8 (RFC 0015), for the board. A client reads `href`. */
  path: string;
  /** The file's name. */
  name: string;
  /** Where its bytes are read, relative to the backend's address, with the token. */
  href: string;
  label: string;
  sha256: string;
  createdAt: string;
}

export interface Approval {
  id: string;
  kind: TaskState;
  requested: Record<string, unknown>;
  decision: "approved" | "sent_back" | "rejected" | "answered" | null;
  reason: string | null;
  response: Record<string, unknown> | null;
  createdAt: string;
  decidedAt: string | null;
}

export interface TaskEvent {
  id: string;
  taskId: string;
  kind: string;
  payload: Record<string, unknown>;
  at: string;
  /** The v2.2 diagram's name(s) for the fact this row records; absent for a row the diagram has no name for. */
  names?: CardEventName[];
}

/** `GET /engines`: one row per engine, and whether this machine can run it. Never a credential's value. */
export interface EngineInfo {
  id: EngineId;
  runtime: RuntimeId;
  /** The pinned ID the runtime passes to its SDK. */
  modelId: string;
  /** The model's name as a person reads it ("Opus 5.5"), from the catalog. */
  displayName: string;
  /** How a run is paid for: Claude's subscription (its API key is the fallback), the Codex login, or an API key. */
  auth: "subscription" | "chatgpt" | "api-key";
  /** The catalog model's status. */
  status: ModelEntry["status"];
  /** This machine has the credential the engine needs. */
  available: boolean;
  /** What is missing, when it is not available. */
  reason?: string;
  /** This calendar month's recorded cost against the cap that binds the engine, else the engine's own. */
  spentThisMonthUsd: number;
  /** The machine's monthly cap that binds the engine (its own or its credential's, MACHINE_ENGINE_BUDGETS); null when none. */
  budgetUsd: number | null;
}

/** `GET /packs`: one row per pack in the registry. `kind` is `script` for a pack that calls no model,
 *  `decision` for one that asks a decision model typed questions (no role, no effort);
 *  `states` are the task states the pipeline runs it in (none for the inboxes' packs). */
export interface PackInfo {
  id: PackId;
  agent: AgentRole | null;
  kind: Pack["kind"];
  /** The engine the pack runs on unless a task names another, and the ones it may run on. */
  engines: Pack["engines"];
  effort: AgentPack["effort"] | null;
  writable: boolean;
  maxTurns: number;
  timeoutMs: number;
  states: TaskState[];
}

/** What Build shows while it runs: each scenario red or green, the budget used against its limits and the last checkpoint pushed. */
export interface BuildProgress {
  scenarios: Array<{ id: string; state: "red" | "green" }>;
  budget: { iterations: number; tokens: number | null; minutes: number; limits: { max_iterations: number; max_tokens: number; max_minutes: number } };
  lastCheckpoint: { sha: string; follows: "red" | "green"; at: string } | null;
  /** Who builds each slice the card's rows name (RFC 0013, phase 5). `owner` is the machine's own call, from its `build.helper_*` rows and never from the ledger the container writes; `picked` are the shas the machine put on the branch. */
  slices?: Array<{ slice: number; owner: "implementer" | "ui-designer"; picked?: string[] }>;
  /** The latest ui-designer helper, while one runs or after the last one ended; null when none ran. */
  helper?: { slice: number; state: HelperState; attempt: number; branch: string; startedAt: string } | null;
}

/** Where a ui-designer helper stands, as the machine's rows tell it (the factory's mailbox has the same words, and `picking` besides). */
export type HelperState = "running" | "returned" | "conflict_rerun" | "committed" | "refused" | "failed" | "cancelled" | "merge_conflict";

/** What a watched PR looks like from the board: the readiness checklist, why the machine will or will not merge, the clocks. Facts and fixed words only: no reviewer text, no thread. Every field read from a stored view is optional on the way back in. */
export interface ShipView {
  pr: { slug: string; number: number; url: string };
  /** The head the last poll read; null before the first poll. */
  head: string | null;
  ready: boolean;
  /** One entry per checklist item (fixed in code), each with its detail flattened and capped. */
  checklist: Array<{ id: string; ok: boolean; detail: string }>;
  /** Whether the machine may merge by itself, and the reason in a sentence. */
  autoMerge: { allowed: boolean; reason: string };
  /** Whether the repository requires a review (null: unreadable, so manual) and what requires it. */
  review: { required: boolean | null; by: string | null };
  fixRounds: number;
  /** The PR sits in the merge queue. */
  queued: boolean;
  /** When the last activity on the PR was: the quiet clocks count from it. */
  quietSince: string | null;
  /** The last event class the watch logged, with its time. */
  lastEvent: { class: string; at: string } | null;
  /** When the checklist was read. */
  at: string | null;
}

/** Something a read could not do, said beside the field it left empty (`pr: null`): a code and a sentence, as a project's `problems` are. */
export interface TaskProblem {
  code: string;
  message: string;
}

/** The pull request a task holds as far as the machine knows locally (the ship watch, the session, the last PR it opened): the detail makes no call to GitHub. `state` is what the log says (null when it says none); the live facts are `GET /tasks/:id/pr`. */
export interface TaskPrRef {
  /** `owner/name` on github.com */
  repo: string;
  number: number;
  url: string;
  state: "open" | "merged" | "closed" | null;
  /** The task's branch; null when it has none. */
  headRef: string | null;
  /** Not known locally. */
  baseRef: string | null;
}

/** `GET /tasks/:id/pr`: the live facts of the task's pull request (merged and closed ones too), or null and a problem. */
export interface TaskPrView {
  pr: TaskPr | null;
  /** When the facts were read (ISO); null with no pull request. A `pr_stale` problem says it is an older read than the one asked for. */
  at: string | null;
  problems: TaskProblem[];
}

/** The task's pull request as GitHub says it, read lightly (its facts and whether it merged), merged and closed ones too. */
export interface TaskPr {
  /** `owner/name` */
  repo: string;
  number: number;
  url: string;
  state: "open" | "merged" | "closed";
  draft: boolean;
  headRef: string;
  baseRef: string;
  /** `failed` names the checks that are red. */
  checks: { state: "pending" | "passing" | "failing" | "none"; passed: number; total: number; failed: string[] };
  reviewDecision: "approved" | "changes_requested" | "review_required" | "none";
  mergeable: "mergeable" | "conflicting" | "unknown";
  unresolvedThreads: number;
  /** Whether the machine may merge by itself, from the ship watch; null when none watches it. */
  autoMerge: boolean | null;
  /** The fixes after review so far, from the ship watch; null when none watches it. */
  fixRounds: number | null;
}

/** The latest plan gate, read into its own fields (what `approvals[].requested` holds for the plan stage). */
export interface TaskPlan {
  brief: string;
  assumptions: string[];
  steps: Array<{ description: string; files: string[]; done_when: string[]; est_loc: number }>;
  rollback: string | null;
  /** The plan's risk: its level and the scores behind it; null on a plan written before risk was scored. */
  risk: { level: string; scores: Record<string, number> } | null;
  /** `fast` or `plan`; null on a plan from before the lanes. */
  lane: string | null;
  /** The Plan's own version: it rises with each planner run and each edit. */
  version: number;
  /** What the plan stage flagged for a person (`triage.council`, a failing check, ...). */
  flags: string[];
  /** Who approved so far. */
  approvers: string[];
  /** The plan council's result; null when it did not review. */
  council: { passed: boolean; rounds: number } | null;
  /** `waiting` while the gate is open, `approved`, or `sent_back` (a rejection too). */
  state: "waiting" | "approved" | "sent_back";
  /** The people's comments that existed when this plan was written, as many as the plan stage could read (at most 12). */
  commentsSeen: number;
  /** The people's comments added since: information only, nothing is sent back by it. */
  commentsSince: number;
}

/** One approved test case with its verdict. */
export interface TaskTestCase {
  id: string;
  title: string;
  /** The criterion it proves, as text; null for a case tied to none. */
  criterion: string | null;
  type: "happy" | "edge" | "failure";
  layer: "unit" | "integration" | "e2e" | null;
  verdict: "pass" | "fail" | "pending";
  /** The stage that judged it (Verify); null while pending. */
  ranIn: Column | null;
  /** Files of its run (names in the run's folder), from the Verify report. */
  artifacts: string[];
}

/** The cases and their verdicts: the approved cases, each matched by title with the latest Verify run that reported verdicts. */
export interface TaskTests {
  cases: TaskTestCase[];
  totals: { passed: number; failed: number; pending: number };
  /** Of the lines the change added; null until Verify reported it. */
  coverage: { added: number; covered: number; files: Array<{ path: string; added: number; covered: number }> } | null;
  /** The mutation score against the repository's minimum; null when it did not run. */
  mutation: { score: number; min: number } | null;
}

/** One acceptance criterion: the plan's first, then the ticket's own that the plan dropped. */
export interface CriterionStatus {
  text: string;
  /** The plan names it. */
  planned: boolean;
  /** How many cases prove it. */
  cases: number;
  /** `fail` when a case fails; `pass` when it has cases and every one passes; else `pending`. */
  verdict: "pass" | "fail" | "pending";
  passedIn: Column | null;
}

/** A question asked of the person (or settled by the council). */
export interface TaskQuestion {
  /** Stable: the gate's id and the question's place in it (`<approval>#<n>`), or `record#<n>` for one only the triage record kept. */
  id: string;
  text: string;
  options?: string[];
  answer: string | null;
  /** `you`, `machine` (answered by the clock) or `council`; null while open. */
  answeredBy: string | null;
  /** When it was asked. */
  at: string;
  open: boolean;
}

/** One pack that ran in the task or that the task names an engine for. */
export interface TaskEngine {
  pack: PackId;
  stage: Column;
  /** The task's own choice for the pack (`PATCH /tasks/:id/stages`); null when it has none. */
  chosen: EngineId | null;
  /** What the pack runs on unless the task says: the repo's luna.yaml, else the pack's own. */
  default: EngineId;
  /** What its latest run started on. */
  ranOn: EngineId | null;
  modelId: string | null;
  effort: string | null;
  runs: number;
  costUsd: number;
  turns: number;
}

/** What an entry of the timeline is. `waiting_on_you` is a band (`waitMs`), as `waiting_for_start` is; `other` is any event the page has no word for. */
export const ENTRY_KINDS = [
  "captured", "linked_jira", "jira_moved", "run_started", "run_finished", "phase", "wrote_plan", "question_asked", "answered", "plan_ready", "plan_revised", "sent_back", "approved",
  "waiting_for_start", "waiting_on_you", "queued", "comment", "pr_opened", "checks_failed", "checks_passed", "merged", "escalated", "stopped", "resumed", "archived", "cancelled",
  "session_taken", "session_reported", "suggestion", "other",
] as const;
export type EntryKind = (typeof ENTRY_KINDS)[number];

export interface TimelineActor {
  kind: "person" | "agent" | "system";
  /** `you` for the person, the agent's product (`Claude Code`), `Luna` or the service for the machine. */
  name: string;
  /** The engine an agent ran on. */
  engine?: string;
}

export interface TimelineEntry {
  /** Stable: `e<event>`, `w<approval>` (a wait on you), `q<event>` (a wait for a slot), `c<comment>`. */
  id: string;
  at: string;
  actor: TimelineActor;
  kind: EntryKind;
  /** The machine's own wording; the client does not re-describe an entry. */
  text: string;
  /** Someone's words the entry carries (a question, a reason, an error, a comment), one line, cut. */
  quote?: string;
  /** `waiting` for a band, `back` for a plan sent back. */
  tone: "normal" | "waiting" | "back";
  /** For a band: how long the wait was (so far, while it lasts). */
  waitMs?: number;
  /** Only on `waiting_for_start` and `queued`: the place in the line of the tickets waiting for a slot, 1 being next, in the order they joined it. Known only for the wait that is still open; null otherwise (the events do not carry it, and a past place is not reconstructed). */
  queuePosition?: number | null;
}

/** Who moved the card into a stage, and the verb phrase the page draws beside it: `how` reads "created by you", "moved by you", "your Approve, plan v2", "your Start". */
export interface TimelineBy extends TimelineActor {
  how: string;
}

/** One stage of the journey, in order; a move back shows the stage again. */
export interface TimelineStageView {
  stage: Column;
  start: string;
  /** Null for the stage the task is in. */
  end: string | null;
  durationMs: number;
  current: boolean;
  /** How long this stage may run (its SLA), for the current one when a clock applies; else null. */
  limitMs: number | null;
  /** Who moved the card in: the creator for Intake. */
  by: TimelineBy;
  /** The one line the page draws under the stage ("4 criteria, 3h, 1 question · plan sent back once"), worked out from the stage's own entries; null when there is nothing to say. */
  summary: string | null;
  waitingOnYouMs: number;
  /** In the `everything` view for every stage, in `stages` for the current one only; absent otherwise. */
  entries?: TimelineEntry[];
}

/** `GET /tasks/:id/timeline` */
export interface TaskTimeline {
  since: string;
  /** Wall-clock: nights and weekends count. The four add up to `wallMs`. */
  totals: { agentsMs: number; onYouMs: number; waitingForStartMs: number; notTriagedMs: number; wallMs: number };
  stages: TimelineStageView[];
  /** The stage that follows, and what it waits for; null at the end. */
  next: { stage: Column; when: string } | null;
  /** How many times the card went back to an earlier stage (a plan sent back is not one). */
  movesBack: number;
  /** Pass it as `before` for the entries before these; null when these are the first. */
  nextCursor: string | null;
}

/** `GET /tasks/:id` */
export interface TaskDetail {
  task: Task;
  stageRuns: StageRun[];
  approvals: Approval[];
  events: TaskEvent[];
  artifacts: Artifact[];
  /** The v2.2 Build and Verify Reports, assembled from the task's runs and events; each null until its stage passed. */
  reports?: TaskReports;
  /** Build's progress, live; null for a card that has not begun to build. */
  buildProgress?: BuildProgress | null;
  /** The watched PR's checklist and clocks; null for a card with no ship cursor. */
  ship?: ShipView | null;
  /** The task's pull request as the machine holds it (the ship watch, the session, the last PR it opened); null when none. No GitHub call: `GET /tasks/:id/pr` has the live facts. */
  pr: TaskPrRef | null;
  /** The latest plan gate, typed; null before there is one. */
  plan: TaskPlan | null;
  tests: TaskTests;
  criteriaStatus: CriterionStatus[];
  questions: TaskQuestion[];
  engines: TaskEngine[];
}

/**
 * Messages on `GET /events` (Server-Sent Events). The SSE `event` field is `type`.
 * - `task.updated`: a task changed; carries the whole task, so the board can just replace it, and
 *   its `seq`, the cursor `GET /events?since=` replays from.
 * - `task.event`: one entry from the task's activity log.
 * - `task.deleted`: the task is gone; `seq` is its tombstone's place in the sequence.
 * - `task.metrics`: fresh factory metrics (7d window), sent after tasks change state.
 * - `budget.alert`: a spend crossed 80, 90 or 100% of a ceiling (a task's, a repo's month's, the day's).
 * - `github.prs`: the PR inbox changed; carries the whole snapshot.
 * - `github.activity`: what changed in the inbox since the poll before, for a client to say.
 * - `slack.items`: the Slack inbox changed; carries the whole snapshot, watches included.
 * - `task.shipped`: the task's PR merged; what shipped, where, and how to check it.
 * - `entity.updated`, `entity.deleted`: a planner entity changed or went; replayed with the tasks, on the same cursor.
 * - `reset`: what `since` needs is gone, so nothing is replayed; read everything again and go on from its `seq`.
 * - `run.started`, `run.ended`: a stage run; a client follows its log through the run routes.
 * - `*.changed`: an invalidation, live only: read the list again.
 */
export type StreamMessage =
  | { type: "task.updated"; task: Task; seq: number }
  | { type: "budget.alert"; alert: BudgetAlert }
  | { type: "task.event"; event: TaskEvent }
  | { type: "task.deleted"; id: string; seq: number }
  | { type: "task.metrics"; metrics: Metrics }
  | { type: "github.prs"; snapshot: PrSnapshot }
  /** Every open PR in the repos you can reach (`GET /github/prs/all`), polled beside the inbox. */
  | { type: "github.prs.all"; snapshot: PrSnapshot }
  /** What changed in the inbox since the poll before, for a client to say out loud; never sent for the first poll. */
  | { type: "github.activity"; activity: PrActivity[] }
  | { type: "slack.items"; snapshot: SlackSnapshot }
  | { type: "task.shipped"; shipped: TaskShipped }
  // RFC 0015 (stream.ts): planner entities, `reset`, runs and invalidations.
  | EntityMessage
  | ResetMessage
  | RunMessage
  | Invalidation;

/** What `task.shipped` carries: the merged PR and the evidence behind it (web urls only). */
export interface TaskShipped {
  id: string;
  title: string;
  prUrl: string;
  number: number;
  mergedSha: string | null;
  format: string | null;
  howToVerify: string | null;
  media: { kind: string; label: string; url: string }[];
  at: string;
}

/** A spend passing a threshold of a ceiling; raised once per scope and threshold. */
export interface BudgetAlert {
  /** `engine`: a monthly cap per engine or credential (MACHINE_ENGINE_BUDGETS; with `repo`, that repo's luna.yaml `budget.engines`). */
  scope: "task" | "project" | "repo" | "day" | "engine";
  /** The planner project's id; only on `project` alerts. */
  project?: string;
  /** The task whose run crossed the line; null for a `POST /runs` call, which has none. */
  taskId: string | null;
  repo: string | null;
  /** The engine (`openai:sol`) or credential (`openai`) the cap names; only on `engine` alerts. */
  engine?: string;
  pct: 80 | 90 | 100;
  spentUsd: number;
  limitUsd: number;
}

/** Median and 90th percentile; null when there is no data. */
export interface Stats {
  median: number | null;
  p90: number | null;
}

/** A number and the count it rests on; the value is null when nothing backs it. */
export interface FlowCount {
  value: number | null;
  n: number;
}

/** `Stats` and the count it rests on. */
export type FlowStats = Stats & { n: number };

/** The v2.2 diagram's flow numbers, read from the named events (`namesOf`) of the window. */
export interface FlowMetrics {
  /** Triage passed to plan approved, for plans approved in the window. */
  planCycleMs: FlowStats;
  /** The test designer's rounds per planned task, mean, for plans made in the window. */
  coverageRounds: FlowCount;
  /** Implementer runs per task, mean, for builds finished in the window. */
  buildRuns: FlowCount;
  /** Created to merged, for tasks merged in the window. */
  leadTimeMs: FlowStats;
  /** Merges in the window, scaled to a week. */
  mergesPerWeek: FlowCount;
  /** Null: nothing records a failed change yet. */
  changeFailureRate: FlowCount & { reason: string };
  /** Null: nothing records a failed change yet. */
  timeToRestoreMs: FlowCount & { reason: string };
}

/** `GET /metrics?since=<7d|30d|ISO>`. Numbers with no data are null, never NaN. */
/** The stage pool: size, in use, and whether the machine is draining. `GET /health`, `POST /drain`, `POST /resume` and `PATCH /slots` all answer with it. */
export interface Slots {
  max: number;
  active: number;
  draining: boolean;
  /** Each credential whose usage window a stage hit, and until when its queued work waits (ISO). Absent from older machines. */
  latched?: UsageLatch[];
}

/** One credential's usage window, latched: queued tasks whose next stage runs on it wait until `until`. */
export interface UsageLatch {
  owner: CredentialOwner;
  until: string;
}

/** One repository's sandbox image and code graph, for `GET /repos`. Text (a base's name, a failure reason) is untrusted: flattened and capped by the machine, still never rendered as markup. */
export interface RepoHealth {
  /** The checkout's path. */
  repo: string;
  image: {
    /** The image its stages run in: the machine's, or its own. */
    inUse: string;
    /** The base `sandbox.image.base` names, else the devcontainer's `image`; null when the repository runs on the machine's image. */
    base: string | null;
    /** When its own image was built by this machine; null when unknown or not its own. */
    builtAt: string | null;
    lastFailure: string | null;
    /** A base the repository's luna.yaml names that no person approved yet (flattened, capped); it runs on the machine's image until `POST /repos/base/approve`. */
    pendingBase: string | null;
    /** A Dockerfile the repository's devcontainer.json builds from that no person approved (this exact content): `path` is repo-relative, `key` is what `POST /repos/base/approve` takes as `base` (`dockerfile=sha256:<hex>`), `changed` is true when an earlier Dockerfile was approved. Its build runs with network access. Absent when none waits. */
    pendingDockerfile?: { path: string; key: string; changed: boolean };
  };
  /** What the machine's sandbox policy dropped or refused from this repository's luna.yaml (egress hosts, the base image), one sentence each; absent when nothing was. */
  bounds?: string[];
  /** What the repository's devcontainer.json asks that the machine does not apply ("... not applied: <why>"), and image warnings (a toolchain the image lacks); absent when none. Never blocks a run. */
  notes?: string[];
  graph: {
    /** `policy.graph` is on. */
    on: boolean;
    commit: string | null;
    /** Commits the default branch has over the graph's; null when unknown. */
    behind: number | null;
    graphify: string | null;
    builtAt: string | null;
    building: boolean;
    lastFailure: string | null;
  };
  /** How the repository's runs are going. Absent from older machines. */
  activity?: RepoActivity;
}

/** How a finished stage run ended, for a chart: `needs_you` is a run that stopped to ask a person. */
export type RunOutcome = "passed" | "needs_you" | "failed";

/** A repository's state at a glance, in `RepoHealth.activity`. */
export interface RepoActivity {
  /** `needs_you`: a base image or Dockerfile waits for approval. `failing`: the image or graph build failed last, or the last 3 runs failed. `idle`: no run in 30 days. Else `ready`. */
  status: "needs_you" | "failing" | "ready" | "idle";
  /** Tasks of this repository that wait for a slot. */
  queued: number;
  /** The last 24 finished runs, oldest first. */
  recent: RunOutcome[];
  /** The last 7 days. Rates are null with no data. */
  week: { runs: number; firstPassRate: number | null; escalationRate: number | null; costUsd: number };
}

/** One UTC day of `GET /metrics/series`. A day with no data is a row of zeros (the rate is null). */
export interface MetricsSeriesDay {
  /** `YYYY-MM-DD`, UTC. */
  day: string;
  /** Tasks that closed. */
  closed: number;
  /** Tasks that entered a state that waits on a person. */
  waitingOnYou: number;
  /** Tasks that escalated. */
  escalated: number;
  /** First attempts of verifying that passed, of those that passed or failed. */
  firstPassRate: number | null;
  costUsd: number;
  byRepo: Array<{ repo: string | null; closed: number; costUsd: number }>;
  byEngine: Array<{ engine: EngineId | null; stageRuns: number; costUsd: number }>;
}

/** `GET /metrics/series?since=<7d|30d|ISO>&repo=`: the window day by day, with no gaps. */
export interface MetricsSeries {
  since: string;
  days: MetricsSeriesDay[];
  /** Stage runs started in the window, by UTC weekday (0 is Monday, 6 is Sunday) and hour (0 to 23). Only cells above zero. */
  hours: Array<{ weekday: number; hour: number; runs: number }>;
}

/** One finished stage run, for `GET /runs/recent`. */
export interface RecentRun {
  id: string;
  taskId: string | null;
  /** The checkout's path; null for a task with no repo. */
  repo: string | null;
  stage: string;
  outcome: RunOutcome;
  startedAt: string;
  durationMs: number | null;
  costUsd: number | null;
}

/** `GET /runs/recent?limit=&repo=`: the newest finished runs, newest last. */
export interface RecentRuns {
  runs: RecentRun[];
}

/** One UTC day of `GET /economy/series`. */
export interface EconomySeriesDay {
  day: string;
  /** Null: the economy keeps no no-mask baseline, so nothing says what a day saved. */
  tokensSaved: number | null;
  /** Null: a fact keeps lifetime counts, not the day each one was confirmed. */
  confirmed: number | null;
  /** Null: see `confirmed`. */
  contradicted: number | null;
  /** The tokens the day's runs used, in effective tokens, from the ledger. */
  execTokens: number;
  /** The tokens the economy's own runs used that day. */
  overheadTokens: number;
}

/** `GET /economy/series?repo=&since=`: the economy day by day. */
export interface EconomySeries {
  since: string;
  days: EconomySeriesDay[];
}

/** One repo's slice of the window, for `GET /metrics?groupBy=repo`. */
export interface RepoMetrics {
  /** The checkout's path; null for tasks with no repo. */
  repo: string | null;
  tasks: Metrics["tasks"];
  escalationRate: number | null;
  firstPassVerifying: number | null;
  costUsd: number;
}

/** One engine's stage runs in the window, for `GET /metrics?groupBy=engine`. */
export interface EngineMetrics {
  /** The engine the runs started on; null for host-only stages and runs from before engines. */
  engine: EngineId | null;
  stageRuns: number;
  /** Of the first attempts that passed or failed, the share that passed; null when there were none. */
  firstPassRate: number | null;
  /** Tasks that escalated in the window with a run on this engine as their latest before it. */
  escalations: number;
  /** Runs that ended on a usage limit. */
  rateLimited: number;
  /** Over the runs that passed or failed; null when none reported turns. */
  meanTurns: number | null;
  meanDurationMs: number | null;
  costUsd: number;
}

/** One fingerprint's slice of the window's stage runs, for `GET /metrics?groupBy=fingerprint`. */
export interface FingerprintMetrics {
  /** Null for runs from before fingerprints, and host-only stages. */
  fingerprint: string | null;
  /** Stage runs started in the window. */
  runs: number;
  /** Passed over passed and failed. */
  passRate: number | null;
  costUsd: number;
  /** Started to ended, for passed and failed runs. */
  durationMs: Stats;
  stages: string[];
  engines: string[];
}

/** What `GET /metrics?groupBy=` can add a row per: one switch, one `by…` list per value. */
export const METRICS_GROUP_BY = ["repo", "engine", "fingerprint"] as const;
export type MetricsGroupBy = (typeof METRICS_GROUP_BY)[number];

/** What a repository's token economy shows in `GET /metrics` (RFC 0007 §5): the cost in effective tokens, what the guard did lately, the facts it holds, the tools masked. */
export interface EconomyMetrics {
  effective: { exec: number; overhead: number };
  overheadShare: number;
  /** Overhead runs that reported no tokens: `effective.overhead` is a floor while this is above 0. */
  overheadUnpriced: number;
  /** The guard's redirects and stops among its last 50 events per repository. */
  guard: { redirects: number; stops: number };
  facts: { active: number; promoted: number };
  /** Units (`web`, `agent`, `skill:<name>`, `luna:<tool>`) masked, summed over packs. */
  masked: number;
}

/** Time to an open PR for the tasks of one size. Minutes are wall (first run to PR) and machine (run time, without waits). */
export interface PrTimeBySize {
  size: string | null;
  tasks: number;
  wallMinutes: Stats;
  machineMinutes: Stats;
  targetMinutes: number | null;
  /** Tasks whose machine minutes met the target; null when the size has none. */
  metTarget: number | null;
  /** Median helper (pack) calls and their cost per task; null when no helper row names a task of this size yet. */
  helperCalls?: number | null;
  helperCostUsd?: number | null;
}

/** The window's helper calls of one stage family (`client`; null when a call named none). */
export interface HelperClientStats {
  client: string | null;
  calls: number;
  failed: number;
  minutes: number;
  costUsd: number;
}

/** One stage's runs started in the window, without the wait stages. */
export interface StagePassRate {
  stage: string;
  runs: number;
  passed: number;
  failed: number;
  aborted: number;
  /** Passed over passed, failed and aborted; null when none of those ran. */
  passRate: number | null;
  medianRunsPerTask: number | null;
  passedMinutes: number;
  notPassedMinutes: number;
}

export interface FailureCauseCount {
  cause: string;
  count: number;
  minutes: number;
}

export interface Scoreboard {
  /** Tasks with an `implementing` run: PR opened in the window (`bySize`), or no PR yet (`open`). */
  timeToPr: { bySize: PrTimeBySize[]; open: number };
  passRate: StagePassRate[];
  /** Failed and aborted runs per stage, by cause. */
  failures: Array<{ stage: string; causes: FailureCauseCount[] }>;
  helpers?: HelperClientStats[];
}

export interface Metrics {
  since: string;
  until: string;
  /** Set when the numbers are for one repo (`?repo=<path>`). */
  repo?: string | null;
  /** One row per repo, when asked for with `?groupBy=repo`. */
  byRepo?: RepoMetrics[];
  /** One row per engine, when asked for with `?groupBy=engine`: named engines first, then null. */
  byEngine?: EngineMetrics[];
  /** One row per fingerprint, when asked for with `?groupBy=fingerprint`. */
  byFingerprint?: FingerprintMetrics[];
  tasks: {
    created: number;
    closed: number;
    open: number;
    waitingOnYou: number;
    running: number;
    queued: number;
    /** Open tickets a session on someone's Mac works: neither waiting, running nor queued here. */
    inSession: number;
  };
  cycleTimeMs: {
    /** Created to closed, for tasks closed in the window. */
    task: Stats;
    /** Started to ended, for passed and failed stage runs started in the window. */
    perStage: Record<string, Stats & { runs: number }>;
  };
  /** Gates answered within their SLA over gates answered, and the median wait per gate (ms). */
  gates: { withinSla: number | null; answered: number; waitMs: Record<string, Stats> };
  /** The diagram's flow numbers; absent on a machine from before wave 8. */
  flow?: FlowMetrics;
  /** Time to PR by size, pass rate per stage and failures by cause. */
  scoreboard?: Scoreboard;
  /** The token economy: for `?repo=<path>` that repository's, else the sum over the repositories the machine knows. Absent with `MACHINE_ECONOMY=off`, and for `repo=` (tasks with no repository). */
  economy?: EconomyMetrics;
  /** Share of tasks whose first run of the stage passed. */
  firstPassRate: {
    verifying: number | null;
    ci_watch: number | null;
    implementing: number | null;
  };
  escalations: {
    /** Tasks that escalated at least once over tasks started in the window. */
    rate: number | null;
    topReasons: { reason: string; count: number }[];
  };
  retries: {
    perTask: Stats;
    byLoop: { verify: number; e2e: number; ci: number };
  };
  cost: {
    totalUsd: number;
    perTaskUsd: Stats;
    byStage: Record<string, number>;
  };
  queue: {
    depth: number;
    slots: Slots;
    utilisation: number | null;
  };
  /** Spend ceilings (null = none) and the trailing-24h spend the daily one applies to. */
  budget: {
    taskUsd: number | null;
    dailyUsd: number | null;
    spentTodayUsd: number;
    remainingTodayUsd: number | null;
  };
}

/** Error body for every 4xx and 5xx response. */
export interface ApiError {
  error: string;
  message: string;
  /** With 409 `idempotency_conflict`: the task the key already made. */
  taskId?: string;
  /** `POST /runs`' 429: when the engine's usage window resets (ISO), when the run said. */
  resetsAt?: string | null;
}
