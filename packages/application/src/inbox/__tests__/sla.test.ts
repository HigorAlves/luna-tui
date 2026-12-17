import { TestPipeline } from "@hardness/testing/pipeline";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { DEFAULT_POLICY } from "@hardness/domain/projects";
import { freshTestDatabase } from "@hardness/testing/database";
import { Pipeline } from "@application/pipeline/pipeline.ts";
import { SlaClocks } from "../sla.ts";
import { StubStages } from "@application/pipeline/stages/stubs.ts";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks cascade");
});

describe("SlaClocks", () => {
  it("times the gate from the transition into it, with the repo's target over the machine's, and sees a flip on the tick", async () => {
    const pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true, hasConfig: () => true, policies: { for: async () => ({ ...DEFAULT_POLICY, sla: { gate: 600 } }) } });
    let now = new Date();
    const clocks = new SlaClocks({ pipeline, defaults: { gate: 3600, cycle: null }, now: () => now });
    const task = await pipeline.createTask({ title: "x", repoPath: "/r/a" });
    expect(await clocks.for(task)).toBeNull();
    await pipeline.start(task.id);
    const waiting = await pipeline.get(task.id);
    expect(waiting.state).toBe("awaiting_approval");
    const entered = (await pipeline.events(task.id)).findLast((e) => e.kind === "transition" && e.payload.to === "awaiting_approval")!.at;
    const sla = await clocks.for(waiting);
    expect(sla?.gate).toEqual({ dueAt: new Date(entered.getTime() + 600_000).toISOString(), overdue: false, targetSecs: 600, since: entered.toISOString(), state: "awaiting_approval" });
    expect(sla?.cycle).toBeNull();
    expect(await clocks.flipped([waiting])).toEqual([]);
    now = new Date(entered.getTime() + 601_000);
    const flipped = await clocks.flipped([waiting]);
    expect(flipped).toHaveLength(1);
    expect(flipped[0]!.sla?.gate?.overdue).toBe(true);
    expect(await clocks.flipped([waiting])).toEqual([]);
  });

  it("reads the wait from the row's state_since, and prices a whole board from one stage-run query", async () => {
    const pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true, hasConfig: () => true, policies: { for: async () => ({ ...DEFAULT_POLICY, sla: { gate: 600, stage: { implementing: 60 } } }) } });
    const starts = vi.spyOn(pipeline, "runningStageStarts");
    const clocks = new SlaClocks({ pipeline, defaults: { gate: 3600, cycle: null } });
    const a = await pipeline.createTask({ title: "a", repoPath: "/r/a" });
    const b = await pipeline.createTask({ title: "b", repoPath: "/r/b" });
    expect(a.stateSince).toBeInstanceOf(Date);
    await pipeline.start(a.id);
    const waiting = await pipeline.get(a.id);
    const entered = (await pipeline.events(a.id)).findLast((e) => e.kind === "transition")!.at;
    expect(waiting.stateSince?.toISOString()).toBe(entered.toISOString());
    const all = await clocks.forAll([waiting, b]);
    expect(all.get(a.id)?.gate?.since).toBe(entered.toISOString());
    expect(all.get(b.id)).toBeNull();
    // No task is in a running state: the stage runs were not even asked for.
    expect(starts).not.toHaveBeenCalled();
    const flipped = await clocks.flipped([waiting, b]);
    expect(flipped).toEqual([]);
    expect(starts).not.toHaveBeenCalled();
  });

  it("uses the machine's cycle default and reads the running stage's start for the stage clock", async () => {
    const created = new Date("2026-11-01T00:00:00Z");
    const stageStart = new Date("2026-11-01T00:30:00Z");
    const pipeline = {
      policyFor: async () => ({ ...DEFAULT_POLICY, sla: { stage: { implementing: 60 } } }) as never,
      runningStageStarts: async () => new Map([["t", stageStart]]),
      approvals: async () => [],
    };
    const clocks = new SlaClocks({ pipeline, defaults: { gate: 3600, cycle: 86_400 }, now: () => new Date("2026-11-01T01:00:00Z") });
    const sla = await clocks.for({ id: "t", state: "implementing", createdAt: created, stateSince: created, jira: null } as never);
    expect(sla?.cycle).toMatchObject({ targetSecs: 86_400, overdue: false });
    expect(sla?.gate).toBeNull();
    expect(sla?.stage).toMatchObject({ targetSecs: 60, since: stageStart.toISOString(), overdue: true });
  });
});

describe("SlaClocks and the triage gates' reminder", () => {
  const since = new Date("2026-11-01T00:00:00Z");
  const task = (state: string) => ({ id: "t", state, createdAt: since, stateSince: since, jira: null }) as never;
  const clocks = (policy: object) => new SlaClocks({ pipeline: { policyFor: async () => ({ ...DEFAULT_POLICY, ...policy }) as never, runningStageStarts: async () => new Map(), approvals: async () => [] }, defaults: { gate: 172_800, cycle: null }, now: () => new Date("2026-11-01T01:00:00Z") });
  const triage = (days: number) => ({ factory: { ...DEFAULT_POLICY.factory, triage: { ...DEFAULT_POLICY.factory.triage, sla: { reminder_days: days, archive_days: 5 } } } });

  it("reminds after the repo's triage.sla.reminder_days at the setup and questions gates, when its sla block names no gate", async () => {
    expect((await clocks(triage(1)).for(task("awaiting_answers")))?.gate?.targetSecs).toBe(86_400);
    expect((await clocks(triage(1)).for(task("awaiting_setup")))?.gate?.targetSecs).toBe(86_400);
    expect((await clocks(triage(1)).for(task("awaiting_approval")))?.gate?.targetSecs).toBe(172_800);
    expect((await clocks({ ...triage(1), sla: { gate: 600 } }).for(task("awaiting_answers")))?.gate?.targetSecs).toBe(600);
    expect((await clocks(triage(2)).for(task("awaiting_answers")))?.gate?.targetSecs).toBe(172_800);
  });

  const plan = (reminder_days: number) => ({ factory: { ...DEFAULT_POLICY.factory, plan: { ...DEFAULT_POLICY.factory.plan, sla: { reminder_days, escalate_days: 5 } } } });

  it("reminds at the plan gate after the repo's plan.sla.reminder_days, when its sla block names no gate; the repo's block wins", async () => {
    expect((await clocks(plan(1)).for(task("awaiting_approval")))?.gate?.targetSecs).toBe(86_400);
    expect((await clocks(plan(3)).for(task("awaiting_approval")))?.gate?.targetSecs).toBe(259_200);
    expect((await clocks({ ...plan(1), sla: { gate: 600 } }).for(task("awaiting_approval")))?.gate?.targetSecs).toBe(600);
    // The plan's days are the plan gate's: they move no other gate.
    expect((await clocks(plan(1)).for(task("awaiting_test_check")))?.gate?.targetSecs).toBe(172_800);
    expect((await clocks(plan(1)).for(task("awaiting_answers")))?.gate?.targetSecs).toBe(172_800);
  });

  it("reminds at the open ship approval after the repo's ship.sla.reminder_days; with no open approval the watch has no gate clock", async () => {
    const ship = (reminder_days: number) => ({ factory: { ...DEFAULT_POLICY.factory, ship: { ...DEFAULT_POLICY.factory.ship, sla: { reminder_days, escalate_days: 5 } } } });
    const withGate = (policy: object, open: boolean) => new SlaClocks({ pipeline: { policyFor: async () => ({ ...DEFAULT_POLICY, ...policy }) as never, runningStageStarts: async () => new Map(), approvals: async () => (open ? [{ decision: null }] : []) as never }, defaults: { gate: 172_800, cycle: null }, now: () => new Date("2026-11-01T01:00:00Z") });
    expect((await withGate(ship(1), true).for(task("awaiting_ship")))?.gate?.targetSecs).toBe(86_400);
    expect((await withGate(ship(3), true).for(task("awaiting_ship")))?.gate?.targetSecs).toBe(259_200);
    expect(((await withGate(ship(1), false).for(task("awaiting_ship")))?.gate ?? null)).toBeNull();
  });
});
