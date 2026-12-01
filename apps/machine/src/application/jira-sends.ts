// What a Jira route that creates or sends asks of the idempotency table (RFC 0014): the same key and body answers what the first
// request answered, and a send whose outcome nobody recorded is never made a second time by itself. The table is Postgres'
// (`idempotency_keys`); `memorySends` keeps the same rules in this process, for tests and until it is wired.
import { createHash } from "node:crypto";

export interface SendRequest {
  key: string;
  /** The route's template: a key is unique within it. */
  route: string;
  /** Every field sent, the path's included. */
  body: unknown;
}

export interface Sends {
  /** Runs `send` once per key. `refused` says of its error whether nothing was sent: then the key is free again; any other error leaves the outcome unknown. */
  run<T>(request: SendRequest, send: () => Promise<{ status: number; response: T }>, refused: (error: unknown) => boolean): Promise<{ status: number; response: T }>;
}

/** The key came with another body: 409 `idempotency_conflict`. */
export class SendConflictError extends Error {
  constructor() {
    super("this Idempotency-Key came with another request");
    this.name = "SendConflictError";
  }
}

/** The first request with this key has no recorded answer: 409 `idempotency_pending`. A person decides. */
export class SendPendingError extends Error {
  constructor() {
    super("the first request with this Idempotency-Key has no recorded answer: it may have been sent");
    this.name = "SendPendingError";
  }
}

const sorted = (value: unknown): unknown =>
  Array.isArray(value) ? value.map(sorted) : value && typeof value === "object" ? Object.fromEntries(Object.entries(value).sort(([a], [b]) => (a < b ? -1 : 1)).map(([k, v]) => [k, sorted(v)])) : value;

/** The hash of a request, its keys in any order. */
export const sendHash = (body: unknown): string => createHash("sha256").update(JSON.stringify(sorted(body)) ?? "null").digest("hex");

export function memorySends(): Sends {
  const rows = new Map<string, { hash: string; answer: { status: number; response: unknown } | null }>();
  return {
    async run<T>(request: SendRequest, send: () => Promise<{ status: number; response: T }>, refused: (error: unknown) => boolean) {
      const id = JSON.stringify([request.route, request.key]);
      const hash = sendHash(request.body);
      const row = rows.get(id);
      if (row) {
        if (row.hash !== hash) throw new SendConflictError();
        if (!row.answer) throw new SendPendingError();
        return row.answer as { status: number; response: T };
      }
      rows.set(id, { hash, answer: null });
      try {
        const answer = await send();
        rows.set(id, { hash, answer });
        return answer;
      } catch (error) {
        if (refused(error)) rows.delete(id);
        throw error;
      }
    },
  };
}
