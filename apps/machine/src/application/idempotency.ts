// `Idempotency-Key` for every POST that creates or sends (RFC 0015): a key is taken before anything is
// done, with a hash of the whole request, and the answer is recorded under it. A retry gets that answer;
// another request under the key is a conflict; and one whose answer was never recorded is pending, so a
// send that may have gone out is never made a second time by itself.
import { createHash } from "node:crypto";

import { canonicalJson } from "../domain/canonical-json.ts";

/** A key lives this long; then it is free again. */
export const IDEMPOTENCY_DAYS = 30;

export interface KeyedRequest {
  /** The route's template (`POST /tasks/{id}/comments`): a key is unique within it. */
  route: string;
  key: string;
  hash: string;
}

export interface KeyedAnswer {
  status: number;
  /** The JSON body; null for an answer with none. */
  body: unknown;
}

export type Reservation = { state: "mine" } | { state: "answered"; answer: KeyedAnswer } | { state: "pending" } | { state: "conflict" };

export interface IdempotencyStore {
  /** Takes the key for this request, or says what it holds. */
  reserve(request: KeyedRequest): Promise<Reservation>;
  record(request: Pick<KeyedRequest, "route" | "key">, answer: KeyedAnswer): Promise<void>;
  /** Frees a key whose request did nothing. */
  release(request: Pick<KeyedRequest, "route" | "key">): Promise<void>;
  /** Removes the keys older than `days`; how many went. */
  prune(days?: number): Promise<number>;
}

/** The request's hash: its method, its path, its query and every field of its body, whatever their order. */
export function requestHash(request: { method: string; path: string; query?: Record<string, string[]>; body: unknown }): string {
  return createHash("sha256").update(canonicalJson([request.method.toUpperCase(), request.path, request.query ?? {}, request.body ?? null])).digest("hex");
}

/** Whether an answer says for certain that nothing was done, so the key is free for a corrected or later try. Anything else that is
 *  not a success (a 500, a gateway's 502, a client that left) may have been sent: its key stays pending, and a person decides. */
export function didNothing(status: number): boolean {
  return status === 503 || (status >= 400 && status < 500 && status !== 408 && status !== 499);
}
