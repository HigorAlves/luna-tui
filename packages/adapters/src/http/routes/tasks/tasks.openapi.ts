// OpenAPI route definitions of the tasks (the cards): the list, the work order, the detail, the edits, the gates and the actions.
// Every response a route can give is in zod; the shapes the contracts keep as interfaces are held to them with `expectSame`.
import {
  AddFindingInput, AnswersInput, ArchiveInput, ArtifactKind, type Approval, type Artifact, type BuildProgress, CardEventName, ContextInput, DecisionInput, DedupAnswerInput, DismissFindingInput,
  EditCasesInput, EditPlanInput, EditRecordInput, EditStagesInput, EngineId, BudgetInput, EscalationReasonInput, EvidenceFeedbackInput, GateHoldInput, MergeCardInput, NewTaskInput, type ShipView, type StageRun, type TaskDetail,
  type TaskDiff, type TaskDiffFile, ENTRY_KINDS, type TaskEngine, type TaskTimeline, type TimelineEntry, type TimelineStageView, type TaskEvent, type TaskPlan, type TaskPr, type TaskPrRef, type TaskPrView, type TaskProblem, type TaskQuestion, type TaskTests, type CriterionStatus, COLUMNS, PackId, TaskReports, TaskState, UpdateTaskInput, WaiveDesignFindingInput,
} from "@hardness/contracts";
import { createRoute, z } from "@hono/zod-openapi";

import { ByHeader } from "../../edited-by.ts";
import { IfMatchHeader, errorResponses, expectSame, jsonBody, jsonContent, type Same, TaskIdParams } from "../../openapi/schemas.ts";
import { TaskSchema } from "../../openapi/task.schema.ts";

const TAGS = ["Tasks"];

export const StageRunSchema = z
  .object({
    id: z.string(),
    stage: TaskState,
    attempt: z.number().int(),
    status: z.enum(["running", "passed", "failed", "paused", "aborted"]),
    outcome: z.string().nullable(),
    costUsd: z.number().nullable(),
    turns: z.number().nullable(),
    cases: z.array(z.object({ title: z.string(), ok: z.boolean() })).nullable(),
    engine: EngineId.nullable(),
    runtime: z.string().nullable(),
    modelId: z.string().nullable(),
    sdkVersion: z.string().nullable(),
    fingerprint: z.string().nullable(),
    effort: z.string().nullable(),
    tokens: z.object({ input: z.number().int(), output: z.number().int() }).nullable(),
    error: z.string().nullable(),
    durationMs: z.number().int().nullable(),
    startedAt: z.string(),
    endedAt: z.string().nullable(),
  })
  .openapi("StageRun");
expectSame<Same<z.infer<typeof StageRunSchema>, StageRun>>();

export const ApprovalSchema = z
  .object({
    id: z.string(),
    kind: TaskState,
    requested: z.record(z.string(), z.unknown()),
    decision: z.enum(["approved", "sent_back", "rejected", "answered"]).nullable(),
    reason: z.string().nullable(),
    response: z.record(z.string(), z.unknown()).nullable(),
    createdAt: z.string(),
    decidedAt: z.string().nullable(),
  })
  .openapi("Approval");
expectSame<Same<z.infer<typeof ApprovalSchema>, Approval>>();

export const TaskEventSchema = z
  .object({
    id: z.string(),
    taskId: z.string(),
    kind: z.string(),
    payload: z.record(z.string(), z.unknown()),
    at: z.string(),
    names: z.array(CardEventName).optional(),
  })
  .openapi("TaskEvent");
expectSame<Same<z.infer<typeof TaskEventSchema>, TaskEvent>>();

export const ArtifactSchema = z
  .object({ id: z.string(), stageRunId: z.string(), kind: ArtifactKind, path: z.string(), name: z.string(), href: z.string(), label: z.string(), sha256: z.string(), createdAt: z.string() })
  .openapi("Artifact");
expectSame<Same<z.infer<typeof ArtifactSchema>, Artifact>>();

export const BuildProgressSchema = z
  .object({
    scenarios: z.array(z.object({ id: z.string(), state: z.enum(["red", "green"]) })),
    budget: z.object({
      iterations: z.number(),
      tokens: z.number().nullable(),
      minutes: z.number(),
      limits: z.object({ max_iterations: z.number(), max_tokens: z.number(), max_minutes: z.number() }),
    }),
    lastCheckpoint: z.object({ sha: z.string(), follows: z.enum(["red", "green"]), at: z.string() }).nullable(),
    slices: z.array(z.object({ slice: z.number(), owner: z.enum(["implementer", "ui-designer"]), picked: z.array(z.string()).optional() })).optional(),
    helper: z
      .object({
        slice: z.number(),
        state: z.enum(["running", "returned", "conflict_rerun", "committed", "refused", "failed", "cancelled", "merge_conflict"]),
        attempt: z.number(),
        branch: z.string(),
        startedAt: z.string(),
      })
      .nullable()
      .optional(),
  })
  .openapi("BuildProgress");
expectSame<Same<z.infer<typeof BuildProgressSchema>, BuildProgress>>();

export const ShipViewSchema = z
  .object({
    pr: z.object({ slug: z.string(), number: z.number(), url: z.string() }),
    head: z.string().nullable(),
    ready: z.boolean(),
    checklist: z.array(z.object({ id: z.string(), ok: z.boolean(), detail: z.string() })),
    autoMerge: z.object({ allowed: z.boolean(), reason: z.string() }),
    review: z.object({ required: z.boolean().nullable(), by: z.string().nullable() }),
    fixRounds: z.number(),
    queued: z.boolean(),
    quietSince: z.string().nullable(),
    lastEvent: z.object({ class: z.string(), at: z.string() }).nullable(),
    at: z.string().nullable(),
  })
  .openapi("ShipView");
expectSame<Same<z.infer<typeof ShipViewSchema>, ShipView>>();

export const TaskPrRefSchema = z
  .object({
    repo: z.string().openapi({ example: "acme/app" }),
    number: z.number().int(),
    url: z.string(),
    state: z.enum(["open", "merged", "closed"]).nullable(),
    headRef: z.string().nullable(),
    baseRef: z.string().nullable(),
  })
  .openapi("TaskPrRef");
expectSame<Same<z.infer<typeof TaskPrRefSchema>, TaskPrRef>>();

export const TaskPrSchema = z
  .object({
    repo: z.string().openapi({ example: "acme/app" }),
    number: z.number().int(),
    url: z.string(),
    state: z.enum(["open", "merged", "closed"]),
    draft: z.boolean(),
    headRef: z.string(),
    baseRef: z.string(),
    checks: z.object({ state: z.enum(["pending", "passing", "failing", "none"]), passed: z.number().int(), total: z.number().int(), failed: z.array(z.string()) }),
    reviewDecision: z.enum(["approved", "changes_requested", "review_required", "none"]),
    mergeable: z.enum(["mergeable", "conflicting", "unknown"]),
    unresolvedThreads: z.number().int(),
    autoMerge: z.boolean().nullable().openapi({ description: "Whether the machine may merge by itself, from the ship watch; null when none watches it" }),
    fixRounds: z.number().int().nullable().openapi({ description: "The fixes after review so far, from the ship watch; null when none watches it" }),
  })
  .openapi("TaskPr");
expectSame<Same<z.infer<typeof TaskPrSchema>, TaskPr>>();

export const TaskPlanSchema = z
  .object({
    brief: z.string(),
    assumptions: z.array(z.string()),
    steps: z.array(z.object({ description: z.string(), files: z.array(z.string()), done_when: z.array(z.string()), est_loc: z.number() })),
    rollback: z.string().nullable(),
    risk: z.object({ level: z.string(), scores: z.record(z.string(), z.number()) }).nullable(),
    lane: z.string().nullable(),
    version: z.number().int(),
    flags: z.array(z.string()),
    approvers: z.array(z.string()),
    council: z.object({ passed: z.boolean(), rounds: z.number().int() }).nullable(),
    state: z.enum(["waiting", "approved", "sent_back"]),
    commentsSeen: z.number().int().openapi({ description: "The people's comments that existed when the plan was written, as many as the stage could read (at most 12)" }),
    commentsSince: z.number().int().openapi({ description: "The people's comments added since the plan was written: information only" }),
  })
  .openapi("TaskPlan");
expectSame<Same<z.infer<typeof TaskPlanSchema>, TaskPlan>>();

const ColumnSchema = z.enum(COLUMNS);

export const TaskTestsSchema = z
  .object({
    cases: z.array(
      z.object({
        id: z.string(),
        title: z.string(),
        criterion: z.string().nullable(),
        type: z.enum(["happy", "edge", "failure"]),
        layer: z.enum(["unit", "integration", "e2e"]).nullable(),
        verdict: z.enum(["pass", "fail", "pending"]),
        ranIn: ColumnSchema.nullable(),
        artifacts: z.array(z.string()),
      }),
    ),
    totals: z.object({ passed: z.number().int(), failed: z.number().int(), pending: z.number().int() }),
    coverage: z.object({ added: z.number().int(), covered: z.number().int(), files: z.array(z.object({ path: z.string(), added: z.number().int(), covered: z.number().int() })) }).nullable(),
    mutation: z.object({ score: z.number(), min: z.number() }).nullable(),
  })
  .openapi("TaskTests");
expectSame<Same<z.infer<typeof TaskTestsSchema>, TaskTests>>();

export const CriterionStatusSchema = z
  .object({ text: z.string(), planned: z.boolean(), cases: z.number().int(), verdict: z.enum(["pass", "fail", "pending"]), passedIn: ColumnSchema.nullable() })
  .openapi("CriterionStatus");
expectSame<Same<z.infer<typeof CriterionStatusSchema>, CriterionStatus>>();

export const TaskQuestionSchema = z
  .object({ id: z.string(), text: z.string(), options: z.array(z.string()).optional(), answer: z.string().nullable(), answeredBy: z.string().nullable(), at: z.string(), open: z.boolean() })
  .openapi("TaskQuestion");
expectSame<Same<z.infer<typeof TaskQuestionSchema>, TaskQuestion>>();

export const TaskEngineSchema = z
  .object({ pack: PackId, stage: ColumnSchema, chosen: EngineId.nullable(), default: EngineId, ranOn: EngineId.nullable(), modelId: z.string().nullable(), effort: z.string().nullable(), runs: z.number().int(), costUsd: z.number(), turns: z.number().int() })
  .openapi("TaskEngine");
expectSame<Same<z.infer<typeof TaskEngineSchema>, TaskEngine>>();

export const TaskProblemSchema = z.object({ code: z.string(), message: z.string() }).openapi("TaskProblem");
expectSame<Same<z.infer<typeof TaskProblemSchema>, TaskProblem>>();

export const TaskPrViewSchema = z.object({ pr: TaskPrSchema.nullable(), at: z.string().nullable(), problems: z.array(TaskProblemSchema) }).openapi("TaskPrView");
expectSame<Same<z.infer<typeof TaskPrViewSchema>, TaskPrView>>();

export const taskPrRoute = createRoute({
  operationId: "getTaskPr",
  method: "get",
  path: "/tasks/{id}/pr",
  tags: TAGS,
  summary: "A task's pull request, live",
  description:
    "The facts of the task's pull request as GitHub says them now (merged and closed ones too), read lightly (its facts and whether it merged: no thread, review or file). " +
    "It takes at most 4 s: then the last value held, with `at` (when its facts were read) and a `pr_stale` problem, else `pr: null` and a `pr_unreadable` problem (also when GitHub fails). Answers are kept per pull request for 45 s (open) or 5 minutes (merged, closed), one read at a time per pull request and four at once for the machine. " +
    "The pull request is found as the detail's `pr` is; a task with none and a branch looks the branch up (kept, and skipped for a task that is over). Only github.com is read.",
  request: { params: TaskIdParams },
  responses: { 200: jsonContent(TaskPrViewSchema, "The pull request, or null and why"), ...errorResponses(404) },
});

export const TaskDetailSchema = z
  .object({
    task: TaskSchema,
    stageRuns: z.array(StageRunSchema),
    approvals: z.array(ApprovalSchema),
    events: z.array(TaskEventSchema).openapi({ description: "The latest 50 entries of the activity log" }),
    artifacts: z.array(ArtifactSchema),
    reports: TaskReports.optional(),
    buildProgress: BuildProgressSchema.nullable().optional(),
    ship: ShipViewSchema.nullable().optional(),
    pr: TaskPrRefSchema.nullable().openapi({ description: "The task's pull request as the machine holds it (ship watch, session, last PR it opened); no call to GitHub: `GET /tasks/{id}/pr` has the live facts" }),
    plan: TaskPlanSchema.nullable().openapi({ description: "The latest plan gate, typed; null before there is one" }),
    tests: TaskTestsSchema,
    criteriaStatus: z.array(CriterionStatusSchema),
    questions: z.array(TaskQuestionSchema),
    engines: z.array(TaskEngineSchema),
  })
  .openapi("TaskDetail");
expectSame<Same<z.infer<typeof TaskDetailSchema>, TaskDetail>>();

const TimelineActorSchema = z.object({ kind: z.enum(["person", "agent", "system"]), name: z.string(), engine: z.string().optional() });

export const TimelineEntrySchema = z
  .object({
    id: z.string(),
    at: z.string(),
    actor: TimelineActorSchema,
    kind: z.enum(ENTRY_KINDS),
    text: z.string().openapi({ example: "Asked: \"Should a Stop count as Finished?\"" }),
    quote: z.string().optional(),
    tone: z.enum(["normal", "waiting", "back"]),
    waitMs: z.number().int().optional(),
    queuePosition: z.number().int().nullable().optional().openapi({ description: "Only on `waiting_for_start` and `queued`: the place in the line for a slot (1 is next), in the order the tickets joined it; known only while the wait is open, else null" }),
  })
  .openapi("TimelineEntry");
expectSame<Same<z.infer<typeof TimelineEntrySchema>, TimelineEntry>>();

export const TimelineStageSchema = z
  .object({
    stage: ColumnSchema,
    start: z.string(),
    end: z.string().nullable(),
    durationMs: z.number().int(),
    current: z.boolean(),
    limitMs: z.number().int().nullable(),
    by: TimelineActorSchema.extend({ how: z.string().openapi({ example: "your Approve, plan v2" }) }),
    summary: z.string().nullable().openapi({ example: "4 criteria, 3h, 1 question · plan sent back once", description: "The one line under the stage, from the stage's own entries; null when there is nothing to say" }),
    waitingOnYouMs: z.number().int(),
    entries: z.array(TimelineEntrySchema).optional(),
  })
  .openapi("TimelineStage");
expectSame<Same<z.infer<typeof TimelineStageSchema>, TimelineStageView>>();

export const TaskTimelineSchema = z
  .object({
    since: z.string(),
    totals: z.object({ agentsMs: z.number().int(), onYouMs: z.number().int(), waitingForStartMs: z.number().int(), notTriagedMs: z.number().int(), wallMs: z.number().int() }),
    stages: z.array(TimelineStageSchema),
    next: z.object({ stage: ColumnSchema, when: z.string() }).nullable(),
    movesBack: z.number().int(),
    nextCursor: z.string().nullable(),
  })
  .openapi("TaskTimeline");
expectSame<Same<z.infer<typeof TaskTimelineSchema>, TaskTimeline>>();

export const taskTimelineRoute = createRoute({
  operationId: "getTaskTimeline",
  method: "get",
  path: "/tasks/{id}/timeline",
  tags: TAGS,
  summary: "A task's timeline",
  description:
    "The journey through the stages and how the wall-clock time was spent (`totals`: agents, you, waiting for a start, not yet triaged: they add up to `wallMs`), assembled from every event of the task (not the last 50), its gates, runs and comments. " +
    "`view=stages` (default) lists the entries of the current stage; `everything` those of every stage. Entries are the newest `limit` (at most 200, default 100) before `before`, a `nextCursor` from an earlier answer; `nextCursor` is null when these are the first. " +
    "Every event is an entry; a kind the page has no word for is `other`. The `text` is the machine's own wording.",
  request: {
    params: TaskIdParams,
    query: z.object({
      view: z.enum(["stages", "everything"]).default("stages"),
      before: z.string().optional().openapi({ description: "A `nextCursor`: only the entries before it" }),
      limit: z.coerce.number().int().min(1).max(200).default(100),
    }),
  },
  responses: { 200: jsonContent(TaskTimelineSchema, "The timeline"), ...errorResponses(400, 404) },
});

export const TaskDiffFileSchema = z
  .object({ path: z.string(), status: z.enum(["A", "M", "D", "R"]), added: z.number(), removed: z.number() })
  .openapi("TaskDiffFile");
expectSame<Same<z.infer<typeof TaskDiffFileSchema>, TaskDiffFile>>();

export const TaskDiffSchema = z
  .object({
    base: z.string(),
    head: z.string(),
    files: z.array(TaskDiffFileSchema),
    patch: z.string().optional(),
    truncated: z.boolean().optional(),
  })
  .openapi("TaskDiff");
expectSame<Same<z.infer<typeof TaskDiffSchema>, TaskDiff>>();

/** `POST /tasks/:id/questions/post`: the task, and whether this tap posted the comment (false when the same questions were already posted). */
export const PostedTaskSchema = TaskSchema.extend({ posted: z.boolean() }).openapi("PostedTask");

const FindingParams = TaskIdParams.extend({
  findingId: z.string().openapi({ param: { name: "findingId", in: "path" }, description: "The finding's id (cut to 200 characters)" }),
});

const taskResponse = (description: string) => jsonContent(TaskSchema, description);
/** What a route that changes a card can refuse: a bad body, an unknown card, a card not in a state that allows it. */
const changes = errorResponses(400, 404, 409);

export const listTasksRoute = createRoute({
  operationId: "listTasks",
  method: "get",
  path: "/tasks",
  tags: TAGS,
  summary: "Every task",
  description: "Every card, with its usage, clocks and glance. `X-Luna-Seq` is the sequence number to stream from after this read (`GET /events?since=`).",
  responses: {
    200: { ...jsonContent(z.array(TaskSchema), "The tasks"), headers: { "X-Luna-Seq": { description: "The last sequence number when the list was read", schema: { type: "integer" as const } } } },
    ...errorResponses(),
  },
});

export const createTaskRoute = createRoute({
  operationId: "createTask",
  method: "post",
  path: "/tasks",
  tags: TAGS,
  summary: "Create a work order",
  description: "With an `Idempotency-Key`, a retry answers the task already made (200); `start` starts it too. The same key with another body is 409 `idempotency_conflict`; a client `id` that is in use, or was, is 409 `id_taken` (the key is looked at first). 409 `no_checkout` for a `start` of a `repo` the machine has no checkout of: the ticket is made, and `taskId` names it. 409 `held_safety` when the safety screen holds the text of a Luna Notch ticket, of a session ticket or of a tracker source, or holds the ticket behind a source. No task is made. A ticket that an operator makes (`luna`, `by: person`) is not screened.",
  request: {
    ...jsonBody(NewTaskInput),
    headers: z.object({
      "idempotency-key": z.string().optional().openapi({ description: "The Idempotency-Key header, 1 to 200 characters; a retry with the same key answers the task made the first time" }),
    }),
  },
  responses: {
    201: taskResponse("The task was created"),
    200: taskResponse("An `Idempotency-Key` retry: the task made the first time"),
    ...errorResponses(400, 409),
  },
});

export const getTaskRoute = createRoute({
  operationId: "getTask",
  method: "get",
  path: "/tasks/{id}",
  tags: TAGS,
  summary: "One task in full",
  description: "The task with its stage runs, approvals, latest events, artifacts, Build and Verify reports, build progress and the watched PR's checklist.",
  request: { params: TaskIdParams },
  responses: { 200: jsonContent(TaskDetailSchema, "The task and what it did"), ...errorResponses(404) },
});

export const updateTaskRoute = createRoute({
  operationId: "updateTask",
  method: "patch",
  path: "/tasks/{id}",
  tags: TAGS,
  summary: "Edit a task",
  description: "With `If-Match` (the `seq` the edit was made on, a bare decimal), a field the edit names that changed since is 409 `stale_seq`, with the task as it is now in `current`.",
  request: { params: TaskIdParams, headers: IfMatchHeader, ...jsonBody(UpdateTaskInput) },
  responses: { 200: taskResponse("The task after the edit"), ...changes },
});

export const editPlanRoute = createRoute({
  operationId: "editTaskPlan",
  method: "patch",
  path: "/tasks/{id}/plan",
  tags: TAGS,
  summary: "Edit the plan",
  description: "Changes the plan while it waits for approval (409 `no_plan` when the card has none open, `plan_approved` after).",
  request: { params: TaskIdParams, headers: ByHeader, ...jsonBody(EditPlanInput) },
  responses: { 200: taskResponse("The task after the edit"), ...changes },
});

export const editRecordRoute = createRoute({
  operationId: "editTaskRecord",
  method: "patch",
  path: "/tasks/{id}/record",
  tags: TAGS,
  summary: "Correct the Triage Record",
  description: "A person's correction of the Triage Record while the card waits at a gate: enum values only.",
  request: { params: TaskIdParams, headers: ByHeader, ...jsonBody(EditRecordInput) },
  responses: { 200: taskResponse("The task after the edit"), ...changes },
});

export const postQuestionsRoute = createRoute({
  operationId: "postTaskQuestions",
  method: "post",
  path: "/tasks/{id}/questions/post",
  tags: TAGS,
  summary: "Post the open questions",
  description: "A person's tap: post the open questions where the card came from. Idempotent. 409 `no_questions` when the card is not waiting for answers, `secret` when a question carries a token.",
  request: { params: TaskIdParams },
  responses: { 200: jsonContent(PostedTaskSchema, "The task, and whether this call posted the comment"), ...changes },
});

export const editCasesRoute = createRoute({
  operationId: "editTaskCases",
  method: "patch",
  path: "/tasks/{id}/cases",
  tags: TAGS,
  summary: "Edit the test cases",
  description: "Replaces test_design's cases while the test check is open (409 `no_cases` otherwise).",
  request: { params: TaskIdParams, headers: ByHeader, ...jsonBody(EditCasesInput) },
  responses: { 200: taskResponse("The task after the edit"), ...changes },
});

export const editStagesRoute = createRoute({
  operationId: "editTaskStages",
  method: "patch",
  path: "/tasks/{id}/stages",
  tags: TAGS,
  summary: "Change a pack's engine",
  description: "Changes the engine a pack runs on for this task, until that pack's stage starts (409 `stage_started` after).",
  request: { params: TaskIdParams, ...jsonBody(EditStagesInput) },
  responses: { 200: taskResponse("The task after the change"), ...changes },
});

export const taskDiffRoute = createRoute({
  operationId: "getTaskDiff",
  method: "get",
  path: "/tasks/{id}/diff",
  tags: TAGS,
  summary: "The branch against its base",
  description: "One row per file; `?file=<path>` adds that file's patch (404 `no_file` unless the path is one of the rows, `no_worktree` when the task has none).",
  request: { params: TaskIdParams, query: z.object({ file: z.string().optional().openapi({ description: "A path from `files`: adds its patch" }) }) },
  responses: { 200: jsonContent(TaskDiffSchema, "The diff"), ...errorResponses(404) },
});

export const deleteTaskRoute = createRoute({
  operationId: "deleteTask",
  method: "delete",
  path: "/tasks/{id}",
  tags: TAGS,
  summary: "Delete a task",
  request: { params: TaskIdParams },
  responses: { 204: { description: "The task is gone" }, ...errorResponses(404, 409) },
});

export const startTaskRoute = createRoute({
  operationId: "startTask",
  method: "post",
  path: "/tasks/{id}/start",
  tags: TAGS,
  summary: "Start a draft",
  request: { params: TaskIdParams },
  responses: { 200: taskResponse("The task, started"), ...changes },
});

export const answersRoute = createRoute({
  operationId: "answerTask",
  method: "post",
  path: "/tasks/{id}/answers",
  tags: TAGS,
  summary: "Answer the open questions",
  request: { params: TaskIdParams, ...jsonBody(AnswersInput) },
  responses: { 200: taskResponse("The task after the answers"), ...changes },
});

export const decisionRoute = createRoute({
  operationId: "decideTask",
  method: "post",
  path: "/tasks/{id}/decision",
  tags: TAGS,
  summary: "Decide the gate",
  description: "Approves or sends back whatever the task is waiting on, including an escalation. With `gate` (the task's `gate.id`), 409 `stale_gate` when that is no longer the open gate. A review task `escalated` because its verdict was not posted (`gate.requested.escalation` is `head_moved` when the PR moved) takes `sent_back`, comment optional: it reviews the PR's current head again and posts nothing. `edits` (with `approved` only) changes the drafted PR review before it is posted: `{ event?, body?, comments?: [{ path, line, side?, body }], threadReplies?: [{ threadId, body, resolve }] }`. A part sent replaces the drafted one whole; a part left out stays. `headSha` and the machine's own marks are not editable. 400 `edits_need_approval` with any other decision, 400 `unknown_thread`, 409 `no_review_to_edit` at a gate with no drafted review. The edit is logged as `review.edited`.",
  request: { params: TaskIdParams, ...jsonBody(DecisionInput) },
  responses: { 200: taskResponse("The task after the decision"), ...changes },
});

export const escalationReasonRoute = createRoute({
  operationId: "correctEscalationReason",
  method: "post",
  path: "/tasks/{id}/escalation-reason",
  tags: TAGS,
  summary: "Correct an escalation's reason",
  description: "Corrects the reason an escalation was decided with (the enum only); the card stays at its escalated gate.",
  request: { params: TaskIdParams, ...jsonBody(EscalationReasonInput) },
  responses: { 200: taskResponse("The task after the correction"), ...changes },
});

export const gateHoldRoute = createRoute({
  operationId: "holdGate",
  method: "post",
  path: "/tasks/{id}/gate/hold",
  tags: TAGS,
  summary: "Hold or release the escalated gate",
  description: "Asks the open escalated gate to wait (`hold: true`: the machine never answers it by itself) or to go back to the clock (`hold: false`: its wait counts afresh). It sets `auto.held` on the gate. 409 `no_escalation` when the card has no open escalated gate.",
  request: { params: TaskIdParams, ...jsonBody(GateHoldInput) },
  responses: { 200: taskResponse("The task, its gate held or released"), ...changes },
});

export const budgetRoute = createRoute({
  operationId: "setTaskBudget",
  method: "post",
  path: "/tasks/{id}/budget",
  tags: TAGS,
  summary: "Set or lift a card's ceiling in money",
  description: "`{ exempt: true }` lifts the machine's ceiling (`MACHINE_TASK_BUDGET_USD`) for this card, `{ exempt: false }` puts it back; `{ ceilingUsd: n }` gives the card a ceiling of its own and `{ ceilingUsd: null }` takes its own away. Kept on the card (`ceiling`); what earlier approves at the budget gate granted stays. A card already at its budget gate stays there until a person approves. The task carries the ceiling in force as `budget`.",
  request: { params: TaskIdParams, ...jsonBody(BudgetInput) },
  responses: { 200: taskResponse("The task, with its ceiling in force"), ...changes },
});

export const archiveRoute = createRoute({
  operationId: "archiveTask",
  method: "post",
  path: "/tasks/{id}/archive",
  tags: TAGS,
  summary: "Archive a task",
  description: "Ends the task as archived with a reason (duplicate, sla_expired, rejected, not_for_agent, pr_closed).",
  request: { params: TaskIdParams, ...jsonBody(ArchiveInput) },
  responses: { 200: taskResponse("The task, archived"), ...changes },
});

export const contextRoute = createRoute({
  operationId: "provideTaskContext",
  method: "post",
  path: "/tasks/{id}/context",
  tags: TAGS,
  summary: "Answer Intake's context gate",
  description: "A person picks the repository or project, or adds text; the card goes back through the check.",
  request: { params: TaskIdParams, ...jsonBody(ContextInput) },
  responses: { 200: taskResponse("The task after the context"), ...changes },
});

export const dedupRoute = createRoute({
  operationId: "answerDedup",
  method: "post",
  path: "/tasks/{id}/dedup",
  tags: TAGS,
  summary: "Answer Intake's dedup gate",
  description: "\"Duplicate of one\", \"related to some\" or \"neither\".",
  request: { params: TaskIdParams, ...jsonBody(DedupAnswerInput) },
  responses: { 200: taskResponse("The task after the answer"), ...changes },
});

export const mergeRoute = createRoute({
  operationId: "mergeTask",
  method: "post",
  path: "/tasks/{id}/merge",
  tags: TAGS,
  summary: "Merge a duplicate into another card",
  description: "A person marks the task as a duplicate of another card: its report merges into it.",
  request: { params: TaskIdParams, ...jsonBody(MergeCardInput) },
  responses: { 200: taskResponse("The task, merged"), ...changes },
});

export const unmergeRoute = createRoute({
  operationId: "unmergeTask",
  method: "post",
  path: "/tasks/{id}/unmerge",
  tags: TAGS,
  summary: "Undo a merge",
  description: "The duplicate comes back as a new card.",
  request: { params: TaskIdParams },
  responses: { 200: taskResponse("The task, unmerged"), ...changes },
});

export const evidenceFeedbackRoute = createRoute({
  operationId: "sendEvidenceFeedback",
  method: "post",
  path: "/tasks/{id}/evidence/feedback",
  tags: TAGS,
  summary: "Rate the Evidence Pack",
  description: "A person's thumbs on the card's Evidence Pack: useful or not, with a short note. A card with no pack is a 409 (`no_evidence`).",
  request: { params: TaskIdParams, ...jsonBody(EvidenceFeedbackInput) },
  responses: { 200: taskResponse("The task"), ...changes },
});

export const dismissFindingRoute = createRoute({
  operationId: "dismissFinding",
  method: "post",
  path: "/tasks/{id}/findings/{findingId}/dismiss",
  tags: TAGS,
  summary: "Dismiss a finding",
  description: "A person dismisses one of the findings the last Verify reported, while the card waits at awaiting_ship.",
  request: { params: FindingParams, ...jsonBody(DismissFindingInput) },
  responses: { 200: taskResponse("The task"), ...changes },
});

export const waiveDesignFindingRoute = createRoute({
  operationId: "waiveDesignFinding",
  method: "post",
  path: "/tasks/{id}/design/findings/{findingId}/waive",
  tags: TAGS,
  summary: "Waive a design finding",
  description: "A person waives one design finding at the design sign-off, with a kind and a reason: not at any other gate (409), not a finding the gate does not hold (404).",
  request: { params: FindingParams, ...jsonBody(WaiveDesignFindingInput) },
  responses: { 200: taskResponse("The task"), ...changes },
});

export const addFindingRoute = createRoute({
  operationId: "addFinding",
  method: "post",
  path: "/tasks/{id}/findings",
  tags: TAGS,
  summary: "Add a finding",
  description: "A person adds a finding Verify missed.",
  request: { params: TaskIdParams, ...jsonBody(AddFindingInput) },
  responses: { 200: taskResponse("The task"), ...changes },
});

export const abortRoute = createRoute({
  operationId: "abortTask",
  method: "post",
  path: "/tasks/{id}/abort",
  tags: TAGS,
  summary: "Abort the running stage",
  request: { params: TaskIdParams },
  responses: { 200: taskResponse("The task after the abort"), ...changes },
});

export const resumeRoute = createRoute({
  operationId: "resumeTask",
  method: "post",
  path: "/tasks/{id}/resume",
  tags: TAGS,
  summary: "Resume a paused stage",
  description: "Re-runs the stage a task paused in after a usage limit.",
  request: { params: TaskIdParams },
  responses: { 200: taskResponse("The task, running again"), ...changes },
});

export const rewatchRoute = createRoute({
  operationId: "rewatchTask",
  method: "post",
  path: "/tasks/{id}/rewatch",
  tags: TAGS,
  summary: "Look at the PR again now",
  description: "A card watching its PR (`pr_watch`) runs its route's first stage again at once (a re-review, a CI watch, addressing the threads), on the PR's head as it is now. 409 `not_watching` for a card that is not watching; 409 `task_busy` or 500 when its workspace cannot be moved to the head (commits never pushed).",
  request: { params: TaskIdParams },
  responses: { 200: taskResponse("The task, running its first stage again"), ...changes },
});

export const restoreRoute = createRoute({
  operationId: "restoreTask",
  method: "post",
  path: "/tasks/{id}/restore",
  tags: TAGS,
  summary: "Bring back a card archived as closed whose PR is open",
  description: "A card archived because its PR closed, when GitHub says the PR is open after all: its workspace is made again at the PR's head and it watches the PR again (a feature card at `awaiting_ship`, a PR card at `pr_watch`). 409 `not_restorable` for any other card, or when GitHub does not say the PR is open.",
  request: { params: TaskIdParams },
  responses: { 200: taskResponse("The task, watching its PR again"), ...changes },
});

export const removeWorktreeRoute = createRoute({
  operationId: "removeTaskWorktree",
  method: "post",
  path: "/tasks/{id}/worktree/remove",
  tags: TAGS,
  summary: "Remove the worktree",
  description: "Removes the task's worktree from disk; the task and its branch stay. 409 `unpushed_commits` unless `?discard=true`.",
  request: { params: TaskIdParams, query: z.object({ discard: z.string().optional().openapi({ description: "`true` drops commits that were never pushed" }) }) },
  responses: { 200: taskResponse("The task, without its worktree"), ...changes },
});
