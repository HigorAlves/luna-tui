// Factory metrics: how the pipeline is doing over a window. The query itself lives in
// ../persistence/metrics-query.ts; this file is the pure, DB-free helpers the HTTP layer and
// the query both use, plus parsing the `since` the API receives.

const DAY_MS = 86_400_000;

export class InvalidSince extends Error {
  constructor(value: string) {
    super(`since must be like 7d, 30d or an ISO timestamp, got "${value}"`);
    this.name = "InvalidSince";
  }
}

/** `7d`, `30d` (any whole number of days) or an ISO timestamp. */
export function parseSince(value: string | undefined, now: Date = new Date()): Date {
  const raw = value ?? "7d";
  const days = /^(\d+)d$/.exec(raw);
  if (days) return new Date(now.getTime() - Number(days[1]) * DAY_MS);
  const at = /^\d{4}-\d{2}-\d{2}/.test(raw) ? new Date(raw) : new Date(Number.NaN);
  if (Number.isNaN(at.getTime())) throw new InvalidSince(raw);
  return at;
}

export { percentile, stats } from "@hardness/domain/shared";
export const ratio = (part: number, whole: number): number | null => (whole === 0 ? null : part / whole);
