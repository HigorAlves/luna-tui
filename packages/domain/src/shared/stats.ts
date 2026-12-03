// Median and 90th percentile of a list, for the metrics the machine reports.
import type { Stats } from "@hardness/contracts";

/** Linear interpolation between ranks, like Postgres `percentile_cont`. Null when empty. */
export function percentile(values: number[], p: number): number | null {
  if (values.length === 0) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const rank = (sorted.length - 1) * p;
  const low = Math.floor(rank);
  const high = Math.ceil(rank);
  return sorted[low]! + (sorted[high]! - sorted[low]!) * (rank - low);
}

export const stats = (values: number[]): Stats => ({ median: percentile(values, 0.5), p90: percentile(values, 0.9) });
