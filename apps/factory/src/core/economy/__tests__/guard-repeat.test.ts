// The repeat stop: the same failure again and again on one slice stops the run by itself, with no envelope and in record mode.
import { EconomyGuardEvent, LOOP_STUCK, type GuardInput, type RunEvent } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { LoopGuard } from "../guard.ts";

const RECORD: GuardInput = { mode: "record", judge: false, envelope: null, judgeConfidence: 0.7, redirects: 1, backstopMult: 2.5, repeatStop: 3 };
const SAME = "aaaaaaaaaa";
const BASH = { tool: "bash", target: "pnpm test web/cart.test.ts" };
const fail = (failure = SAME, labels: string[] = ["web/cart.test.ts"]) => ({ failure, errorClass: "AssertionError", labels });
const setup = (input: Partial<GuardInput> = {}) => {
  const events: RunEvent[] = [];
  return { guard: new LoopGuard({ ...RECORD, ...input }, (e) => events.push(e)), events };
};

describe("the repeat stop", () => {
  it("stops the run at the Nth time the same failure shows on a slice, with no envelope and in record mode, saying which tests it was", () => {
    const { guard, events } = setup();
    expect(guard.fold(fail(), BASH).kind).toBe("none");
    expect(guard.fold(fail(), BASH).kind).toBe("none");
    const step = guard.fold(fail(), BASH);
    expect(step).toMatchObject({ kind: "stop", reason: expect.stringContaining(LOOP_STUCK) });
    const stop = events.find((e) => e.kind === "economy.guard" && e.payload.action === "stop")!;
    expect(EconomyGuardEvent.parse(stop.payload)).toMatchObject({ action: "stop", cause: "repeat", failure: SAME, calls: 3, tests: ["web/cart.test.ts"] });
  });

  it("goes on stopping once stopped", () => {
    const { guard } = setup();
    for (let i = 0; i < 3; i++) guard.fold(fail(), BASH);
    expect(guard.fold({}, { tool: "read", target: "a.ts" }).kind).toBe("stop");
  });

  it("does not count different failures together", () => {
    const { guard } = setup();
    const hashes = ["aaaaaaaaaa", "bbbbbbbbbb", "cccccccccc", "dddddddddd"];
    expect(hashes.map((h) => guard.fold(fail(h), BASH).kind)).toEqual(["none", "none", "none", "none"]);
  });

  it("starts counting again when a slice is committed or a test run passes: that is progress, not a loop", () => {
    const { guard } = setup();
    guard.fold(fail(), BASH);
    guard.fold(fail(), BASH);
    guard.fold({}, { tool: "mcp__luna__slice_set", target: '{"id":2,"status":"committed","commit":"abc1234"}' });
    expect(guard.fold(fail(), BASH).kind).toBe("none");
    expect(guard.fold(fail(), BASH).kind).toBe("none");
    guard.fold({ testsRan: true }, BASH);
    expect(guard.fold(fail(), BASH).kind).toBe("none");
    expect(guard.fold(fail(), BASH).kind).toBe("none");
    expect(guard.fold(fail(), BASH).kind).toBe("stop");
  });

  it("does not count one fingerprint across different commands: two packages that fail alike are not one loop", () => {
    const { guard } = setup({ repeatStop: 5 });
    const run = (target: string) => guard.fold(fail(), { tool: "bash", target }).kind;
    expect([
      run("pm workspace app vitest run src/calibration --reporter=dot"),
      run("pm workspace app vitest run src/calibration --reporter=dot --coverage.enabled=false"),
      run("pm workspace app vitest run src/calibration/useCases.test.ts --reporter=dot"),
      run("pm workspace app vitest run src/calibration/useCases.test.ts --reporter=dot"),
      run("pm workspace domain vitest run src/Calibration --reporter=dot"),
    ]).toEqual(["none", "none", "none", "none", "none"]);
  });

  it("counts the same command together whatever its flags, redirections and pipes", () => {
    const { guard } = setup();
    const run = (target: string) => guard.fold(fail(), { tool: "bash", target }).kind;
    expect([run("pm test web/cart.test.ts"), run("pm test web/cart.test.ts --bail 2>&1 | tail -20"), run("pm  test web/cart.test.ts --reporter=dot")]).toEqual(["none", "none", "stop"]);
  });

  it("starts counting again when a scenario is reported red: a test that fails as it should is progress", () => {
    const { guard } = setup();
    guard.fold(fail(), BASH);
    guard.fold(fail(), BASH);
    guard.fold({}, { tool: "mcp__luna__scenario_red", target: "S6" });
    expect(guard.fold(fail(), BASH).kind).toBe("none");
  });

  it("is off when repeatStop is 0 or absent, and then only records as before", () => {
    for (const repeatStop of [0, undefined]) {
      const { guard } = setup({ repeatStop });
      const kinds = Array.from({ length: 30 }, () => guard.fold(fail(), BASH).kind);
      expect(kinds.every((k) => k === "none")).toBe(true);
    }
  });

  it("lists no more than five test files, and none when the runs named none", () => {
    const { guard, events } = setup({ repeatStop: 2 });
    guard.fold(fail(SAME, ["a.test.ts", "b.test.ts", "c.test.ts", "d.test.ts", "e.test.ts"]), BASH);
    guard.fold(fail(SAME, ["f.test.ts"]), BASH);
    const stopOf = (list: RunEvent[]) => list.find((e) => e.kind === "economy.guard" && e.payload.action === "stop")!.payload as Record<string, unknown>;
    expect((stopOf(events).tests as string[]).length).toBeLessThanOrEqual(5);
    const bare = setup({ repeatStop: 2 });
    bare.guard.fold({ failure: SAME, errorClass: "Error" }, BASH);
    bare.guard.fold({ failure: SAME, errorClass: "Error" }, BASH);
    expect(stopOf(bare.events)).not.toHaveProperty("tests");
  });
});
