// apps/machine/src/bootstrap/telemetry.ts
// Which Telemetry the machine runs with: the no-op without a Laminar key, the Laminar adapter
// with one. Exported to the evals runner as `@hardness/machine/telemetry`, so `pnpm eval` reports
// to the same local Laminar the machine does, from the same variables.
import { homedir } from "node:os";

import { type TracesConfig, tracesConfig } from "../config.ts";
import { COLLECTOR_HINT, type CollectorProbe, probeCollector } from "./collector.ts";
import { type LaminarSdk, createLaminarTelemetry } from "../../../../packages/adapters/src/laminar/index.ts";
import { type Telemetry, type TracingStatus, noTelemetry, tracingOf, watchTelemetry } from "../../../../packages/application/src/agents/telemetry.ts";

export type { Telemetry, RunSpan, RunStart, RunEnd, Evaluation, EvaluationCase, Datapoint, QueueItem } from "../../../../packages/application/src/agents/telemetry.ts";
export type { TracesConfig } from "../config.ts";

export interface BuildTelemetryDeps {
  /** Loads the SDK; tests pass a fake or a failure. */
  load?: () => Promise<LaminarSdk>;
  warn?: (line: string) => void;
  /** Whether the collector answers; absent means no probe. Tests pass a fake, the machine and the evals runner pass `probeCollector`. */
  reachable?: (traces: TracesConfig) => Promise<CollectorProbe>;
}

export { COLLECTOR_HINT, noTelemetry, probeCollector };
export type { CollectorProbe };

/** The Telemetry for `traces`: a backend that cannot be reached at boot leaves the machine running without traces, said once. */
export async function buildTelemetry(traces: TracesConfig, deps: BuildTelemetryDeps = {}): Promise<Telemetry> {
  if (traces.mode === "off") return noTelemetry();
  const warn = deps.warn ?? ((line: string) => console.warn(line));
  const probe = deps.reachable ? await deps.reachable(traces) : { ok: true as const };
  if (!probe.ok) {
    warn(`traces: the collector at ${probe.address} does not answer; no traces until the next start (${COLLECTOR_HINT})`);
    return noTelemetry();
  }
  try {
    const sdk = deps.load ? await deps.load() : undefined;
    return await createLaminarTelemetry({ ...traces.laminar, mode: traces.mode, ...(traces.slackText ? { slackText: true } : {}) }, sdk, warn);
  } catch (error) {
    warn(`laminar: traces off: ${error instanceof Error ? error.message : String(error)}`);
    return noTelemetry();
  }
}

export interface WatchLaminarDeps {
  load?: () => Promise<LaminarSdk>;
  warn?: (line: string) => void;
  /** One line each time tracing turns on or off. */
  log?: (line: string) => void;
  reachable?: (traces: TracesConfig) => Promise<CollectorProbe>;
  now?: () => number;
  /** The least time between two looks at the collector; a minute by default. */
  intervalMs?: number;
  /** Look on a timer too; the machine sets it. */
  timer?: boolean;
  /** Why there is no tracing when `traces` is off (no key, `MACHINE_TRACES=off`). */
  reason?: string;
}

/**
 * The machine's Telemetry: the Laminar adapter once the collector answers, found again by itself when it comes up
 * after boot or goes away and comes back (`watchTelemetry`). Never throws and never makes a run wait. The first look
 * is awaited, so the state at boot is known; with traces off it is the no-op.
 */
export async function watchLaminar(traces: TracesConfig, deps: WatchLaminarDeps = {}): Promise<SettledTelemetry> {
  if (traces.mode === "off") {
    const none = noTelemetry(deps.reason);
    return { ...none, tracing: () => tracingOf(none), settled: async () => {} };
  }
  const warn = deps.warn ?? ((line: string) => console.warn(line));
  const watched = watchTelemetry({
    mode: traces.mode,
    address: `${traces.laminar.baseUrl}:${traces.laminar.httpPort}`,
    hint: COLLECTOR_HINT,
    intervalMs: deps.intervalMs ?? 60_000,
    probeTimeoutMs: 1500,
    ...(deps.now ? { now: deps.now } : {}),
    ...(deps.log ? { log: deps.log } : {}),
    ...(deps.timer ? { timer: true } : {}),
    reachable: () => (deps.reachable ?? ((t) => probeCollector(t, { timeoutMs: 1500 })))(traces),
    open: async () => createLaminarTelemetry({ ...traces.laminar, mode: traces.mode, ...(traces.slackText ? { slackText: true } : {}) }, deps.load ? await deps.load() : undefined, warn),
  });
  await watched.start();
  return watched;
}
/** A Telemetry that can say when the look in progress is over (tests, shutdown). */
export type SettledTelemetry = Telemetry & { tracing(): TracingStatus; settled(): Promise<void> };

/** `MACHINE_TRACES` and the `LMNR_*` variables as the evals runner reads them: the machine's rules, no machine config. */
export function tracesFromEnv(env: NodeJS.ProcessEnv = process.env): TracesConfig {
  return tracesConfig(env, env.HOME ?? homedir());
}
