// OpenAPI route definitions of the board in the backend (RFC 0015): a batch of tickets, a drag, a ticket's session, and the budgets.
import { BatchInput, Budget, HandoffInput, MoveInput, RaiseBudgetInput, ReleaseSessionInput, SessionReportInput, SetBudgetInput, TakeSessionInput, TaskState, type BatchResult } from "@hardness/contracts";
import { createRoute, z } from "@hono/zod-openapi";

import { errorResponses, expectSame, jsonBody, jsonContent, type Same, TaskIdParams } from "../../openapi/schemas.ts";
import { TaskSchema } from "../../openapi/task.schema.ts";
import { IdempotencyKeyHeader } from "../../idempotency.ts";
import { IfMatchHeader, RevHeader } from "../preconditions.ts";

export const BatchResultSchema = z
  .object({
    tickets: z.array(
      z.object({
        ref: z.string(),
        id: z.string(),
        number: z.number().int().nullable(),
        created: z.boolean(),
        start: z.union([z.object({ ok: z.literal(true), state: TaskState }), z.object({ ok: z.literal(false), error: z.string(), message: z.string() })]).nullable(),
      }),
    ),
  })
  .openapi("BatchResult");
expectSame<Same<z.infer<typeof BatchResultSchema>, BatchResult>>();

export const batchRoute = createRoute({
  operationId: "createTasksBatch", method: "post", path: "/tasks/batch", tags: ["Tasks"],
  summary: "Create up to 50 tickets, all or none",
  description: "Each row has its own `idempotencyKey`, the one `POST /tasks` would take for it: a retry of the batch, or of part of it, answers the tickets already made (`created: false`). `dependsOnRefs` name a `ref` of the body, else the key of a ticket made before (400 `unknown_ref`). Starts run after the create, one outcome a row: a row with no checkout answers `no_checkout`. A conflict in one row (409 `idempotency_conflict`, `id_taken`) refuses the batch and names its `ref`. 409 `held_safety` when the safety screen holds the text or the source of any row: no row is made.",
  request: { ...jsonBody(BatchInput) },
  responses: { 201: jsonContent(BatchResultSchema, "Every row's ticket"), ...errorResponses(400, 409) },
});

export const moveRoute = createRoute({
  operationId: "moveTask", method: "post", path: "/tasks/{id}/move", tags: ["Tasks"],
  summary: "Move a ticket to a column",
  description:
    "`to` is a column. A person moves a ticket by hand only from Intake, as the ticket's `moves` say: a draft moved to the column its route starts in (Triage for a feature) is started; a draft moved to Done is cancelled, archived with reason `cancelled` (it needs `confirm: true`, else 428 with the sentence to show), and stays in Done. Every other move is 409 `illegal_move` with the reason: a gate's decision and a session's release, hand-off and finish are the ticket's actions and their routes, never a move. 409 `stale_seq` when the state, the open gate or the session changed after `If-Match`. An optional `Idempotency-Key` answers a retry what the first request answered.",
  request: { params: TaskIdParams, headers: IfMatchHeader.extend(IdempotencyKeyHeader.shape), ...jsonBody(MoveInput) },
  responses: { 200: jsonContent(TaskSchema, "The task after the move"), ...errorResponses(400, 404, 409, 428) },
});

const SESSIONS = ["Sessions"];
export const takeSessionRoute = createRoute({
  operationId: "takeTaskSession", method: "post", path: "/tasks/{id}/session", tags: SESSIONS,
  summary: "A session takes a ticket",
  description: "From a feature draft that is not queued (409 `invalid_transition`). The same `sessionId` again is 200; another one is 409 `session_held`.",
  request: { params: TaskIdParams, ...jsonBody(TakeSessionInput) },
  responses: { 201: jsonContent(TaskSchema, "Taken"), 200: jsonContent(TaskSchema, "It held the ticket already"), ...errorResponses(400, 404, 409) },
});
export const reportSessionRoute = createRoute({
  operationId: "reportTaskSession", method: "patch", path: "/tasks/{id}/session", tags: SESSIONS,
  summary: "A session reports",
  description: "409 `session_mismatch` for a wrong id, or a session that ended. A `reportKey` seen before changes nothing. A pull request's state is what the machine reads on GitHub, not the session's word. 409 `pr_mismatch` for one that is not the ticket's repository's, not open when it is first reported, or not of the reported `branch`; nothing of that report is kept.",
  request: { params: TaskIdParams, ...jsonBody(SessionReportInput) },
  responses: { 200: jsonContent(TaskSchema, "The task"), ...errorResponses(400, 404, 409) },
});
export const releaseSessionRoute = createRoute({
  operationId: "releaseTaskSession", method: "delete", path: "/tasks/{id}/session", tags: SESSIONS,
  summary: "A session lets a ticket go",
  description: "By its holder, or with `force` from a person's click. The ticket is a draft again.",
  request: { params: TaskIdParams, ...jsonBody(ReleaseSessionInput) },
  responses: { 204: { description: "Released" }, ...errorResponses(400, 404, 409) },
});
export const finishSessionRoute = createRoute({
  operationId: "finishTaskSession", method: "post", path: "/tasks/{id}/session/finish", tags: SESSIONS,
  summary: "Close a session's ticket",
  description: "By its holder, or with `force` from a person's click (the ticket's `finish_session` action). The session's hold ends and the ticket is closed; the session stays on the card. 409 `session_mismatch` for a wrong id or a ticket no session holds.",
  request: { params: TaskIdParams, ...jsonBody(ReleaseSessionInput) },
  responses: { 200: jsonContent(TaskSchema, "The task, closed"), ...errorResponses(400, 404, 409) },
});
export const handoffRoute = createRoute({
  operationId: "handOffTask", method: "post", path: "/tasks/{id}/handoff", tags: SESSIONS,
  summary: "Give a session's ticket to the pipeline",
  description: "The ticket is released and started in one go. `branch` and `note` reach its first stage as context only.",
  request: { params: TaskIdParams, ...jsonBody(HandoffInput) },
  responses: { 200: jsonContent(TaskSchema, "The task"), ...errorResponses(400, 404, 409) },
});

const BUDGETS = ["Budgets"];
const BudgetSchema = Budget;
const BudgetParams = z.object({ scope: z.string().openapi({ param: { name: "scope", in: "path" }, example: "project" }), id: z.string().openapi({ param: { name: "id", in: "path" }, description: "A project id or `today`" }) });
export const listBudgetsRoute = createRoute({ operationId: "listBudgets", method: "get", path: "/budgets", tags: BUDGETS, summary: "The budgets", description: "The day's (the trailing 24 hours), each project's (the calendar month in the planner's time zone), and two views, with a null `rev`: each open ticket's with a ceiling in force or an exemption, and each repository's that has one. A limit a person set wins over the environment's.", responses: { 200: jsonContent(z.object({ budgets: z.array(BudgetSchema) }), "The budgets"), ...errorResponses() } });
export const setBudgetRoute = createRoute({ operationId: "setBudget", method: "put", path: "/budgets/{scope}/{id}", tags: BUDGETS, summary: "Set a budget", description: "Null clears it. 409 `stale_rev` with `current`. A repository's is in its luna.yaml and a ticket's is set by `POST /tasks/{id}/budget` (400 here).", request: { params: BudgetParams, headers: RevHeader, ...jsonBody(SetBudgetInput) }, responses: { 200: jsonContent(BudgetSchema, "The budget"), ...errorResponses(400, 404, 409, 428) } });
export const raiseBudgetRoute = createRoute({ operationId: "raiseBudget", method: "post", path: "/budgets/{scope}/{id}/raise", tags: BUDGETS, summary: "Raise a budget", description: "A project's or the day's, above what is spent (409 `limit_too_low`); the queue goes on. A ticket's ceiling is `POST /tasks/{id}/budget`, and an approve at its gate grants one more (400 here).", request: { params: BudgetParams, ...jsonBody(RaiseBudgetInput) }, responses: { 200: jsonContent(z.object({ budget: BudgetSchema }), "The budget"), ...errorResponses(400, 404, 409, 428) } });
