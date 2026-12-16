// The task (a card) as every route answers it (`serialize`, `toTask`): built from the contracts' own schemas,
// and held to the contracts' `Task` type at compile time, so the description cannot drift from the API.
import { ArchiveReason, BudgetScope, CardAttachment, CardHints, CardSource, COLUMNS, EngineId, EvidencePack, ItemAction, ManualPriority, OriginMachine, Reporter, StageEngines, type Task, TaskClassification, TaskExecution, TaskRoute, TaskSession, TaskSource, TaskState, TriageRecord } from "@hardness/contracts";
import { z } from "@hono/zod-openapi";

import { expectSame, type Same } from "./schemas.ts";

const source = z.union([TaskSource, CardSource]);

export const RetriesSchema = z.object({
  verify: z.number().int(),
  e2e: z.number().int(),
  ci: z.number().int(),
  total: z.number().int(),
  stronger: z.number().int().optional(),
  strongerNext: z.boolean().optional(),
  continued: z.number().int().optional(),
});

export const JiraLinkSchema = z
  .object({
    key: z.string().openapi({ example: "PLAT-123" }),
    url: z.string(),
    issueType: z.string().nullable(),
    status: z.string().nullable(),
    priority: z.string().nullable(),
    dueAt: z.string().nullable(),
    syncedAt: z.string().nullable(),
    blocked: z.object({ wanted: z.string(), current: z.string().nullable(), why: z.string(), at: z.string() }).nullable(),
    linkedAt: z.string().nullable().optional(),
    timeZone: z.string().nullable().optional(),
    site: z.string().nullable().optional().openapi({ example: "acme.atlassian.net", description: "The Jira site the issue is on" }),
  })
  .openapi("JiraLink");

const SlaClockSchema = z.object({ dueAt: z.string(), overdue: z.boolean(), targetSecs: z.number(), since: z.string().openapi({ description: "When it started counting: the wait's start (gate), the run's start or the state's (stage), the creation (cycle), the creation or the link (jiraDue)" }) });
export const TaskSlaSchema = z
  .object({
    gate: SlaClockSchema.extend({ state: TaskState }).nullable(),
    stage: SlaClockSchema.extend({ stage: TaskState, warn: z.boolean() }).nullable(),
    cycle: SlaClockSchema.nullable(),
    jiraDue: SlaClockSchema.nullable(),
  })
  .openapi("TaskSla");

export const TaskLastRunSchema = z.object({
  stage: TaskState,
  engine: EngineId.nullable(),
  outcome: z.string().nullable(),
  summary: z.string().nullable(),
  at: z.string(),
});

export const TaskGateSchema = z.object({
  id: z.string().optional(),
  state: TaskState,
  requested: z.record(z.string(), z.unknown()),
});

const ReviewLinksSchema = z.object({
  at: z.string(),
  jira: z.array(z.object({ key: z.string(), url: z.string(), summary: z.string(), how: z.enum(["key", "fact", "decision"]) })),
  cards: z.array(z.object({ id: z.string(), title: z.string(), how: z.enum(["fact", "decision"]), fact: z.string().optional() })),
  suggestion: z.object({ kind: z.enum(["jira", "card"]), id: z.string(), title: z.string(), confidence: z.number(), url: z.string().optional() }).optional(),
});

/** `PlanFields`: the planner's fields of a ticket, flat. */
const PlanFieldsShape = {
  projectId: z.string().nullable(),
  labels: z.array(z.string()),
  dueAt: z.string().nullable(),
  manualPriority: ManualPriority,
  estimateMinutes: z.number().int().nullable(),
  day: z.string().nullable().openapi({ example: "2026-12-01" }),
  dayOrder: z.number().nullable(),
  startMinute: z.number().int().nullable(),
  order: z.number().nullable(),
  recurrenceId: z.string().nullable(),
  eventRef: z.string().nullable(),
  recipeId: z.string().nullable(),
  actualSeconds: z.number().int(),
  rolledCount: z.number().int(),
  lastRoll: z.object({ from: z.string(), onto: z.string() }).nullable(),
};

/** `CardFields`: what a card keeps of the entry contract. */
const CardFieldsShape = {
  sources: z.array(source),
  reporter: Reporter.nullable(),
  hints: CardHints.nullable(),
  originMachine: OriginMachine.nullable(),
  attachments: z.array(CardAttachment),
  project: z.string().nullable(),
  owners: z.array(z.string()),
  followers: z.array(z.string()),
  links: z.record(z.string(), z.string()),
  history: z.array(z.object({ author: z.string().nullable(), text: z.string(), at: z.string().nullable() })).optional(),
  demand: z.number().int().optional(),
  merged: z.array(z.object({ id: z.string(), sources: z.array(source).optional(), followers: z.array(z.string()).optional() })).optional(),
  dedup: z
    .object({
      at: z.string(),
      recordId: z.string().nullable(),
      candidates: z.array(z.object({ id: z.string(), kind: z.enum(["open", "closed", "backlog"]), score: z.number(), slot: z.number() })),
      answer: z.record(z.string(), z.object({ choice: z.string(), confidence: z.number() })).nullable(),
      outcome: z.enum(["duplicate", "related", "ask", "none", "skipped"]),
      chosen: z.enum(["duplicate", "related", "neither"]).optional(),
    })
    .optional(),
  splitFrom: z.string().optional(),
  audience: z.array(source).optional(),
  splitInto: z.array(z.string()).optional(),
  splitPart: z.object({ n: z.number().int(), of: z.number().int() }).optional(),
  dependsOn: z.array(z.string()).optional(),
  startWhenReady: z.boolean().optional(),
  riskFloor: z.enum(["low", "medium", "high"]).optional(),
  ceiling: z
    .object({
      exempt: z.boolean().optional(),
      ceilingUsd: z.number().optional(),
      grants: z.array(z.object({ at: z.string(), usd: z.number(), spentUsd: z.number(), by: z.literal("person") })).optional(),
    })
    .optional(),
  base: z.object({ card: z.string(), branch: z.string(), pending: z.literal(true).optional() }).optional(),
  related: z.array(z.string()).optional(),
  reviewLinks: ReviewLinksSchema.optional(),
  mergedInto: z.string().optional(),
  ticketChanged: z.object({ fields: z.array(z.string()), at: z.string() }).optional(),
  resolved: z.object({ repoPath: z.string().nullable(), project: z.string().nullable(), at: z.string() }).optional(),
};

export const TaskSchema = z
  .object({
    ...CardFieldsShape,
    ...PlanFieldsShape,
    id: z.string().openapi({ example: "b933eac0-7593-4564-ac9b-906df1577792" }),
    title: z.string().openapi({ example: "Cart totals show wrong price" }),
    description: z.string(),
    criteria: z.array(z.string()),
    repoPath: z.string().nullable(),
    source: TaskSource.nullable(),
    route: TaskRoute,
    branch: z.string().nullable(),
    worktreePath: z.string().nullable(),
    state: TaskState,
    column: z.enum(COLUMNS),
    waitingOnYou: z.boolean(),
    running: z.boolean(),
    queued: z.boolean(),
    retries: RetriesSchema,
    resumeTo: TaskState.nullable(),
    reason: z.string().nullable(),
    archiveReason: ArchiveReason.nullable(),
    spentUsd: z.number().nullable(),
    budget: z.object({ ceilingUsd: z.number().nullable(), exempt: z.boolean(), grantedUsd: z.number() }).optional(),
    workedMs: z.number().nullable(),
    diff: z.object({ added: z.number().int(), removed: z.number().int() }).nullable(),
    tests: z.object({ passed: z.number().int(), total: z.number().int() }).nullable(),
    jira: JiraLinkSchema.nullable(),
    sla: TaskSlaSchema.nullable(),
    stages: StageEngines,
    classification: TaskClassification.nullable(),
    record: TriageRecord.nullable(),
    evidence: EvidencePack.nullable(),
    seq: z.number().int(),
    lastRun: TaskLastRunSchema.nullable(),
    gate: TaskGateSchema.nullable(),
    number: z.number().int().nullable(),
    identifier: z.string().nullable().openapi({ example: "LUNA-14", description: "The project's prefix and the task's number; null without a project that has a prefix, or without a number" }),
    projectRef: z.object({ id: z.string(), name: z.string(), prefix: z.string().nullable(), hue: z.number() }).nullable(),
    labelRefs: z.array(z.object({ id: z.string(), name: z.string(), hue: z.number() })),
    commentCount: z.number().int(),
    subtaskCount: z.number().int(),
    subtasksDone: z.number().int(),
    criteriaDone: z.number().int().openapi({ description: "The acceptance criteria that passed Verify (the `pass` rows of `criteriaStatus` on the detail), of `criteriaTotal`" }),
    criteriaTotal: z.number().int(),
    buildPhase: z.object({ n: z.number().int().openapi({ description: "Slices committed so far" }), of: z.number().int().openapi({ description: "The plan's steps" }), name: z.string().openapi({ description: "The slice Build is on or last was on, else the next step's" }) }).nullable().openapi({ description: "Where Build stands in the plan, once a Build run exists; null before, or without a plan" }),
    activity: z.object({ label: z.string().openapi({ description: "One plain line, at most 160 characters", example: "Merging develop: lint on the merged tree (2 of 5)" }), at: z.string().openapi({ description: "When the stage said it (ISO)" }) }).nullable().openapi({ description: "What the running stage does now (the ship watch's merge, rebase or fix); null when no stage runs, or when the running stage has said nothing since it started" }),
    shipWait: z.object({ ready: z.boolean().openapi({ description: "True when the PR is ready and a person merges it; false while it waits on a blocker" }), why: z.string().openapi({ description: "The machine's words: why a person merges, or the blockers", example: "ready; auto-merge is off, so a person merges it" }), at: z.string().openapi({ description: "When the watch said it (ISO)" }) }).nullable().openapi({ description: "In Ship, what the watch waits for; null outside Ship or before the running watch said it" }),
    runningSince: z.string().nullable().openapi({ description: "When the running stage run started (ISO); null when no stage runs" }),
    evidenceSummary: z.object({ count: z.number().int().openapi({ description: "The latest Evidence Pack's media" }), seen: z.boolean().openapi({ description: "The person rated this very pack (`POST /tasks/{id}/evidence/feedback` is the only record of it); the card's tick, not a read receipt" }) }).nullable().openapi({ description: "The latest Evidence Pack in short; null without one. `evidence` keeps the whole pack" }),
    evidenceThumbs: z.array(z.object({ href: z.string().openapi({ description: "`/tasks/{id}/evidence/{sha}/{index}`: the file by the evidence route, never a path" }), kind: z.enum(["cover", "screenshot", "video"]), label: z.string() })).openapi({ description: "Up to three files of the latest Evidence Pack for the card to show small (cover and screenshots first, then video, in the pack's order); empty without a pack or a file the machine keeps here" }),
    failedCheck: z.string().nullable().openapi({ description: "The first check that failed in the ticket's latest CI watch (its name); null when it passed, no watch ran, or only counts were kept" }),
    repo: z.string().nullable().openapi({ example: "github.com/acme/app" }),
    execution: TaskExecution,
    session: TaskSession.nullable(),
    editedBySession: z.array(z.string()).openapi({ example: ["title"], description: "The fields a session wrote that no person has edited or approved since; while there are any, no clock answers its gates" }),
    hold: z.object({ kind: z.literal("budget"), scope: BudgetScope, spentUsd: z.number(), limitUsd: z.number() }).nullable(),
    completedAt: z.string().nullable(),
    actions: z.array(ItemAction),
    moves: z.array(z.object({ to: z.enum(COLUMNS), allowed: z.boolean(), reason: z.string().nullable(), confirm: z.string().nullable() })),
    createdAt: z.string(),
    updatedAt: z.string(),
  })
  .openapi("Task");
expectSame<Same<z.infer<typeof TaskSchema>, Task>>();
