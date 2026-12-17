// What the retro states as fact: sums, counts and a set difference over data the machine holds. The model never computes them.

const MISSES_MAX = 50;
const path = (p: string): string => p.replace(/^(\.\/)+/, "");

/** Actual lines over estimated lines, over the slices that have both numbers; null when there is no estimate to divide by. */
export function estLocBias(slices: ReadonlyArray<{ estLoc?: number | null | undefined; actualLoc?: number | null | undefined }>): number | null {
  let est = 0;
  let actual = 0;
  for (const s of slices) {
    if (typeof s.estLoc !== "number" || typeof s.actualLoc !== "number") continue;
    est += s.estLoc;
    actual += s.actualLoc;
  }
  return est > 0 ? Math.round((actual / est) * 100) / 100 : null;
}

export interface CountedRow {
  dimension: "iterations" | "escalations";
  predicted: string;
  actual: string;
  note: string;
}

/** The recalibration rows that are counts: the machine predicts no retry and no escalation, so any is a difference. */
export function countedRecalibration(actual: { retries: { verify: number; e2e: number; ci: number; total: number }; escalations: number }): CountedRow[] {
  const { retries, escalations } = actual;
  return [
    ...(retries.total > 0 ? [{ dimension: "iterations" as const, predicted: "0", actual: String(retries.total), note: `verify ${retries.verify}, e2e ${retries.e2e}, ci ${retries.ci}` }] : []),
    ...(escalations > 0 ? [{ dimension: "escalations" as const, predicted: "0", actual: String(escalations), note: "" }] : []),
  ];
}

/** The changed files that no touchpoint of the plan names, once each, in the order of the change. */
export function planMisses(changed: readonly string[], touchpoints: readonly string[]): string[] {
  const planned = new Set(touchpoints.map(path));
  return [...new Set(changed.map(path))].filter((p) => !planned.has(p)).slice(0, MISSES_MAX);
}
