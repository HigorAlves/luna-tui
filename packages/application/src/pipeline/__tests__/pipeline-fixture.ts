
import { type EngineId } from "@hardness/contracts";

import type { StageResult, StageRunner } from "@application/shared/ports.ts";
import { type RunEnd, type RunStart, type Telemetry, noTelemetry } from "@application/agents/telemetry.ts";

/** A telemetry that keeps what it was told. */
export function recordingTelemetry() {
  const spans: Array<{ start: RunStart; events: Array<{ name: string; payload: Record<string, unknown> | undefined }>; end: RunEnd | null }> = [];
  const telemetry: Telemetry = {
    ...noTelemetry(),
    mode: "metadata",
    run: (start) => {
      const span = { start, events: [] as Array<{ name: string; payload: Record<string, unknown> | undefined }>, end: null as RunEnd | null };
      spans.push(span);
      return {
        event: (name, payload) => void span.events.push({ name, payload }),
        traceId: () => `trace-${spans.length}`,
        holdsSlackText: () => {},
        childEnv: () => ({ LMNR_SPAN_CONTEXT: `ctx-${spans.length}` }),
        end: async (end) => void (span.end = end),
      };
    },
  };
  return { telemetry, spans };
}

export const fail: StageResult = { outcome: "fail" };

/** A stage that holds its slot until the task is aborted, the way a real container does. The
 *  abort can land before the runner is called (the loop is still recording the run, slow on a
 *  CI runner): an already-aborted signal ends it at once, as the docker and exec adapters do,
 *  or the loop never ends and abort()/shutdown() wait out their deadlines. */
export const holding: StageRunner = ({ signal }) =>
  new Promise<StageResult>((resolve) => {
    if (signal.aborted) resolve({ outcome: "fail" });
    else signal.addEventListener("abort", () => resolve({ outcome: "fail" }), { once: true });
  });

/** A machine with the Claude credential only: no other family can take over at a usage limit, so the stage pauses. */
export const claudeOnly = { check: async (engine: EngineId) => (engine.startsWith("codex") ? { available: false as const, reason: "no Codex login" } : { available: true as const }) };

/** Polls until `check` holds, for up to three seconds: a loop's end is not synchronous with
 *  the call that caused it, and a CI runner is slower than a laptop. */
export async function until(check: () => Promise<boolean>, what: string): Promise<void> {
  const deadline = Date.now() + 3000;
  while (!(await check())) {
    if (Date.now() > deadline) throw new Error(`timed out waiting for ${what}`);
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
}

/** For the tests that abort or shut down holding loops and then wait on what follows: each
 *  step is a round of database writes and a 20-50 ms poll (abort's untilLoopEnds, shutdown's
 *  wind-down), which on a loaded CI runner adds up past the 5 s default with nothing wrong. */
export const WIND_DOWN_TIMEOUT_MS = 15_000;
