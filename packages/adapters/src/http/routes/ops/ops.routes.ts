// The floor and the jobs.
import type { DockerUsage } from "@hardness/contracts";
import type { Context } from "hono";

import { type FloorDeps, floorOf } from "@hardness/application/ops";
import { IdempotencyPendingError, JobKeyConflictError, JobRefused, type Jobs, NoJobError, NoJobKindError } from "@hardness/application/ops";
import { createOpenApiRouter } from "../../openapi/router.ts";
import { BadRequest, IDEMPOTENCY_KEY_MAX, fail } from "../kit.ts";
import { floorRoute, jobRoute, listJobsRoute, startJobRoute, stopJobRoute } from "./ops.openapi.ts";
import { dockerCleanupRoute, dockerUsageRoute } from "./docker.openapi.ts";

/** The idempotency key of a POST that starts a job; null when there is none. */
function jobKey(c: Context): string | null {
  const key = c.req.header("idempotency-key");
  if (key === undefined || key === "") return null;
  if (key.length > IDEMPOTENCY_KEY_MAX) throw new BadRequest(`Idempotency-Key must be 1 to ${IDEMPOTENCY_KEY_MAX} characters`);
  return key;
}

export function opsRoutes({ floor, jobs, docker }: { floor: FloorDeps; jobs: Jobs; docker?: { usage(): Promise<DockerUsage> } }) {
  const app = createOpenApiRouter();
  app.openapi(floorRoute, async (c) => {
    const found = await floorOf(floor, c.req.valid("query").repo ?? null);
    return found ? c.json(found, 200) : fail(c, 404, "unknown_repo", "the machine does not know that repository");
  });
  app.openapi(startJobRoute, async (c) => {
    const key = jobKey(c);
    if (key === null) return fail(c, 428, "precondition_required", "send an Idempotency-Key");
    return c.json(await jobs.start(c.req.valid("json"), key), 202);
  });
  app.openapi(listJobsRoute, async (c) => c.json({ jobs: await jobs.list() }, 200));
  app.openapi(jobRoute, async (c) => c.json(await jobs.get(c.req.valid("param").id), 200));
  app.openapi(stopJobRoute, async (c) => c.json(await jobs.stop(c.req.valid("param").id), 202));
  app.openapi(dockerUsageRoute, async (c) => (docker ? c.json(await docker.usage(), 200) : fail(c, 503, "docker_off", "this machine reads no Docker usage")));
  app.openapi(dockerCleanupRoute, async (c) => {
    const key = jobKey(c);
    if (key === null) return fail(c, 428, "precondition_required", "send an Idempotency-Key");
    return c.json(await jobs.start({ kind: "docker_cleanup", input: { dryRun: c.req.valid("json").dryRun, trigger: "person" } }, key), 202);
  });
  return app;
}

/** The area's own errors. */
export function opsErrors(error: Error, c: Context): Response | null {
  if (error instanceof NoJobError) return fail(c, 404, "not_found", error.message);
  if (error instanceof NoJobKindError) return fail(c, 503, "job_off", error.message);
  if (error instanceof JobKeyConflictError) return fail(c, 409, "idempotency_conflict", error.message);
  if (error instanceof IdempotencyPendingError) return fail(c, 409, "idempotency_pending", error.message);
  if (error instanceof JobRefused) return error.code === "unknown_repo" ? fail(c, 404, error.code, error.message) : fail(c, 400, error.code, error.message);
  return null;
}
