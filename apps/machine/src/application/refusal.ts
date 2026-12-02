// A request the machine refuses, with its HTTP status and a stable code (RFC 0015). Routes answer it as `{ error, message, ...extra }`.
import { requireFresh } from "../domain/field-seq.ts";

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

/** The first of `fields` that changed after `ifMatch`, as a `StaleSeqError`: the route adds `current`. */
export function checkFresh(fieldSeq: Record<string, number> | null | undefined, fields: Iterable<string>, ifMatch: number | null | undefined): void {
  requireFresh({ fieldSeq }, [...fields], ifMatch);
}

export const idTaken = (id: string): Refusal => new Refusal(409, "id_taken", `${id} is in use, or was`);
export const notFound = (what: string): Refusal => new Refusal(404, "not_found", `${what} not found`);
