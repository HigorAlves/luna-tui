import { describe, expect, it } from "vitest";

import { type RunStart, type Telemetry, type WatchOptions, noTelemetry, watchTelemetry } from "../telemetry.ts";

// A backend that is traced when it answers: `fakeBackend` is the Telemetry that `open` makes, counting its runs.
function fakeBackend() {
  const started: RunStart[] = [];
  const telemetry: Telemetry = {
    ...noTelemetry(),
    mode: "host",
    run: (start) => {
      started.push(start);
      return { event: () => {}, traceId: () => `trace-${started.length}`, holdsSlackText: () => {}, childEnv: () => ({}), end: () => Promise.resolve() };
    },
  };
  return { started, telemetry };
}

const RUN: RunStart = { kind: "stage", pack: "triage", engine: "claude:opus", taskId: "t1", stage: "triage", attempt: 1 };

/** A watched telemetry on a clock the test moves, a collector it flips, and the lines it logged. */
async function watched(overrides: Partial<WatchOptions> = {}, up = false) {
  const backend = fakeBackend();
  const state = { up, now: 1_000_000, probes: 0, opens: 0, lines: [] as string[] };
  const telemetry = watchTelemetry({
    mode: "host",
    address: "http://lmnr-app:8000",
    hint: "docker compose --profile observe up -d starts it",
    intervalMs: 60_000,
    probeTimeoutMs: 50,
    now: () => state.now,
    log: (line) => state.lines.push(line),
    reachable: async () => (state.probes++, state.up ? { ok: true } : { ok: false, address: "lmnr-app:8001" }),
    open: async () => (state.opens++, backend.telemetry),
    ...overrides,
  });
  await telemetry.start();
  return { telemetry, state, backend, later: (ms: number) => void (state.now += ms) };
}

describe("watchTelemetry", () => {
  it("is off at boot with the reason, and says so once", async () => {
    const { telemetry, state } = await watched();
    expect(telemetry.mode).toBe("off");
    expect(telemetry.tracing()).toMatchObject({ on: false, mode: "host", reason: "the collector at lmnr-app:8001 does not answer" });
    expect(state.lines).toEqual(["traces off: the collector at lmnr-app:8001 does not answer (docker compose --profile observe up -d starts it)"]);
  });

  it("is on at boot when the collector answers", async () => {
    const { telemetry, state, backend } = await watched({}, true);
    expect(telemetry.mode).toBe("host");
    expect(telemetry.tracing()).toMatchObject({ on: true, mode: "host", reason: null });
    expect(telemetry.run(RUN).traceId()).toBe("trace-1");
    expect(backend.started).toHaveLength(1);
    expect(state.lines).toEqual(["traces on (host) · Laminar at http://lmnr-app:8000"]);
  });

  it("is off at boot and traces from the next run once the collector comes up", async () => {
    const { telemetry, state, backend, later } = await watched();
    state.up = true;
    expect(telemetry.run(RUN).traceId()).toBeNull(); // inside the interval: no look yet, and nothing waits
    later(60_000);
    expect(telemetry.run(RUN).traceId()).toBeNull(); // this run starts the look; it does not wait for it
    await telemetry.settled();
    expect(telemetry.run(RUN).traceId()).toBe("trace-1");
    expect(backend.started).toHaveLength(1);
    expect(state.opens).toBe(1);
    expect(state.lines).toEqual([expect.stringContaining("traces off"), "traces on (host) · Laminar at http://lmnr-app:8000"]);
  });

  it("goes off when the collector goes away, comes back on with the same backend, and says each change once", async () => {
    const { telemetry, state, later } = await watched({}, true);
    for (let i = 0; i < 5; i++) telemetry.run(RUN);
    later(60_000);
    state.up = false;
    telemetry.run(RUN);
    await telemetry.settled();
    expect(telemetry.run(RUN).traceId()).toBeNull();
    expect(telemetry.mode).toBe("off");
    later(60_000);
    state.up = true;
    telemetry.run(RUN);
    await telemetry.settled();
    expect(telemetry.run(RUN).traceId()).not.toBeNull();
    expect(state.opens).toBe(1);
    expect(state.lines).toEqual([
      "traces on (host) · Laminar at http://lmnr-app:8000",
      "traces off: the collector at lmnr-app:8001 does not answer (docker compose --profile observe up -d starts it)",
      "traces on (host) · Laminar at http://lmnr-app:8000",
    ]);
  });

  it("looks at most once per interval, however many runs start", async () => {
    const { telemetry, state, later } = await watched();
    for (let i = 0; i < 20; i++) telemetry.run(RUN);
    expect(state.probes).toBe(1); // the boot look
    later(59_999);
    for (let i = 0; i < 20; i++) telemetry.run(RUN);
    await telemetry.settled();
    expect(state.probes).toBe(1);
    later(1);
    for (let i = 0; i < 20; i++) telemetry.run(RUN);
    await telemetry.settled();
    expect(state.probes).toBe(2);
  });

  it("a look that throws is a reason, not a failure, and delays no run", async () => {
    let throws = false;
    const { telemetry, state, later } = await watched({ reachable: async () => { if (throws) throw new Error("EPERM"); return { ok: true }; } });
    expect(telemetry.run(RUN).traceId()).not.toBeNull();
    throws = true;
    later(60_000);
    expect(() => telemetry.run(RUN)).not.toThrow();
    await telemetry.settled();
    expect(telemetry.tracing()).toMatchObject({ on: false, reason: "the collector could not be reached: EPERM" });
    expect(telemetry.run(RUN).traceId()).toBeNull();
    expect(state.lines).toHaveLength(2);
  });

  it("a look that hangs delays no run, is cut off, and is not started again while it hangs", async () => {
    let calls = 0;
    const { telemetry, later } = await watched({ reachable: () => (calls++ === 0 ? Promise.resolve({ ok: true as const }) : new Promise(() => {})) });
    later(60_000);
    const startedAt = Date.now();
    telemetry.run(RUN);
    telemetry.run(RUN);
    expect(Date.now() - startedAt).toBeLessThan(40);
    expect(telemetry.tracing().on).toBe(true); // still the last known answer while the look is out
    later(60_000);
    telemetry.run(RUN);
    expect(calls).toBe(2);
    await telemetry.settled();
    expect(telemetry.tracing()).toMatchObject({ on: false, reason: "the collector could not be reached: the look took longer than 50 ms" });
  });

  it("never lets the backend fail a run", async () => {
    const { telemetry, backend } = await watched({}, true);
    backend.telemetry.run = () => { throw new Error("boom"); };
    const span = telemetry.run(RUN);
    expect(span.traceId()).toBeNull();
    await expect(span.end({ outcome: "pass" })).resolves.toBeUndefined();
  });

  it("is off with the reason when the backend cannot be opened, and tries again at the next look", async () => {
    let fails = true;
    const backend = fakeBackend();
    const { telemetry, state, later } = await watched({ open: async () => { if (fails) throw new Error("Cannot find module"); return backend.telemetry; } }, true);
    expect(telemetry.tracing()).toMatchObject({ on: false, reason: "the trace backend did not start: Cannot find module" });
    fails = false;
    later(60_000);
    telemetry.run(RUN);
    await telemetry.settled();
    expect(telemetry.tracing().on).toBe(true);
    expect(state.lines).toHaveLength(2);
  });

  it("answers the datasets and an evaluation with the no-op while off", async () => {
    const { telemetry } = await watched();
    await expect(telemetry.datasets.push("d", [{ taskId: "c", data: {} }])).resolves.toEqual({ pushed: 0 });
    expect((await telemetry.evaluation({ name: "e", groupName: "g" })).id).toBeNull();
  });
});

describe("noTelemetry", () => {
  it("is off, answers every call and never links a trace", async () => {
    const telemetry = noTelemetry();
    expect(telemetry.mode).toBe("off");
    const span = telemetry.run({ kind: "stage", pack: "triage", engine: "claude:opus", sessionId: "t1", taskId: "t1", stage: "triage", attempt: 1 });
    span.event("started", { container: "c" });
    expect(span.traceId()).toBeNull();
    expect(span.childEnv()).toEqual({});
    await expect(span.end({ outcome: "pass" })).resolves.toBeUndefined();
    const evaluation = await telemetry.evaluation({ name: "e", groupName: "slack_triage" });
    expect(evaluation.id).toBeNull();
    await expect(evaluation.record({ id: "c1", index: 0, data: {}, scores: { pass: 1 }, traceId: null })).resolves.toBeUndefined();
    await expect(evaluation.finish()).resolves.toBeUndefined();
    await expect(telemetry.flush()).resolves.toBeUndefined();
    await expect(telemetry.datasets.push("risk_score", [{ taskId: "c1", data: {} }])).resolves.toEqual({ pushed: 0 });
    await expect(telemetry.datasets.pull("risk_score")).resolves.toEqual([]);
    await expect(telemetry.queue.push("review", [{ idempotencyKey: "r1", data: {} }])).resolves.toEqual({ pushed: 0 });
  });
});
