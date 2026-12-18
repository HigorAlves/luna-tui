// Build's budget for one card, read from what the machine already records: the implementing runs (their minutes) and the rows of the stream
// (each red or green the ledger reported, each failed regression sweep, the tokens a finished run reports). Tokens come from the runtime's own
// count on the finish row, never from a model's text; a runtime that cannot count leaves them out and the budget says they are not counted. Pure.
import type { FactoryConfig } from "@hardness/contracts";

/** The part of `build` that limits a run; the writers' settings (RFC 0014) are not limits. */
export type BuildLimits = Omit<FactoryConfig["build"], "no_progress_minutes" | "writers" | "parallel_min_steps"> & Partial<Pick<FactoryConfig["build"], "no_progress_minutes" | "writers" | "parallel_min_steps">>;

export interface BuildBudget {
  /** Each red or green the ledger reported after the tests commit, and each failed regression sweep. */
  iterations: number;
  /** Input plus output of every implementing run that reported them; null when none did. */
  tokens: number | null;
  tokensCounted: boolean;
  /** The implementing runs' wall-clock minutes, a running one counted up to `now`. */
  minutes: number;
  minutesLeft: number;
  /** Reds at the end of the ledger's story with no green or commit since. */
  consecutiveReds: number;
  limits: BuildLimits;
  /** Which limit is spent, or null. */
  spent: "iterations" | "tokens" | "minutes" | null;
}

interface RunFacts {
  /** The stage run's id: the events logged under it are the run's own. Absent, the run is read by its wall clock. */
  id?: string;
  stage: string;
  startedAt: Date;
  endedAt: Date | null;
}

/** A gap between two of a run's events longer than this is the host asleep or the run parked, not work: it is not counted. The machine logs a
 *  `build.alive` row every `ALIVE_EVERY_MS` while a Build container runs, well inside this. */
export const IDLE_GAP_MINUTES = 5;
/** How often the machine logs a `build.alive` row for a running Build container. */
export const ALIVE_EVERY_MS = 60_000;
/** A run with no events to go by is counted by its wall clock, up to this many minutes: no run is believed to have worked longer than that. */
export const WALL_CLOCK_CAP_MINUTES = 240;

/** A clock for the minutes a step has worked: monotonic, so it does not run while the host sleeps (`Date.now()` does, and a step's deadline counted the sleep). Milliseconds. */
export const workingNow = (): number => performance.now();

type BudgetEvent = { kind: string; payload: Record<string, unknown>; at?: Date; stageRunId?: string | null };

/** The minutes a run worked: its events (and its start and end) in time order, each gap counted when it is no longer than `IDLE_GAP_MINUTES`.
 *  A run with no events of its own to go by is counted by its wall clock, capped at `WALL_CLOCK_CAP_MINUTES`. */
export function workingMinutes(run: RunFacts, events: readonly BudgetEvent[], now: Date = new Date()): number {
  const end = (run.endedAt ?? now).getTime();
  // `stage.started` is the run's own first row: a run with nothing else logged has no events to go by.
  const own = run.id === undefined ? [] : events.filter((e) => e.stageRunId === run.id && e.at !== undefined && e.kind !== "stage.started");
  if (own.length === 0) return Math.min(WALL_CLOCK_CAP_MINUTES, Math.max(0, (end - run.startedAt.getTime()) / 60_000));
  const times = [run.startedAt.getTime(), ...own.map((e) => (e.at as Date).getTime()), end].sort((a, b) => a - b);
  const idle = IDLE_GAP_MINUTES * 60_000;
  let worked = 0;
  for (let i = 1; i < times.length; i++) {
    const gap = times[i]! - times[i - 1]!;
    if (gap <= idle) worked += gap;
  }
  return worked / 60_000;
}

const objectOf = (value: unknown): Record<string, unknown> | undefined => (value && typeof value === "object" ? (value as Record<string, unknown>) : undefined);
const round1 =(n: number): number => Math.round(n * 10) / 10;

/** Build's budget per slice of the approved plan: every slice is at least a red and a green, so a fixed cap cannot hold a big plan (DISC-53's
 *  13 slices against 15 iterations). The budget is the repo's limits or this many per slice, whichever is more: it never lowers a limit. */
export const PER_SLICE = { iterations: 3, minutes: 20, tokens: 400_000 } as const;

export function scaledBuildLimits(limits: BuildLimits, slices: number): BuildLimits {
  const n = Number.isFinite(slices) && slices > 0 ? Math.floor(slices) : 0;
  return {
    ...limits,
    max_iterations: Math.max(limits.max_iterations, n * PER_SLICE.iterations),
    max_minutes: Math.max(limits.max_minutes, n * PER_SLICE.minutes),
    max_tokens: Math.max(limits.max_tokens, n * PER_SLICE.tokens),
  };
}

export function buildBudget(runs: readonly RunFacts[], events: readonly BudgetEvent[], limits: BuildLimits, now: Date = new Date()): BuildBudget {
  const mine = runs.filter((r) => r.stage === "implementing");
  const minutes = round1(mine.reduce((sum, r) => sum + workingMinutes(r, events, now), 0));
  let ledgerIterations = 0;
  let machineIterations = 0;
  let consecutiveReds = 0;
  let tokens: number | null = null;
  let lastCommit: string | null = null;
  let verifyFailedSince = false;
  for (const { kind, payload } of events) {
    // The ui-designer's rows (stamped by the machine at ingest) are the design budget's, never Build's (RFC 0013, risk 5).
    if (payload.by === "ui-designer") continue;
    if (kind === "stage.slice.red") {
      ledgerIterations += 1;
      consecutiveReds += 1;
    } else if (kind === "stage.slice.green") {
      ledgerIterations += 1;
      consecutiveReds = 0;
    } else if (kind === "stage.slice.committed") {
      consecutiveReds = 0;
    } else if (kind === "build.sweep_failed" || kind === "build.gate_failed") {
      // A fix round after a gate is an implementer run, as a failed sweep is.
      ledgerIterations += 1;
      machineIterations += 1;
    } else if (kind === "stage.finished" && payload.stage === "verifying") {
      if (payload.outcome === "fail") verifyFailedSince = true;
    } else if (kind === "stage.finished" && payload.stage === "implementing") {
      // A run entered from a verify failure that passed on the commit the last run ended on changed nothing (Verify blamed the environment, say):
      // it is no iteration. Only that case is skipped, so a stuck agent that never commits still spends the card, and Verify's own loop cap bounds the bounces.
      const commit = objectOf(objectOf(payload.detail)?.env)?.commit;
      const noop = verifyFailedSince && payload.outcome === "pass" && typeof commit === "string" && commit === lastCommit;
      if (!noop) machineIterations += 1;
      lastCommit = typeof commit === "string" ? commit : null;
      verifyFailedSince = false;
      const t = payload.tokens as { input?: unknown; output?: unknown } | undefined;
      // Only non-negative whole numbers count: a row with anything else (a negative, a fraction) is ignored, never allowed to lower what was spent.
      if (t && Number.isInteger(t.input) && Number.isInteger(t.output) && (t.input as number) >= 0 && (t.output as number) >= 0) tokens = (tokens ?? 0) + (t.input as number) + (t.output as number);
    }
  }
  // The ledger is a file the agent writes: the machine's own rows (each implementing run, each failed sweep) count too, and the larger count stands.
  const iterations = Math.max(ledgerIterations, machineIterations);
  const minutesLeft = Math.max(0, round1(limits.max_minutes - minutes));
  const spent = iterations > limits.max_iterations ? "iterations" : tokens !== null && tokens > limits.max_tokens ? "tokens" : minutes > limits.max_minutes ? "minutes" : null;
  return { iterations, tokens, tokensCounted: tokens !== null, minutes, minutesLeft, consecutiveReds, limits, spent };
}

/** How long to wait for a provider's rate limit: until its reset (epoch seconds), clamped to `build.backoff_minutes` [low, high]; the low bound without one. */
export function rateLimitWaitMs(resetsAtSeconds: number | null, limits: BuildLimits, now: number = Date.now()): number {
  const [low, high] = limits.backoff_minutes;
  const wanted = resetsAtSeconds === null ? 0 : resetsAtSeconds * 1000 - now;
  return Math.min(high * 60_000, Math.max(low * 60_000, wanted));
}

/** The rows Build's budget counts: all of them, or only those after the last `build.budget_reset` (the stronger model's one run starts a fresh budget, counted from its own start). */
export function budgetRowsOf<R extends { startedAt: Date }, E extends { kind: string; at: Date }>(runs: readonly R[], events: readonly E[]): { runs: R[]; events: E[] } {
  const at = events.findLastIndex((e) => e.kind === "build.budget_reset");
  if (at < 0) return { runs: [...runs], events: [...events] };
  const since = events[at]!.at;
  return { runs: runs.filter((r) => r.startedAt >= since), events: events.slice(at + 1) };
}
