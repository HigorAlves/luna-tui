// OpenAPI route definitions of a run's logs and of the bytes it left (RFC 0015, "Logs and artifacts").
import { createRoute, z } from "@hono/zod-openapi";

import { CONTENT_TYPES } from "./file-response.ts";
import { errorResponses, jsonContent, TaskIdParams } from "../../openapi/schemas.ts";

const TAGS = ["Runs"];

export const LogLineSchema = z
  .object({
    n: z.number().int().openapi({ description: "The line's number in its log, from 1; the same live and kept" }),
    at: z.string().nullable().openapi({ description: "When it was written; null for a log kept before lines had a time" }),
    text: z.string().openapi({ description: "Redacted with the machine's secrets, the repository's and the run's own" }),
  })
  .openapi("LogLine");

const RunParams = TaskIdParams.extend({ runId: z.string().openapi({ param: { name: "runId", in: "path" }, description: "A stage run of the task (`stageRuns[].id`)" }) });
const which = z.string().optional().openapi({ description: "Which of the run's logs (`GET …/logs`): `main` without it", example: "plan-2" });
const digits = (description: string) => z.string().optional().openapi({ description });

export const listLogsRoute = createRoute({
  operationId: "listRunLogs",
  method: "get",
  path: "/tasks/{id}/runs/{runId}/logs",
  tags: TAGS,
  summary: "A run's logs",
  description: "The run's own (`main`), the host's checks (`checks`) and one for each sub-run it started, by name.",
  request: { params: RunParams },
  responses: {
    200: jsonContent(z.object({ logs: z.array(z.object({ log: z.string(), live: z.boolean().openapi({ description: "Its container is running now" }) })) }), "The logs"),
    ...errorResponses(404),
  },
});

export const readLogRoute = createRoute({
  operationId: "readRunLog",
  method: "get",
  path: "/tasks/{id}/runs/{runId}/log",
  tags: TAGS,
  summary: "A page of a run's log",
  description: "From line `from` (1 without it), at most `limit` lines (1000). `next` is where to read on; null at the end of a log that ended. A run that kept none is 404 `no_log`.",
  request: { params: RunParams, query: z.object({ from: digits("The first line's number"), limit: digits("The most lines, 1 to 1000"), log: which }) },
  responses: { 200: jsonContent(z.object({ lines: z.array(LogLineSchema), next: z.number().int().nullable() }), "The lines"), ...errorResponses(400, 404) },
});

export const streamLogRoute = createRoute({
  operationId: "streamRunLog",
  method: "get",
  path: "/tasks/{id}/runs/{runId}/log/stream",
  tags: TAGS,
  summary: "A run's log as it is written",
  description: "A `text/event-stream`: each `line` event has `id: <n>` and a `LogLine`; `ping` keeps the connection alive, and `end` closes it. It resumes after `Last-Event-ID`, else after `after`. The container is followed only while the stream is read.",
  request: {
    params: RunParams,
    headers: z.object({ "last-event-id": z.string().optional().openapi({ description: "The number of the last line received" }) }),
    query: z.object({ after: digits("As `Last-Event-ID`, for a client that cannot send it"), log: which }),
  },
  responses: { 200: { description: "The event stream", content: { "text/event-stream": { schema: LogLineSchema } } }, ...errorResponses(400, 404, 429) },
});

const bytes = Object.fromEntries(CONTENT_TYPES.map((type) => [type, { schema: z.string().openapi({ format: "binary" }) }]));
const fileResponses = {
  200: { description: "The file, always a download", content: bytes },
  206: { description: "The range asked for", content: bytes },
  ...errorResponses(404, 416),
};
const range = z.object({ range: z.string().optional().openapi({ description: "One byte range", example: "bytes=0-1023" }) });

export const artifactRoute = createRoute({
  operationId: "readArtifact",
  method: "get",
  path: "/tasks/{id}/artifacts/{artifactId}",
  tags: TAGS,
  summary: "An artifact's bytes",
  description: "The file an artifact's row names, found by the row alone. A download with `nosniff` and a sandboxed policy, whatever it is.",
  request: { params: TaskIdParams.extend({ artifactId: z.string().openapi({ param: { name: "artifactId", in: "path" } }) }), headers: range },
  responses: fileResponses,
});

export const listEvidenceRoute = createRoute({
  operationId: "listEvidence",
  method: "get",
  path: "/tasks/{id}/evidence",
  tags: TAGS,
  summary: "The files of the task's evidence pack",
  request: { params: TaskIdParams },
  responses: {
    200: jsonContent(z.object({ sha: z.string(), files: z.array(z.object({ index: z.number().int(), kind: z.string(), name: z.string(), label: z.string(), href: z.string() })) }), "The files the machine keeps"),
    ...errorResponses(404),
  },
});

export const evidenceFileRoute = createRoute({
  operationId: "readEvidence",
  method: "get",
  path: "/tasks/{id}/evidence/{sha}/{index}",
  tags: TAGS,
  summary: "An evidence file's bytes",
  request: {
    params: TaskIdParams.extend({
      sha: z.string().openapi({ param: { name: "sha", in: "path" }, description: "The pack's commit" }),
      index: z.string().openapi({ param: { name: "index", in: "path" }, description: "The file's place in the pack" }),
    }),
    headers: range,
  },
  responses: fileResponses,
});
