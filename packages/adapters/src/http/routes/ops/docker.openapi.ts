// OpenAPI route definitions of the Docker cleanup: what Docker holds, and a cleanup started as a job.
import { DockerCleanupInput, DockerUsage } from "@hardness/contracts";
import { createRoute, z } from "@hono/zod-openapi";

import { errorResponses, jsonBody, jsonContent } from "../../openapi/schemas.ts";
import { JobSchema } from "./ops.openapi.ts";

const TAGS = ["Docker"];

export const dockerUsageRoute = createRoute({
  operationId: "getDockerUsage",
  method: "get",
  path: "/docker/usage",
  tags: TAGS,
  summary: "What Docker holds",
  description:
    "Each kind's size and unused part as `docker system df` says them, and the part the machine made (null for the build cache, which cannot tell). `lastRun` is the newest cleanup that ended and was no dry run; `running` is true while one is queued or running. " +
    "The schedule and the limits are `settings/docker`.",
  responses: { 200: jsonContent(z.object(DockerUsage.shape).openapi("DockerUsage"), "What Docker holds"), ...errorResponses(503) },
});

export const dockerCleanupRoute = createRoute({
  operationId: "startDockerCleanup",
  method: "post",
  path: "/docker/cleanup",
  tags: TAGS,
  summary: "Start a Docker cleanup",
  description:
    "Starts a `docker_cleanup` job, as `POST /jobs` does: its result (`GET /jobs/{id}`) lists each item removed with its bytes, the bytes freed and what Docker refused. `dryRun` removes nothing and lists what a real run would remove. " +
    "It removes the machine's stopped containers, its repositories' older images (the two newest, every one in use and the one before it stay), the Verify caches of cards that ended, the networks of runs that ended, and the build cache older than a week above `keepBuildCacheGb`. " +
    "With `includeOther`, also dangling images and anonymous volumes no container uses. `Idempotency-Key` is required.",
  request: {
    headers: z.object({ "idempotency-key": z.string().optional().openapi({ description: "1 to 200 characters. Without it: 428 `precondition_required`" }) }),
    ...jsonBody(z.object(DockerCleanupInput.omit({ trigger: true }).shape).strict().openapi("DockerCleanupInput")),
  },
  responses: { 202: jsonContent(JobSchema, "The job"), ...errorResponses(400, 409, 428, 503) },
});
