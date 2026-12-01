// What the new routes require of a request (RFC 0015): `If-Match`, an `Idempotency-Key`; and how a refusal is answered.
import type { OpenAPIHono } from "@hono/zod-openapi";
import { z } from "@hono/zod-openapi";
import type { Context } from "hono";

import { Refusal, StaleSeqError } from "../../../application/refusal.ts";
import { LocalSessionError } from "../../../domain/transition.ts";
import { BadRequest, IDEMPOTENCY_KEY_MAX, body } from "./kit.ts";

/** `If-Match`: the `seq` (or `rev`) the edit was made on, a bare decimal. Null when it is not sent. */
export function ifMatch(c: Context): number | null {
  const given = c.req.header("if-match")?.trim();
  if (given === undefined || given === "") return null;
  if (!/^\d{1,15}$/.test(given)) throw new BadRequest("If-Match must be the number the edit was made on, with no quotes");
  return Number(given);
}

export function requireIfMatch(c: Context): number {
  const given = ifMatch(c);
  if (given === null) throw new Refusal(428, "precondition_required", "send the number the edit was made on as If-Match");
  return given;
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

/** Answers a refusal of this router's routes; any other error goes on to the app's own handler. */
export function answerRefusals(app: OpenAPIHono): void {
  app.onError((error, c) => {
    if (error instanceof Refusal) return c.json({ error: error.code, message: error.message, ...error.extra }, error.status);
    if (error instanceof LocalSessionError) return c.json({ error: error.code, message: error.message }, 409);
    throw error;
  });
}

/** A conflict carries the item as the server has it now. */
export async function withCurrent<T>(work: () => Promise<T>, current: () => Promise<unknown>): Promise<T> {
  try {
    return await work();
  } catch (error) {
    if (error instanceof StaleSeqError) throw new Refusal(409, error.code, error.message, { current: await current() });
    throw error;
  }
}
