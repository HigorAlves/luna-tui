// A request the machine refuses, with its HTTP status and a stable code (RFC 0015). Routes answer it as `{ error, message, ...extra }`.

export class Refusal extends Error {
  constructor(
    readonly status: 400 | 404 | 409 | 428,
    readonly code: string,
    message: string,
    readonly extra: Record<string, unknown> = {},
  ) {
    super(message);
    this.name = "Refusal";
  }
}

/** A field the edit names changed after the `seq` it was made on. The route adds `current`. */
export class StaleSeqError extends Refusal {
  constructor(readonly field: string, readonly ifMatch: number) {
    super(409, "stale_seq", `${field} changed after ${ifMatch}`);
    this.name = "StaleSeqError";
  }
}

/** The first of `fields` that changed after `ifMatch`, as a refusal. */
export function checkFresh(fieldSeq: Record<string, number> | null | undefined, fields: Iterable<string>, ifMatch: number | null | undefined): void {
  if (ifMatch === null || ifMatch === undefined) return;
  for (const field of fields) if (Number(fieldSeq?.[field] ?? 0) > ifMatch) throw new StaleSeqError(field, ifMatch);
}

export const idTaken = (id: string): Refusal => new Refusal(409, "id_taken", `${id} is in use, or was`);
export const notFound = (what: string): Refusal => new Refusal(404, "not_found", `${what} not found`);
