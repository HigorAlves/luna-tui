import { TestPipeline } from "@hardness/testing/pipeline";
import { DEFAULT_MACHINE_POLICY, type MachinePolicy } from "@hardness/contracts";
import { describe, expect, it } from "vitest";
import { previewOn } from "@hardness/testing/policies";

import type { TracingStatus } from "@hardness/application/agents";
import { Pipeline } from "@hardness/application/pipeline";
import { StubStages } from "@hardness/application/pipeline";
import { createApp } from "../../../app.ts";
import { Bus } from "../../../bus.ts";

// /health reads no table: the data source is never used.
const db = {} as never;

const health = async (problems?: () => Promise<string[]> | string[], sandboxPolicy?: MachinePolicy, tracing?: () => TracingStatus, engineRelay?: boolean) => {
  const pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, maxConcurrentTasks: 2 });
  const response = await createApp({ db, pipeline, bus: new Bus(), ...(problems ? { problems } : {}), ...(sandboxPolicy ? { sandboxPolicy } : {}), ...(tracing ? { tracing } : {}), ...(engineRelay === undefined ? {} : { engineRelay }) }).request("/health");
  return { status: response.status, body: (await response.json()) as Record<string, unknown> };
};

describe("GET /health", () => {
  it("answers 200 when the machine can do its job, and when nothing reports a problem", async () => {
    expect(await health()).toMatchObject({ status: 200, body: { ok: true } });
    expect(await health(() => [])).toMatchObject({ status: 200, body: { ok: true, slots: { max: 2 } } });
  });

  it("answers 503 with the problems, and still the stage pool, so the compose healthcheck fails and a client can show why", async () => {
    const res = await health(async () => ["no GitHub token", "git has no identity"]);
    expect(res).toMatchObject({ status: 503, body: { ok: false, problems: ["no GitHub token", "git has no identity"], slots: { max: 2 } } });
  });

  it("shows the sandbox policy in force, on a 200 and on a 503", async () => {
    const policy = { ...DEFAULT_MACHINE_POLICY, limits: { ...DEFAULT_MACHINE_POLICY.limits, max_cpu: 4 } };
    expect(await health(undefined, policy)).toMatchObject({ status: 200, body: { ok: true, sandboxPolicy: { limits: { max_cpu: 4 } } } });
    expect(await health(() => ["x"], policy)).toMatchObject({ status: 503, body: { sandboxPolicy: { limits: { max_cpu: 4 } } } });
    expect((await health()).body).not.toHaveProperty("sandboxPolicy");
  });

  it("lists bash_sandbox under notInForce when it is on, and omits the list when nothing is idle", async () => {
    const on = { ...DEFAULT_MACHINE_POLICY, bash_sandbox: "on" as const };
    expect(await health(undefined, on)).toMatchObject({ status: 200, body: { sandboxPolicy: { bash_sandbox: "on" }, notInForce: ["bash_sandbox"] } });
    expect((await health(undefined, DEFAULT_MACHINE_POLICY)).body).not.toHaveProperty("notInForce");
  });

  it("lists the guard under notInForce when the policy asks for one and the engine relay is off", async () => {
    expect(await health(undefined, DEFAULT_MACHINE_POLICY, undefined, false)).toMatchObject({ status: 200, body: { notInForce: ["guard.safeagents"] } });
    expect((await health(undefined, DEFAULT_MACHINE_POLICY, undefined, true)).body).not.toHaveProperty("notInForce");
    const off = { ...DEFAULT_MACHINE_POLICY, guard: { ...DEFAULT_MACHINE_POLICY.guard, trusted: "off" as const, untrusted: "off" as const } };
    expect((await health(undefined, off, undefined, false)).body).not.toHaveProperty("notInForce");
  });

  it("says whether runs are traced, and why not, on a 200 and on a 503, without making tracing a problem", async () => {
    const off: TracingStatus = { on: false, mode: "host", reason: "the collector at lmnr-app:8001 does not answer", checkedAt: "2026-12-01T10:00:00.000Z" };
    expect(await health(undefined, undefined, () => off)).toMatchObject({ status: 200, body: { ok: true, tracing: off } });
    const on: TracingStatus = { on: true, mode: "metadata", reason: null, checkedAt: "2026-12-01T10:01:00.000Z" };
    expect(await health(() => ["x"], undefined, () => on)).toMatchObject({ status: 503, body: { ok: false, tracing: on } });
    expect((await health()).body).not.toHaveProperty("tracing");
  });

  it("shows notes beside a 200, and has no field for them when there are none", async () => {
    const ask = async (notes: string[]) => {
      const pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
      const response = await createApp({ db, pipeline, bus: new Bus(), problems: () => [], notes: () => notes }).request("/health");
      return { status: response.status, body: await response.json() };
    };
    expect(await ask(["two accounts"])).toMatchObject({ status: 200, body: { ok: true, notes: ["two accounts"] } });
    expect((await ask([])).body).not.toHaveProperty("notes");
  });

  it("shows the database's identity and the version, on a 200 and on a 503, and goes on without the identity", async () => {
    const ask = async (about: () => Promise<{ instanceId?: string; version: string }>, problems: string[] = []) => {
      const pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
      const response = await createApp({ db, pipeline, bus: new Bus(), about, problems: () => problems }).request("/health");
      return { status: response.status, body: await response.json() };
    };
    const id = "0b6f4c1e-5a3d-4f6a-9d2e-7c1b8a4e3f20";
    expect(await ask(async () => ({ instanceId: id, version: "v1" }))).toMatchObject({ status: 200, body: { ok: true, instanceId: id, version: "v1" } });
    expect(await ask(async () => ({ instanceId: id, version: "v1" }), ["x"])).toMatchObject({ status: 503, body: { instanceId: id, version: "v1" } });
    expect((await ask(async () => ({ version: "v1" }))).body).not.toHaveProperty("instanceId");
    expect((await health()).body).not.toHaveProperty("instanceId");
  });

  it("says which folder the machine sees, for a client's clone and push", async () => {
    const pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true });
    const app = createApp({ db, pipeline, bus: new Bus(), reposDir: "/Users/me/Developer" });
    expect(await (await app.request("/health")).json()).toMatchObject({ ok: true, reposDir: "/Users/me/Developer" });
  });
});
