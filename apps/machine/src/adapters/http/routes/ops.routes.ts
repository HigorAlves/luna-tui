// The floor and the jobs.
import type { Context } from "hono";

import { type FloorDeps, floorOf } from "../../../application/floor.ts";
import { IdempotencyPendingError, JobKeyConflictError, JobRefused, type Jobs, NoJobError, NoJobKindError } from "../../../application/jobs.ts";
import { createOpenApiRouter } from "../openapi/router.ts";
import { BadRequest, IDEMPOTENCY_KEY_MAX, fail } from "./kit.ts";
import { floorRoute, jobRoute, listJobsRoute, startJobRoute, stopJobRoute } from "./ops.openapi.ts";

export function opsRoutes({ floor, jobs }: { floor: FloorDeps; jobs: Jobs }) {
  const app = createOpenApiRouter();
  app.openapi(floorRoute, async (c) => {
    const found = await floorOf(floor, c.req.valid("query").repo ?? null);
    return found ? c.json(found, 200) : fail(c, 404, "unknown_repo", "the machine does not know that repository");
  });
  app.openapi(startJobRoute, async (c) => {
    const key = c.req.header("idempotency-key");
    if (key === undefined || key === "") return fail(c, 428, "precondition_required", "send an Idempotency-Key");
    if (key.length > IDEMPOTENCY_KEY_MAX) throw new BadRequest(`Idempotency-Key must be 1 to ${IDEMPOTENCY_KEY_MAX} characters`);
    return c.json(await jobs.start(c.req.valid("json"), key), 202);
  });
  app.openapi(listJobsRoute, async (c) => c.json({ jobs: await jobs.list() }, 200));
  app.openapi(jobRoute, async (c) => c.json(await jobs.get(c.req.valid("param").id), 200));
  app.openapi(stopJobRoute, async (c) => c.json(await jobs.stop(c.req.valid("param").id), 202));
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
