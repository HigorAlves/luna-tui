// A transient environment failure is retried before it becomes a gate: twice, with a wait between, each retry a row on the card; what a retry cannot fix goes straight to a person.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { TaskState } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";
import { previewOn } from "@hardness/testing/policies";
import { Pipeline } from "../pipeline.ts";
import type { StageResult, StageRunner } from "@application/shared/ports.ts";
import { StubStages } from "../stages/stubs.ts";
import { until } from "./pipeline-fixture.ts";

let db: DataSource;
const stubs = new StubStages();

beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks cascade");
  stubs.reset();
});

const install = (reason: string, logTail: string): StageResult => ({ outcome: "escalated", detail: { escalation: "env_broken", envBroken: true, step: "install", tool: "yarn", reason, logTail } });
const NETWORK = install("`yarn install` failed (exit 1), installing from yarn.lock", "Internal Error: fetch failed\n    at ... UND_ERR_SOCKET");
const LOCKFILE = install("`yarn install` failed (exit 1), installing from yarn.lock", "YN0028: The lockfile would have been modified by this install, which is explicitly forbidden.");
const sleeps: number[] = [];
const make = (implementing: StageRunner) =>
  new TestPipeline(db, (stage: TaskState) => (stage === "implementing" ? implementing : stubs.runnerFor(stage)), {
    inline: true,
    policies: previewOn,
    hasConfig: () => true,
    escalationDecide: { decide: null },
    transientBackoffMs: [0, 0],
    transientSleep: async (ms) => void sleeps.push(ms),
  });
async function approvedCard(p: Pipeline) {
  const task = await p.createTask({ title: "Login" });
  await p.start(task.id);
  await p.decide(task.id, "approved");
  return task.id;
}
const retries = async (p: Pipeline, id: string) => (await p.events(id)).filter((e) => e.kind === "stage.retry");

describe("retrying before parking", () => {
  it("runs a stage again after a network-class install failure, twice, then escalates saying what was tried", async () => {
    sleeps.length = 0;
    let ran = 0;
    const p = make(async () => (ran++, NETWORK));
    const id = await approvedCard(p);
    expect(ran).toBe(3);
    expect((await retries(p, id)).map((e) => e.payload)).toMatchObject([
      { stage: "implementing", attempt: 1, of: 2, cause: expect.stringMatching(/network/) },
      { stage: "implementing", attempt: 2, of: 2, cause: expect.stringMatching(/network/) },
    ]);
    expect((await p.get(id)).state).toBe("escalated");
    const gate = (await p.approvals(id)).find((a) => a.kind === "escalated" && a.decision === null)!;
    expect(gate.requested).toMatchObject({ escalation: "env_broken", fault: "environment" });
    expect(gate.requested.tried).toHaveLength(2);
    expect((gate.requested.tried as string[])[0]).toMatch(/again after/);
    // Each retry slept once for the wait this test gives it (`transientBackoffMs`: none).
    expect(sleeps).toEqual([0, 0]);
  });

  it("goes on when the retry works: no gate, and the card reaches the end", async () => {
    let ran = 0;
    const p = make(async () => (ran++ === 0 ? NETWORK : { outcome: "pass" as const }));
    const id = await approvedCard(p);
    expect(ran).toBe(2);
    expect(await retries(p, id)).toHaveLength(1);
    expect((await p.get(id)).state).toBe("awaiting_ship");
    expect((await p.approvals(id)).filter((a) => a.kind === "escalated")).toEqual([]);
  });

  it("escalates at once what a retry cannot fix: a lockfile that does not match", async () => {
    let ran = 0;
    const p = make(async () => (ran++, LOCKFILE));
    const id = await approvedCard(p);
    expect(ran).toBe(1);
    expect(await retries(p, id)).toEqual([]);
    expect((await p.get(id)).state).toBe("escalated");
  });

  it("escalates at once a missing credential, whatever its text says", async () => {
    let ran = 0;
    const p = make(async () => (ran++, { outcome: "escalated" as const, detail: { escalation: "env_broken", envBroken: true, step: "secrets", reason: "fetch failed: the secret NAME is missing" } }));
    const id = await approvedCard(p);
    expect(ran).toBe(1);
    expect(await retries(p, id)).toEqual([]);
  });

  it("retries a container whose name was still taken, which the runner throws", async () => {
    let ran = 0;
    const p = make(async () => {
      if (ran++ === 0) throw new Error('docker: Error response from daemon: Conflict. The container name "/hardness-abc" is already in use by container "123".');
      return { outcome: "pass" as const };
    });
    const id = await approvedCard(p);
    expect(ran).toBe(2);
    expect((await retries(p, id))[0]!.payload).toMatchObject({ cause: "a container with the same name was still there" });
    expect((await p.get(id)).state).toBe("awaiting_ship");
  });

  it("escalates a name conflict that keeps coming, as an environment stop with what was tried", async () => {
    const p = make(async () => {
      throw new Error('Conflict. The container name "/hardness-abc" is already in use');
    });
    const id = await approvedCard(p);
    expect((await p.get(id)).state).toBe("escalated");
    const gate = (await p.approvals(id)).find((a) => a.kind === "escalated" && a.decision === null)!;
    expect(gate.requested).toMatchObject({ fault: "environment" });
    expect(gate.requested.tried).toHaveLength(2);
  });

  it("does not call an error it does not know transient: no retry row", async () => {
    const p = make(async () => {
      throw new Error("cannot read properties of undefined");
    });
    const id = await approvedCard(p);
    expect(await retries(p, id)).toEqual([]);
  });
});

describe("a stage lost to a restart", () => {
  const running = (id: string) =>
    db
      .query("update tasks set state = 'verifying', queued = false, updated_at = now() - interval '5 minutes' where id = $1", [id])
      .then(() => db.query(`insert into stage_runs (task_id, stage, attempt, status, container_id, input_commit, engine, started_at) values ($1, 'verifying', 1, 'running', 'hardness-c1', 'abc123', 'claude:sonnet', now() - interval '5 minutes')`, [id]));
  const restart = (verifying: StageRunner) => new TestPipeline(db, (stage: TaskState) => (stage === "verifying" ? verifying : stubs.runnerFor(stage)), { inline: true, policies: previewOn, hasConfig: () => true, containerRunning: async () => false, removeContainer: async () => {}, escalationDecide: { decide: null } });

  it("runs again, twice, before it asks a person, and then says what was tried", async () => {
    const task = await new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true }).createTask({ title: "Login" });
    await running(task.id);
    let ran = 0;
    const lost = async () => {
      // The machine goes down mid-stage again: the stage's row is left running with no container.
      return restart(({ signal }) => (ran++, new Promise<StageResult>((resolve) => signal.addEventListener("abort", () => resolve({ outcome: "fail" }), { once: true }))));
    };
    // First restart: the stage is run again (a stage that never ends stands for one the next restart cuts off).
    const first = await lost();
    void first.recover();
    await until(async () => (await first.events(task.id)).filter((e) => e.kind === "stage.retry").length >= 1, "the first retry");
    expect((await first.get(task.id)).state).toBe("verifying");
    expect((await first.events(task.id)).filter((e) => e.kind === "stage.retry")).toHaveLength(1);
    await first.shutdown();
    await running(task.id);
    const second = await lost();
    void second.recover();
    await until(async () => (await second.events(task.id)).filter((e) => e.kind === "stage.retry").length >= 2, "the second retry");
    expect((await second.events(task.id)).filter((e) => e.kind === "stage.retry")).toHaveLength(2);
    await second.shutdown();
    await running(task.id);
    // Third restart: nothing more is tried; a person is asked, with what was tried.
    const third = restart(stubs.runnerFor("verifying"));
    expect(await third.recover()).toBe(1);
    const gate = (await third.approvals(task.id)).find((a) => a.kind === "escalated" && a.decision === null)!;
    expect(gate.requested).toMatchObject({ fault: "environment", tried: [expect.stringMatching(/restart/), expect.stringMatching(/restart/)] });
    expect(ran).toBe(2);
  });
});
