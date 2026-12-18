// The machine answers an escalated gate that nobody answered: after the wait, at most twice for one stop, never what only a person grants.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { TaskState } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { PgTaskStore } from "@hardness/testing/adapters/persistence";
import type { Policy } from "@hardness/domain/projects";
import { buildStageInput } from "@hardness/domain/pipeline";
import { freshTestDatabase } from "@hardness/testing/database";
import { PREVIEW_ON } from "@hardness/testing/policies";
import { NoGateToHoldError, Pipeline, StaleGateError } from "../pipeline.ts";
import type { StageContext, StageResult, StageRunner } from "@application/shared/ports.ts";
import { StubStages } from "../stages/stubs.ts";
import { until } from "./pipeline-fixture.ts";

let db: DataSource;
const stubs = new StubStages();
const MIN = 60_000;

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

const policiesWith = (clock: { auto_after_minutes?: number; auto_max?: number; auto_card_max?: number } = {}): { for: () => Promise<Policy> } => ({
  for: async () => ({ ...PREVIEW_ON, factory: { ...PREVIEW_ON.factory, gates: { escalated: { auto_after_minutes: 5, auto_max: 2, auto_card_max: 10, ...clock } } } }),
});
const stops = (detail: (n: number) => Record<string, unknown>): { runner: StageRunner; ran: number[] } => {
  const ran: number[] = [];
  return { ran, runner: async () => ({ outcome: "escalated", detail: detail(ran.push(ran.length + 1)) } satisfies StageResult) };
};
const make = (implementing: StageRunner, clock?: Parameters<typeof policiesWith>[0]) =>
  new TestPipeline(db, (stage: TaskState) => (stage === "implementing" ? implementing : stubs.runnerFor(stage)), { inline: true, policies: policiesWith(clock), hasConfig: () => true, escalationDecide: { decide: null } });
async function stopped(p: Pipeline) {
  const task = await p.createTask({ title: "Login" });
  await p.start(task.id);
  await p.decide(task.id, "approved");
  return task.id;
}
const openGate = async (p: Pipeline, id: string) => (await p.approvals(id)).find((a) => a.kind === "escalated" && a.decision === null)!;
const gates = async (p: Pipeline, id: string) => (await p.approvals(id)).filter((a) => a.kind === "escalated");
const flaky = (n: number) => ({ escalation: "flaky_tests", reason: `the same test failed after ${n} tries` });

describe("answering an escalated gate by itself", () => {
  it("does nothing before the wait is over and answers once it is, counted from the gate's own row", async () => {
    const { runner, ran } = stops(flaky);
    const p = make(runner);
    const id = await stopped(p);
    const gate = await openGate(p, id);
    expect(await p.answerEscalations(new Date(gate.createdAt.getTime() + 4 * MIN + 59_000))).toBe(0);
    expect((await p.get(id)).state).toBe("escalated");
    expect(ran).toHaveLength(1);
    expect(await p.answerEscalations(new Date(gate.createdAt.getTime() + 5 * MIN + 1_000))).toBe(1);
    // The card resumed as an approve resumes it: Build ran again (and stopped again, being a stub that always does).
    expect(ran).toHaveLength(2);
  });

  it("records the answer as the machine's, with the suggestion, and says so in the card's history", async () => {
    const p = make(stops(flaky).runner);
    const id = await stopped(p);
    const gate = await openGate(p, id);
    await p.answerEscalations(new Date(gate.createdAt.getTime() + 6 * MIN));
    const answered = (await gates(p, id)).find((a) => a.id === gate.id)!;
    const suggestion = (gate.requested.options as string[])[0]!;
    expect(answered).toMatchObject({ decision: "approved", reason: suggestion, response: { by: "machine", auto: true, attempt: 1, of: 2, suggestion, signature: expect.stringMatching(/^flaky_tests\|implementing\|/) } });
    const event = (await p.events(id)).find((e) => e.kind === "gate.auto_answered")!;
    expect(event.payload).toMatchObject({ attempt: 1, of: 2, suggestion, signature: answered.response!.signature, approval: gate.id });
  });

  it("hands the suggestion to the next run the way a person's note on an approve reaches it", async () => {
    const seen: StageContext["approvals"][] = [];
    const { runner } = stops(flaky);
    const p = make(async (context) => (seen.push(context.approvals), runner(context)));
    const id = await stopped(p);
    const gate = await openGate(p, id);
    await p.answerEscalations(new Date(gate.createdAt.getTime() + 6 * MIN));
    const next = seen.at(-1)!;
    const suggestion = (gate.requested.options as string[])[0]!;
    expect(next.findLast((a) => a.kind === "escalated" && a.decision === "approved")).toMatchObject({ reason: suggestion, response: { by: "machine" } });
    // ... and from there into the stage's input, marked as the machine's.
    const input = buildStageInput({ task: await p.get(id), stage: "implementing", attempt: 2, approvals: next, priorFindings: [] });
    expect(input.decisions.at(-1)).toMatchObject({ at: "escalated", decision: "approved", reason: suggestion, by: "machine" });
  });

  it("leaves a person's answer standing when it lands first: a stale answer to a gate that is no longer open is refused", async () => {
    const { runner } = stops(flaky);
    const p = make(runner);
    const id = await stopped(p);
    const stale = await openGate(p, id);
    await p.decide(id, "approved", "go on");
    const again = await openGate(p, id);
    expect(again.id).not.toBe(stale.id);
    expect(await p.answerEscalation(id, stale.id, new Date(stale.createdAt.getTime() + 60 * MIN))).toBe(false);
    expect((await openGate(p, id)).id).toBe(again.id);
    expect((await gates(p, id)).filter((a) => a.response?.by === "machine")).toEqual([]);
  });

  it("refuses a person's approve of the gate the machine just answered, so it never lands on the card's next stop", async () => {
    const { runner, ran } = stops(flaky);
    const p = make(runner);
    const id = await stopped(p);
    const seen = await openGate(p, id);
    expect(await p.answerEscalation(id, seen.id, new Date(seen.createdAt.getTime() + 60 * MIN))).toBe(true);
    const next = await openGate(p, id);
    expect(next.id).not.toBe(seen.id);
    const runs = ran.length;
    await expect(p.decide(id, "approved", "go on", undefined, { gate: seen.id })).rejects.toBeInstanceOf(StaleGateError);
    expect((await openGate(p, id)).id).toBe(next.id);
    expect(ran.length).toBe(runs);
    await p.decide(id, "approved", "go on", undefined, { gate: next.id });
    expect(ran.length).toBe(runs + 1);
  });

  it("answers a gate once when a person and the machine answer it at the same moment", async () => {
    for (let round = 0; round < 3; round++) {
      await db.query("truncate tasks cascade");
      const { runner, ran } = stops(flaky);
      const p = make(runner);
      const id = await stopped(p);
      const gate = await openGate(p, id);
      await Promise.allSettled([p.decide(id, "approved", "me"), p.answerEscalation(id, gate.id, new Date(gate.createdAt.getTime() + 60 * MIN))]);
      const first = (await gates(p, id)).find((a) => a.id === gate.id)!;
      expect(first.decision).toBe("approved");
      // Each answer resumed the card once: Build ran once at the start and once per approved gate, never twice for the same one.
      const approved = (await gates(p, id)).filter((a) => a.decision === "approved");
      expect(approved.length).toBeGreaterThanOrEqual(1);
      expect(ran).toHaveLength(1 + approved.length);
    }
  });

  it("never answers the same stop with the same suggestion twice: a stop with one suggestion is answered once, then a person decides", async () => {
    const { runner } = stops(flaky);
    const p = make(runner);
    const id = await stopped(p);
    const first = await openGate(p, id);
    expect(first.requested.auto).toMatchObject({ attempt: 1, of: 2 });
    expect(await p.answerEscalations(new Date(first.createdAt.getTime() + 6 * MIN))).toBe(1);
    const second = await openGate(p, id);
    expect(second.requested).toMatchObject({ auto: null, autoOff: expect.stringMatching(/repeats what already failed/) });
    expect(await p.answerEscalations(new Date(second.createdAt.getTime() + 600 * MIN))).toBe(0);
  });

  it("answers a stop twice at most, each time with a suggestion it has not given, then waits for a person and says so; the third gate carries autoOff from the start", async () => {
    // The reason changes by its numbers only: it is the same stop. It offers more than one way on, so the second answer takes another.
    const { runner } = stops((n) => ({ ...flaky(n), options: ["run the failing tests again", "run the failing tests alone, then the suite", "rebuild the workspace and run the suite"] }));
    const p = make(runner);
    const id = await stopped(p);
    for (let n = 1; n <= 2; n++) {
      const gate = await openGate(p, id);
      expect(gate.requested.auto).toMatchObject({ attempt: n, of: 2 });
      expect(await p.answerEscalations(new Date(gate.createdAt.getTime() + 6 * MIN))).toBe(1);
    }
    const third = await openGate(p, id);
    expect(third.requested).toMatchObject({ auto: null, autoOff: "answered twice by itself, the same stop came back" });
    expect(await p.answerEscalations(new Date(third.createdAt.getTime() + 600 * MIN))).toBe(0);
    expect((await p.get(id)).state).toBe("escalated");
    // A person's answer still works.
    await p.decide(id, "approved");
    expect((await p.events(id)).filter((e) => e.kind === "gate.auto_answered")).toHaveLength(2);
  });

  it("counts per card too: a different stop each time still stops at the card's ceiling", async () => {
    const reasons = ["the first test failed", "a second thing broke", "something else broke"];
    const { runner } = stops((n) => ({ escalation: "other", reason: reasons[(n - 1) % reasons.length]! }));
    const p = make(runner, { auto_card_max: 2, auto_max: 5 });
    const id = await stopped(p);
    expect(await p.answerEscalations(new Date((await openGate(p, id)).createdAt.getTime() + 6 * MIN))).toBe(1);
    expect(await p.answerEscalations(new Date((await openGate(p, id)).createdAt.getTime() + 6 * MIN))).toBe(1);
    const last = await openGate(p, id);
    expect(last.requested).toMatchObject({ auto: null, autoOff: "answered 2 times by itself on this card, the most it may" });
    expect(await p.answerEscalations(new Date(last.createdAt.getTime() + 600 * MIN))).toBe(0);
  });

  it("never answers a held gate, and starts the wait again when the hold is taken off", async () => {
    const p = make(stops(flaky).runner);
    const id = await stopped(p);
    const gate = await openGate(p, id);
    const late = new Date(gate.createdAt.getTime() + 60 * MIN);
    await p.holdGate(id, true);
    expect((await openGate(p, id)).requested.auto).toMatchObject({ held: true });
    expect(await p.answerEscalations(late)).toBe(0);
    expect((await p.events(id)).some((e) => e.kind === "gate.held")).toBe(true);
    await p.holdGate(id, false);
    const released = await openGate(p, id);
    expect((released.requested.auto as { held?: boolean }).held).toBeFalsy();
    // The countdown began again at the release, not at the gate's opening.
    expect(await p.answerEscalations(new Date(Date.now() + 1 * MIN))).toBe(0);
    const due = Date.parse((released.requested.auto as { at: string }).at);
    expect(due).toBeGreaterThan(gate.createdAt.getTime() + 5 * MIN);
    expect(await p.answerEscalations(new Date(due + 1_000))).toBe(1);
  });

  it("holds nothing at a card that waits for no gate, or whose gate waits for a person already", async () => {
    const p = make(stops(flaky).runner);
    const draft = await p.createTask({ title: "x" });
    await expect(p.holdGate(draft.id, true)).rejects.toThrow(NoGateToHoldError);
    const person = await stopped(make(stops((n) => ({ escalation: "design_budget", escalationFact: "design_budget", reason: `the design budget is spent ${n}` })).runner));
    const before = await openGate(p, person);
    expect(await p.holdGate(person, true)).toMatchObject({ state: "escalated" });
    expect((await openGate(p, person)).requested).toEqual(before.requested);
  });

  it("survives a restart: a new machine answers a gate the old one opened, from the row alone", async () => {
    const { runner, ran } = stops(flaky);
    const before = make(runner);
    const id = await stopped(before);
    const gate = await openGate(before, id);
    await before.shutdown();
    const after = make(runner);
    expect(await after.answerEscalations(new Date(gate.createdAt.getTime() + 4 * MIN))).toBe(0);
    expect(await after.answerEscalations(new Date(gate.createdAt.getTime() + 5 * MIN + 1_000))).toBe(1);
    expect(ran).toHaveLength(2);
  });

  it("is off when luna.yaml says 0", async () => {
    const p = make(stops(flaky).runner, { auto_after_minutes: 0 });
    const id = await stopped(p);
    expect(await p.answerEscalations(new Date(Date.now() + 1000 * MIN))).toBe(0);
    expect((await p.get(id)).state).toBe("escalated");
  });
});

describe("what the machine never grants", () => {
  const person = (name: string, detail: Record<string, unknown>) =>
    it(`leaves ${name} for a person, and the gate says why`, async () => {
      const p = make(stops((n) => ({ ...detail, reason: `${String(detail.reason)} (${n})` })).runner);
      const id = await stopped(p);
      const gate = await openGate(p, id);
      expect(gate.requested.auto).toBeNull();
      expect(gate.requested.autoOff).toMatch(/\S/);
      expect(await p.answerEscalations(new Date(gate.createdAt.getTime() + 10_000 * MIN))).toBe(0);
      expect((await p.get(id)).state).toBe("escalated");
      expect((await openGate(p, id)).id).toBe(gate.id);
    });
  person("a spent design budget", { escalation: "design_budget", escalationFact: "design_budget", reason: "the design budget is spent" });
  person("a card too big for its engine", { escalation: "too_complex", reason: "this needs more than one session" });
  person("a branch that moved after the evidence", { escalation: "head_moved", headMoved: true, reason: "the head moved" });
  person("an environment that waiting cannot fix: a missing credential", { escalation: "env_broken", envBroken: true, step: "secrets", reason: "the secret NAME is missing" });
  person("an install a lockfile broke", { escalation: "env_broken", envBroken: true, step: "install", reason: "install failed", logTail: "YN0028 the lockfile would have been modified" });
  person("a check switched off in place", { escalation: "undeclared_scope", reason: "test or check switched off in place (lint config)" });

  it("leaves the Build run cap for a person: more runs are a grant", async () => {
    let failures = 0;
    const p = make(async () => ({ outcome: "fail" as const, detail: { error: `a different failure ${failures++}` } }));
    const id = await stopped(p);
    const gate = await openGate(p, id);
    expect(gate.requested.autoOff).toMatch(/runs/);
    expect(await p.answerEscalations(new Date(gate.createdAt.getTime() + 10_000 * MIN))).toBe(0);
  });

  it("leaves a stage a person aborted for a person", async () => {
    let reached = 0;
    const holding: StageRunner = ({ signal }) => (reached++, new Promise<StageResult>((resolve) => (signal.aborted ? resolve({ outcome: "fail" }) : signal.addEventListener("abort", () => resolve({ outcome: "fail" }), { once: true }))));
    const p = new TestPipeline(db, (stage: TaskState) => (stage === "implementing" ? holding : stubs.runnerFor(stage)), { hasConfig: () => true, policies: policiesWith() });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    await until(async () => (await p.get(task.id)).state === "awaiting_approval", "the plan gate");
    await p.decide(task.id, "approved");
    await until(async () => reached >= 1, "the implementer to start");
    await p.abort(task.id);
    const gate = await openGate(p, task.id);
    expect(gate.requested.autoOff).toMatch(/aborted|stopped/);
    expect(await p.answerEscalations(new Date(gate.createdAt.getTime() + 10_000 * MIN))).toBe(0);
    await p.shutdown();
  });

  it("is never a go-ahead past the scope guard: after a machine answer the next scope red escalates at once, as it would with no answer at all", async () => {
    const red = { outcome: "fail" as const, detail: { scopeRed: true, error: "scope check failed" }, findings: [{ path: "x.ts", line: 0, start_line: null, severity: "scope", title: "file outside the plan, not declared", body: "revert it", suggestion_code: null, confidence: 1 }] };
    const ran: number[] = [];
    const p = make(async () => (ran.push(1), red));
    const id = await stopped(p);
    expect(ran).toHaveLength(2);
    const gate = await openGate(p, id);
    expect(gate.requested.escalation).toBe("undeclared_scope");
    expect(gate.requested.auto).toMatchObject({ action: "suggestion" });
    expect((gate.requested.options as string[])[0]).toMatch(/Do not revert changes that were on the branch before this run/);
    expect(await p.answerEscalations(new Date(gate.createdAt.getTime() + 6 * MIN))).toBe(1);
    // A person's approve gave the next run a fix pass (two runs); the machine's gives it none (one run, and the gate again).
    expect(ran).toHaveLength(3);
    expect((await p.get(id)).state).toBe("escalated");
  });

  it("never raises a budget: a machine answer logs no budget reset", async () => {
    const p = make(stops(flaky).runner);
    const id = await stopped(p);
    const gate = await openGate(p, id);
    await p.answerEscalations(new Date(gate.createdAt.getTime() + 6 * MIN));
    expect((await p.events(id)).filter((e) => e.kind === "build.budget_reset" || e.kind === "design.budget_reset")).toEqual([]);
  });

  it("is never applied to a gate that is not an escalation: not the plan, the tests, the design, the setup or Ship", async () => {
    const p = make(stops(flaky).runner);
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    const gate = (await p.approvals(task.id)).find((a) => a.kind === "awaiting_approval" && a.decision === null)!;
    // Even a plan gate that somehow carries an automatic answer, due long ago, is left alone.
    await new PgTaskStore(db).withTaskLock(task.id, (_task, tx) => tx.updateApprovalRequested(gate, { ...gate.requested, auto: { at: new Date(0).toISOString(), action: "retry", attempt: 1, of: 2 } }));
    expect(await p.answerEscalations(new Date(Date.now() + 10_000 * MIN))).toBe(0);
    expect(await p.answerEscalation(task.id, gate.id, new Date(Date.now() + 10_000 * MIN))).toBe(false);
    expect((await p.get(task.id)).state).toBe("awaiting_approval");
    // A card at the ship gate: the same.
    const shipping = make(async () => ({ outcome: "pass" as const }));
    const ship = await shipping.createTask({ title: "Ship it" });
    await shipping.start(ship.id);
    const atShip = await shipping.decide(ship.id, "approved");
    expect(atShip.state).toBe("awaiting_ship");
    expect(await shipping.answerEscalations(new Date(Date.now() + 10_000 * MIN))).toBe(0);
    expect((await shipping.get(ship.id)).state).toBe("awaiting_ship");
  });
});

describe("the gate that opens for a stop", () => {
  it("replaces git's raw progress lines with the conflicting files, on the gate, the card and the event", async () => {
    const progress = "Rebasing (1/24)\rRebasing (2/24)\rRebasing (24/24)\r";
    const p = make(stops(() => ({ escalation: "merge_conflict", escalationFact: "merge_conflict", reason: progress, conflicts: ["src/a.ts", "src/b.ts"] })).runner);
    const id = await stopped(p);
    const gate = await openGate(p, id);
    const expected = "The ui-designer's commits conflict with the implementer's in src/a.ts, src/b.ts.";
    expect(gate.requested.reason).toBe(expected);
    expect((await p.get(id)).reason).toBe(expected);
    const moved = (await p.events(id)).findLast((e) => e.kind === "transition" && e.payload.to === "escalated");
    expect(moved?.payload.reason).toBe(expected);
    // A person merges the helper's commits: the machine suggests nothing for this stop.
    expect(gate.requested.options).toEqual([]);
  });
});

describe("the record at the ship gate", () => {
  it("lists the automatic answers, one line each: what stopped and what the machine did", async () => {
    stubs.plan("implementing", { outcome: "escalated", detail: { escalation: "flaky_tests", reason: "the upload test failed once" } });
    const p = make(async (context) => stubs.runnerFor("implementing")(context));
    const id = await stopped(p);
    const gate = await openGate(p, id);
    await p.answerEscalations(new Date(gate.createdAt.getTime() + 6 * MIN));
    const ship = (await p.approvals(id)).find((a) => a.kind === "awaiting_ship" && a.decision === null)!;
    const suggestion = (gate.requested.options as string[])[0]!;
    expect(ship.requested.autoAnswers).toMatchObject({ count: 1, lines: [expect.stringContaining("the upload test failed once")] });
    expect((ship.requested.autoAnswers as { lines: string[] }).lines[0]).toContain(suggestion);
  });

  it("adds nothing when the machine answered nothing", async () => {
    const p = make(async () => ({ outcome: "pass" as const }));
    const task = await p.createTask({ title: "Ship it" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    const ship = (await p.approvals(task.id)).find((a) => a.kind === "awaiting_ship" && a.decision === null)!;
    expect(ship.requested).not.toHaveProperty("autoAnswers");
  });
});
