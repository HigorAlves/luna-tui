// OpenAPI route definitions of the floor and the jobs (RFC 0015, B7).
import { type Floor, type Job, JobInput, JobKind, JobState, TaskState } from "@hardness/contracts";
import { createRoute, z } from "@hono/zod-openapi";

import { errorResponses, expectSame, jsonBody, jsonContent, type Same } from "../../openapi/schemas.ts";
import { EngineInfoSchema, MetricsSchema, SlotsSchema } from "./machine.openapi.ts";
import { RepoHealthSchema } from "../projects/repos.openapi.ts";
import { SlackMetricsSchema } from "../slack/slack.openapi.ts";

const FloorTicketSchema = z
  .object({ taskId: z.string(), title: z.string(), state: TaskState, column: z.string(), repo: z.string().nullable().openapi({ example: "github.com/acme/app" }), since: z.string().nullable() })
  .openapi("FloorTicket");
const named = { repo: z.string().nullable().openapi({ description: "`host/owner/name`; null for a checkout with no GitHub remote" }), name: z.string().nullable().openapi({ description: "The folder's name" }) };
const NumbersSchema = MetricsSchema.omit({ repo: true, byRepo: true, byEngine: true, byFingerprint: true, economy: true }).openapi("FloorMetrics");
const { byRepo, byEngine, economy } = MetricsSchema.shape;

export const FloorSchema = z
  .object({
    at: z.string(),
    repo: z.string().nullable(),
    slots: SlotsSchema,
    running: z.array(FloorTicketSchema),
    queued: z.array(FloorTicketSchema),
    sessions: z.array(FloorTicketSchema),
    metrics: z.object({ d7: NumbersSchema, d30: NumbersSchema }).nullable(),
    byRepo: z.array(byRepo.unwrap().element.omit({ repo: true }).extend(named)),
    byEngine: byEngine.unwrap(),
    engines: z.array(EngineInfoSchema),
    repos: z.array(RepoHealthSchema.omit({ repo: true }).extend(named).openapi("FloorRepo")),
    economy: economy.unwrap().nullable(),
    slack: z.object({ d7: SlackMetricsSchema, d30: SlackMetricsSchema }).nullable(),
    errors: z.array(z.object({ part: z.enum(["tickets", "metrics", "engines", "repos", "economy", "slack"]), message: z.string() })),
  })
  .openapi("Floor");
expectSame<Same<z.infer<typeof FloorSchema>, Floor>>();

export const floorRoute = createRoute({
  operationId: "getFloor",
  method: "get",
  path: "/floor",
  tags: ["Floor"],
  summary: "The machine at work, in one answer",
  description:
    "The slots, the tickets that run, wait for a slot or are worked by a session, the metrics of 7 and 30 days, the engines, the repositories, the economy and how fast you answer on Slack, each as its own route gives it. It carries no host path. " +
    "A part that could not be read is null or empty and named in `errors`. `repo` (`host/owner/name`) limits the tickets and the numbers to one repository; `byRepo` and `repos` stay whole. `floor.changed` on the stream says when to read it again.",
  request: { query: z.object({ repo: z.string().optional().openapi({ description: "`host/owner/name` or `owner/name`", example: "github.com/acme/app" }) }) },
  responses: { 200: jsonContent(FloorSchema, "The floor"), ...errorResponses(404) },
});

const TAGS = ["Jobs"];

export const JobSchema = z
  .object({
    id: z.string(),
    kind: JobKind,
    state: JobState,
    createdAt: z.string(),
    startedAt: z.string().nullable(),
    finishedAt: z.string().nullable(),
    error: z.object({ error: z.string(), message: z.string() }).nullable().openapi({ description: "Why it failed, as the route of the same name would have said it; `interrupted` when the backend stopped while it ran" }),
    result: z.unknown().openapi({ description: "What that route answers; null until it is done" }),
  })
  .openapi("Job");
expectSame<Same<z.infer<typeof JobSchema>, Job>>();

const JobParams = z.object({ id: z.string().openapi({ param: { name: "id", in: "path" }, description: "The job's id" }) });

export const startJobRoute = createRoute({
  operationId: "startJob",
  method: "post",
  path: "/jobs",
  tags: TAGS,
  summary: "Start slow work",
  description:
    "`input` is the body of the synchronous route of the same name (`design_spec` is `POST /design/spec`, `design_audit` `POST /design/audit`, `economy_import` `POST /economy/import`, `release_notes`, `change_evidence`, `status_report` and `access_review` the `/compliance` runs), with `repo` as `host/owner/name` in place of a path. " +
    "`Idempotency-Key` is required: the same key and body is the same job. `job.changed` on the stream, and `GET /jobs/{id}`, say how it stands. Those routes stay beside the jobs until B8. `POST /repos/config/prove` already answers 202 and is not a job here.",
  request: { headers: z.object({ "idempotency-key": z.string().optional().openapi({ description: "1 to 200 characters. Without it: 428 `precondition_required`" }) }), ...jsonBody(JobInput) },
  responses: { 202: jsonContent(JobSchema, "The job"), ...errorResponses(400, 404, 409, 428, 503) },
});

export const listJobsRoute = createRoute({
  operationId: "listJobs",
  method: "get",
  path: "/jobs",
  tags: TAGS,
  summary: "The last day's jobs",
  responses: { 200: jsonContent(z.object({ jobs: z.array(JobSchema) }), "The jobs, newest first"), ...errorResponses() },
});

export const jobRoute = createRoute({
  operationId: "getJob",
  method: "get",
  path: "/jobs/{id}",
  tags: TAGS,
  summary: "How a job stands",
  request: { params: JobParams },
  responses: { 200: jsonContent(JobSchema, "The job"), ...errorResponses(404) },
});

export const stopJobRoute = createRoute({
  operationId: "stopJob",
  method: "delete",
  path: "/jobs/{id}",
  tags: TAGS,
  summary: "Ask a job to stop",
  description: "One that waits is cancelled. One that runs is told, and ends as its work does: `cancelled` when it stopped, `done` when what it made was made first. One that ended stays as it ended.",
  request: { params: JobParams },
  responses: { 202: jsonContent(JobSchema, "The job as it stands now"), ...errorResponses(404) },
});
