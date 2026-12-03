// `Idempotency-Key` as the middleware of any POST that creates or sends (packages/application/src/ops/idempotency.ts). Give it
// to `createRoute({ middleware: … })` or before a handler; `POST /tasks` keeps its own rules.
import type { MiddlewareHandler } from "hono";
import { z } from "@hono/zod-openapi";

import { type IdempotencyStore, didNothing, requestHash } from "@hardness/application/ops";
import { HttpProblem } from "./problem.ts";
import { BadRequest, IDEMPOTENCY_KEY_MAX } from "./routes/kit.ts";

/** The header in a route's document. Optional there even where it is required: a missing one is 428, not the schema's 400. */
export const IdempotencyKeyHeader = z.object({
  "idempotency-key": z.string().optional().openapi({ description: "1 to 200 characters. The same key and request is answered what the first one was; another request under it is 409 `idempotency_conflict`; one whose answer was never recorded is 409 `idempotency_pending`" }),
});

export interface IdempotentOptions {
  /** A request with no key is 428 `precondition_required`. */
  required?: boolean;
  /** Whether the route reaches a service (the default): its unknown outcomes stay pending. False for one that only writes rows, whose failure left nothing. */
  sends?: boolean;
}

/** `route` is the template a key is unique within, as `POST /tasks/{id}/comments`. */
export function idempotent(store: IdempotencyStore, route: string, { required = false, sends = true }: IdempotentOptions = {}): MiddlewareHandler {
  return async (c, next) => {
    const key = c.req.header("idempotency-key");
    if (key === undefined) {
      if (required) throw new HttpProblem(428, "precondition_required", "Idempotency-Key is required");
      return next();
    }
    if (key.length === 0 || key.length > IDEMPOTENCY_KEY_MAX) throw new BadRequest(`Idempotency-Key must be 1 to ${IDEMPOTENCY_KEY_MAX} characters`);
    const text = await c.req.text();
    let body: unknown = null;
    if (text !== "") {
      try {
        body = JSON.parse(text);
      } catch {
        // Not JSON: the route's own validator says so, and nothing was asked yet.
        return next();
      }
    }
    const request = { route, key, hash: requestHash({ method: c.req.method, path: c.req.path, query: c.req.queries(), body }) };
    const held = await store.reserve(request);
    if (held.state === "conflict") throw new HttpProblem(409, "idempotency_conflict", `Idempotency-Key "${key}" came with another request`);
    if (held.state === "pending") throw new HttpProblem(409, "idempotency_pending", `the first request with Idempotency-Key "${key}" has no recorded answer: it may have been done, so it is not done again`);
    if (held.state === "answered") {
      c.header("Idempotency-Replayed", "true");
      const { status, body: said } = held.answer;
      return said === null ? c.body(null, status as 204) : c.json(said as object, status as 200);
    }
    await next();
    const { status } = c.res;
    try {
      if (status >= 200 && status < 300) {
        const answered = await c.res.clone().text();
        await store.record(request, { status, body: answered === "" ? null : JSON.parse(answered) });
      } else if (!sends || didNothing(status)) await store.release(request);
    } catch (error) {
      // The key stays pending: the caller has its answer, and a retry is told to ask.
      console.error(`could not record the answer of ${route}`, error);
    }
  };
}
