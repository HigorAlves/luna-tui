// How long a repository's checks may run: what the repository says they take, what they took before, and one ceiling for a hung run.
// A fixed budget cut healthy suites (gatherapi's pytest takes 31 minutes in CI), so each check gets the time it needs, and a hang is caught
// by silence (the process adapter's idle watchdog), not by the clock. Pure.

const MINUTE = 60_000;
/** The least time any check gets. */
export const CHECK_FLOOR_MS = 5 * MINUTE;
/** How many successful runs of a check are remembered. */
export const REMEMBERED_RUNS = 5;

/** One check's budget: the larger of its declared minutes plus half again, and twice the slowest of its last successful runs; never under the floor. */
export function checkBudgetMs(input: { declaredMinutes?: number | null; recentMs?: readonly number[] }): number {
  const declared = typeof input.declaredMinutes === "number" && input.declaredMinutes > 0 ? Math.round(input.declaredMinutes * 1.5) * MINUTE : 0;
  const slowest = Math.max(0, ...(input.recentMs ?? []).filter((ms) => Number.isFinite(ms) && ms > 0));
  return Math.max(CHECK_FLOOR_MS, declared, 2 * slowest);
}

/** All checks of a run: the sum of their budgets, at least the size rule's floor, held to the ceiling. `capped` says the ceiling decides. */
export function checksBudget(input: { perCheckMs: readonly number[]; sizeFloorMs: number; ceilingMs: number }): { budgetMs: number; capped: boolean } {
  const wanted = Math.max(input.sizeFloorMs, input.perCheckMs.reduce((sum, ms) => sum + ms, 0));
  return wanted > input.ceilingMs ? { budgetMs: input.ceilingMs, capped: true } : { budgetMs: wanted, capped: false };
}

/** Check name to its last successful run times, in milliseconds, oldest first. */
export type DurationBook = Readonly<Record<string, readonly number[]>>;

/** The book with one more successful run of `check`, keeping the last REMEMBERED_RUNS. */
export function rememberDuration(book: DurationBook, check: string, ms: number): Record<string, number[]> {
  const runs = [...(book[check] ?? []), ms].slice(-REMEMBERED_RUNS);
  return { ...Object.fromEntries(Object.entries(book).map(([k, v]) => [k, [...v]])), [check]: runs };
}
