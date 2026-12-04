// A request that sends is sent once: its key is kept before it goes out, a retry answers what the first one answered, and one whose outcome is not known is never
// sent again by itself (a person decides). The table that keeps the keys is the foundation's; this is what a route needs of it, and one that lasts as long as the process.
import { createHash } from "node:crypto";

import { GitHubError, NoAccountError, RepositoryMovedError } from "@application/shared/github.ts";

export interface SendOnceInput {
  /** The route's own name (`POST /github/prs/{owner}/{name}/{number}/comments`). */
  route: string;
  key: string;
  /** Everything that was sent: the path's values and the whole body. */
  request: unknown;
}

export interface SendOnce {
  run<T>(input: SendOnceInput, send: () => Promise<{ status: number; body: T }>): Promise<{ status: number; body: T }>;
}

/** 409 `idempotency_conflict`: the key came with another request. */
export class ReusedKeyError extends Error {
  constructor() {
    super("this Idempotency-Key was used for another request");
    this.name = "ReusedKeyError";
  }
}

/** 409 `idempotency_pending`: the first request under the key has no recorded answer. */
export class PendingKeyError extends Error {
  constructor() {
    super("the first request with this Idempotency-Key has no recorded answer: it may have been sent, so it is not sent again by itself");
    this.name = "PendingKeyError";
  }
}

/** A refusal, which says nothing was done: the key may be used again. A failure that may have come after the send (a 5xx, the network) keeps it. */
export const refusedBeforeSending = (error: unknown): boolean =>
  error instanceof NoAccountError ||
  error instanceof RepositoryMovedError || (error instanceof GitHubError && error.status !== undefined && error.status >= 400 && error.status < 500) || (error instanceof Error && "refused" in error && error.refused === true);

export const requestHash = (request: unknown): string => createHash("sha256").update(JSON.stringify(request)).digest("hex");

export function memorySendOnce(): SendOnce {
  const rows = new Map<string, { hash: string; answer: { status: number; body: unknown } | null }>();
  return {
    async run<T>({ route, key, request }: SendOnceInput, send: () => Promise<{ status: number; body: T }>) {
      const id = `${route}\n${key}`;
      const hash = requestHash(request);
      const row = rows.get(id);
      if (row) {
        if (row.hash !== hash) throw new ReusedKeyError();
        if (!row.answer) throw new PendingKeyError();
        return row.answer as { status: number; body: T };
      }
      rows.set(id, { hash, answer: null });
      try {
        const answer = await send();
        rows.set(id, { hash, answer });
        return answer;
      } catch (error) {
        if (refusedBeforeSending(error)) rows.delete(id);
        throw error;
      }
    },
  };
}
