// UTC calendar days, for the per-day series.
const DAY_MS = 86_400_000;

/** `YYYY-MM-DD` of the UTC day. */
export const dayOf = (at: Date): string => at.toISOString().slice(0, 10);

/** Every UTC day from `since`'s to `until`'s, as `YYYY-MM-DD`. */
export function daysBetween(since: Date, until: Date): string[] {
  const days: string[] = [];
  for (let t = Date.parse(`${dayOf(since)}T00:00:00Z`); t <= until.getTime(); t += DAY_MS) days.push(dayOf(new Date(t)));
  return days;
}
