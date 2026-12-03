// `If-Match` per field (RFC 0015): a row keeps the sequence number each of its columns last changed at
// (`field_seq`, filled by the triggers), and an edit is refused only when a field it names changed after
// the number it was made on. Pure.

/** A field the edit names changed after the number the edit was made on (409 `stale_seq`). */
export class StaleSeqError extends Error {
  constructor(
    readonly field: string,
    readonly seq: number,
  ) {
    super(`${field} changed after ${seq}`);
    this.name = "StaleSeqError";
  }
}

const column = (field: string): string => field.replace(/[A-Z]/g, (c) => `_${c.toLowerCase()}`);

/** The first of `fields` (as the API names them) that changed after `seq`; null when none did. */
export function staleField(row: { fieldSeq?: Record<string, number> | null }, fields: readonly string[], seq: number): string | null {
  const at = new Map(Object.entries(row.fieldSeq ?? {}));
  return fields.find((field) => Number(at.get(column(field)) ?? at.get(field) ?? 0) > seq) ?? null;
}

/** Throws `StaleSeqError` for the first stale field. Called with the row locked, in the transaction that writes. A null `seq` (no `If-Match`) asks for nothing. */
export function requireFresh(row: { fieldSeq?: Record<string, number> | null }, fields: readonly string[], seq: number | null | undefined): void {
  if (seq === null || seq === undefined) return;
  const field = staleField(row, fields, seq);
  if (field !== null) throw new StaleSeqError(field, seq);
}
