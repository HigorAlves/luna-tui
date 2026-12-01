// What the new routes require of a request (RFC 0015): `If-Match`, an `Idempotency-Key`; and how a refusal is answered.
import type { OpenAPIHono } from "@hono/zod-openapi";
import { z } from "@hono/zod-openapi";
import type { Context } from "hono";

import { Refusal } from "../../../application/refusal.ts";
import { LocalSessionError } from "../../../domain/transition.ts";
import { ifMatch } from "../if-match.ts";
import { HttpProblem, problemOf } from "../problem.ts";
import { BadRequest, IDEMPOTENCY_KEY_MAX, body } from "./kit.ts";

export function requireIfMatch(c: Context): number {
  return ifMatch(c, { required: true })!;
}

/** The key, and everything that was sent with it. */
export async function requireKey(c: Context): Promise<{ key: string; sent: unknown }> {
  const key = c.req.header("idempotency-key");
  if (key === undefined || key === "") throw new Refusal(428, "precondition_required", "send an Idempotency-Key");
  if (key.length > IDEMPOTENCY_KEY_MAX) throw new BadRequest(`Idempotency-Key must be 1 to ${IDEMPOTENCY_KEY_MAX} characters`);
  return { key, sent: await body(c, z.unknown()) };
}

export const IfMatchHeader = z.object({ "if-match": z.string().optional().openapi({ description: "The `seq` the edit was made on, a bare decimal. Without it: 428 `precondition_required`", example: "4182" }) });
export const RevHeader = z.object({ "if-match": z.string().optional().openapi({ description: "The `rev` the edit was made on, a bare decimal. Without it: 428 `precondition_required`", example: "3" }) });
export const KeyHeader = z.object({ "idempotency-key": z.string().optional().openapi({ description: "1 to 200 characters. Without it: 428 `precondition_required`" }) });

/** The answer of a refusal; null for any other error. */
export function refusalAnswer(error: Error, c: Context): Response | null {
  if (error instanceof Refusal) return c.json({ error: error.code, message: error.message, ...error.extra }, error.status);
  if (error instanceof LocalSessionError) return c.json({ error: error.code, message: error.message }, 409);
  return error instanceof HttpProblem ? problemOf(c, error) : null;
}

/** Answers a refusal of this router's routes; any other error goes on to the app's own handler. */
export function answerRefusals(app: OpenAPIHono): void {
  app.onError((error, c) => {
    const answer = refusalAnswer(error, c);
    if (answer) return answer;
    throw error;
  });
}
