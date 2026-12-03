// apps/machine/src/bootstrap/__tests__/telemetry.test.ts
import { describe, expect, it } from "vitest";

import type { LaminarSdk } from "@hardness/adapters/laminar";
import { buildTelemetry, tracesFromEnv, watchLaminar } from "../telemetry.ts";

describe("buildTelemetry", () => {
  it("is the no-op when traces are off, without touching the SDK", async () => {
    let loaded = 0;
    const telemetry = await buildTelemetry({ mode: "off" }, { load: async () => (loaded++, {}) as never });
    expect(telemetry.mode).toBe("off");
    expect(loaded).toBe(0);
  });

  it("falls back to the no-op, with a warning, when the SDK cannot be loaded or initialized", async () => {
    const warnings: string[] = [];
    const telemetry = await buildTelemetry(
      { mode: "metadata", laminar: { projectApiKey: "k", baseUrl: "http://localhost", stageBaseUrl: "http://host.docker.internal", httpPort: 8000, grpcPort: 8001 } },
      { load: async () => { throw new Error("Cannot find module '@lmnr-ai/lmnr'"); }, warn: (line) => warnings.push(line) },
    );
    expect(telemetry.mode).toBe("off");
    expect(warnings).toEqual(["laminar: traces off: Cannot find module '@lmnr-ai/lmnr'"]);
  });

  it("is the no-op with one warning line, and never loads the SDK, when the collector does not answer", async () => {
    let loaded = 0;
    const warnings: string[] = [];
    const traces = { mode: "host" as const, laminar: { projectApiKey: "k", baseUrl: "http://localhost", stageBaseUrl: "http://host.docker.internal", httpPort: 8000, grpcPort: 8001 } };
    const telemetry = await buildTelemetry(traces, { load: async () => (loaded++, {}) as never, warn: (line) => warnings.push(line), reachable: async () => ({ ok: false, address: "localhost:8001" }) });
    expect(telemetry.mode).toBe("off");
    expect(loaded).toBe(0);
    expect(warnings).toEqual(["traces: the collector at localhost:8001 does not answer; no traces until the next start (docker compose --profile observe up -d starts it)"]);
  });

  it("goes on to load the SDK when the collector answers", async () => {
    let loaded = 0;
    const traces = { mode: "host" as const, laminar: { projectApiKey: "k", baseUrl: "http://localhost", stageBaseUrl: "http://host.docker.internal", httpPort: 8000, grpcPort: 8001 } };
    await buildTelemetry(traces, { load: async () => (loaded++, (() => { throw new Error("stop"); })()), warn: () => {}, reachable: async () => ({ ok: true }) });
    expect(loaded).toBe(1);
  });

  it("reads the evals runner's config from the environment", () => {
    expect(tracesFromEnv({ HOME: "/home/nobody" })).toEqual({ mode: "off" });
    expect(tracesFromEnv({ HOME: "/home/nobody", LMNR_PROJECT_API_KEY: "k" })).toMatchObject({ mode: "host" });
  });
});

describe("watchLaminar", () => {
  const traces = { mode: "host" as const, laminar: { projectApiKey: "k", baseUrl: "http://lmnr-app", stageBaseUrl: "http://host.docker.internal", httpPort: 8000, grpcPort: 8001 } };
  const span = { setAttributes: () => span, addEvent: () => span, setStatus: () => span, end: () => {} };
  const sdk = (initialized: unknown[]): LaminarSdk => ({
    Laminar: {
      initialize: (props) => void initialized.push(props),
      startSpan: () => span,
      withSpan: (_span, fn) => fn(),
      setSpanOutput: () => {},
      getLaminarSpanContext: () => ({ traceId: "trace-1", spanId: "s" }),
      serializeLaminarSpanContext: () => "ctx",
      flush: async () => {},
    },
    LaminarClient: class {} as never,
  });
  const run = { kind: "stage" as const, pack: "triage" as const, engine: null, taskId: "t1", stage: "triage" as const, attempt: 1 };

  it("starts untraced when Laminar is down, finds it a minute later and traces the next run, loading the SDK once", async () => {
    let up = false;
    let now = 0;
    const initialized: unknown[] = [];
    const lines: string[] = [];
    const telemetry = await watchLaminar(traces, {
      load: async () => sdk(initialized),
      log: (line) => lines.push(line),
      now: () => now,
      reachable: async () => (up ? { ok: true } : { ok: false, address: "lmnr-app:8000" }),
    });
    expect(telemetry.tracing()).toMatchObject({ on: false, mode: "host" });
    expect(telemetry.run(run).traceId()).toBeNull();
    up = true;
    now = 60_000;
    telemetry.run(run);
    await telemetry.settled();
    expect(telemetry.run(run).traceId()).toBe("trace-1");
    expect(initialized).toHaveLength(1);
    expect(lines).toEqual([expect.stringContaining("traces off: the collector at lmnr-app:8000 does not answer"), "traces on (host) · Laminar at http://lmnr-app:8000"]);
  });

  it("is the plain no-op, with the reason, when traces are not configured", async () => {
    const telemetry = await watchLaminar({ mode: "off" }, { reason: "no trace key" });
    expect(telemetry.tracing?.()).toMatchObject({ on: false, mode: "off", reason: "no trace key" });
  });
});
