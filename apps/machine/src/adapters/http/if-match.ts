// `If-Match` on an edit (RFC 0014): the sequence number it was made on, as a bare decimal, and the 409 a
// stale one gets, with the item as the server has it now.
import type { Context } from "hono";

import { StaleSeqError } from "../../domain/field-seq.ts";
import { HttpProblem } from "./problem.ts";
import { BadRequest } from "./routes/kit.ts";

/** The number in `If-Match`; null without the header, or 428 `precondition_required` where it is required. */
export function ifMatch(c: Context, options: { required?: boolean } = {}): number | null {
  const value = c.req.header("if-match");
  if (value === undefined) {
    if (options.required) throw new HttpProblem(428, "precondition_required", "If-Match is required: the seq the edit was made on");
    return null;
  }
  const seq = Number(value);
  if (!/^\d+$/.test(value) || !Number.isSafeInteger(seq)) throw new BadRequest(`If-Match must be a sequence number with no quotes, got "${value.slice(0, 40)}"`);
  return seq;
}

/** Runs an edit; a stale one is 409 `stale_seq` with `current`, read after the refusal. */
export async function withCurrent<T>(current: () => Promise<unknown>, edit: () => Promise<T>): Promise<T> {
  try {
    return await edit();
  } catch (error) {
    if (!(error instanceof StaleSeqError)) throw error;
    throw new HttpProblem(409, "stale_seq", error.message, { current: await current() });
  }
}
