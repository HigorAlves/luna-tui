// `idempotency_keys` (RFC 0014). Two requests racing on one key: the primary key lets one in, and the other
// reads what it holds.
import type { DataSource, EntityManager } from "typeorm";

import { IDEMPOTENCY_DAYS, type IdempotencyStore, type KeyedAnswer, type KeyedRequest, type Reservation } from "../../application/idempotency.ts";

type Queries = Pick<EntityManager, "query">;

async function reserveOn(db: Queries, { route, key, hash }: KeyedRequest): Promise<Reservation> {
  for (;;) {
    // A key past its life is free, whether or not the nightly prune has run.
    await db.query("delete from idempotency_keys where route = $1 and key = $2 and at < now() - make_interval(days => $3)", [route, key, IDEMPOTENCY_DAYS]);
    const taken = (await db.query("insert into idempotency_keys (route, key, request_hash) values ($1, $2, $3) on conflict do nothing returning key", [route, key, hash])) as unknown[];
    if (taken.length > 0) return { state: "mine" };
    const [row] = (await db.query("select request_hash, status, response from idempotency_keys where route = $1 and key = $2", [route, key])) as Array<{ request_hash: string; status: number | null; response: unknown }>;
    // Freed between the two reads: try again.
    if (!row) continue;
    if (row.request_hash !== hash) return { state: "conflict" };
    return row.status === null ? { state: "pending" } : { state: "answered", answer: { status: row.status, body: row.response } };
  }
}

const recordOn = (db: Queries, { route, key }: Pick<KeyedRequest, "route" | "key">, { status, body }: KeyedAnswer) =>
  db.query("update idempotency_keys set status = $3, response = $4::jsonb where route = $1 and key = $2", [route, key, status, body === null || body === undefined ? null : JSON.stringify(body)]);

export class PgIdempotencyStore implements IdempotencyStore {
  constructor(private readonly db: DataSource) {}

  reserve(request: KeyedRequest): Promise<Reservation> {
    return reserveOn(this.db, request);
  }

  async record(request: Pick<KeyedRequest, "route" | "key">, answer: KeyedAnswer): Promise<void> {
    await recordOn(this.db, request, answer);
  }

  async release({ route, key }: Pick<KeyedRequest, "route" | "key">): Promise<void> {
    await this.db.query("delete from idempotency_keys where route = $1 and key = $2 and status is null", [route, key]);
  }

  /** A create that is only rows: the key, the rows and the answer are one transaction, so there is never a pending one. `make` writes through the
   *  manager it is given and answers; if it throws, nothing is kept. A racing call on the same key waits for the first. */
  createOnce(request: KeyedRequest, make: (tx: EntityManager) => Promise<KeyedAnswer>): Promise<{ replayed: boolean; answer: KeyedAnswer } | { refused: "conflict" | "pending" }> {
    return this.db.transaction(async (tx) => {
      const held = await reserveOn(tx, request);
      if (held.state === "answered") return { replayed: true, answer: held.answer };
      if (held.state !== "mine") return { refused: held.state };
      const answer = await make(tx);
      await recordOn(tx, request, answer);
      return { replayed: false, answer };
    });
  }

  async prune(days: number = IDEMPOTENCY_DAYS): Promise<number> {
    const [, count] = (await this.db.query("delete from idempotency_keys where at < now() - make_interval(days => $1) returning key", [days])) as [unknown[], number];
    return count;
  }
}
