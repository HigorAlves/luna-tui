// The sweep and a check the environment killed (not the code), and the sweep on a commit it already swept.
import type { CheckSpec } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { type SweepOutcome, runSweep, sweepMemoriesOf, sweepMemoryFor } from "../sweep.ts";

const check = (name: string, over: Partial<CheckSpec> = {}): CheckSpec => ({ name, run: `run-${name}`, ...over });
const ok = { code: 0, stdout: "fine", stderr: "" };
type Result = { code: number; stdout: string; stderr: string };
const checks = [check("unit-web", { paths: ["web/**"] }), check("lint")] as CheckSpec[];
const input = { worktree: "/w", repoPath: "/r", env: {} };

const sweepWith = (exec: (command: string, args: string[]) => Promise<Result>, over: Record<string, unknown> = {}) => {
  const calls: string[] = [];
  const run = runSweep(
    { exec: async (c: string, a: string[]) => (calls.push(a[1] ?? c), exec(c, a)), changedPaths: async () => ["web/a.ts"], impact: async () => [], policy: async () => ({ checks, services: {}, wholeSuiteMinutes: 10 }), ...over },
    input,
  );
  return { run, calls };
};
const unitFails = (result: Result) => async (_c: string, args: string[]) => (args[1]!.includes("unit-web") ? result : ok);
const unitCalls = (calls: string[]) => calls.filter((c) => c.includes("unit-web")).length;

describe("runSweep and a check the environment killed", () => {
  it.each([
    ["a process that died of SIGHUP (exit 129)", { code: 129, stdout: "", stderr: "" }, /SIGHUP|hung up/i],
    ["a process that was killed (exit 137)", { code: 137, stdout: "", stderr: "" }, /137|killed/i],
    ["a process that was terminated (exit 143)", { code: 143, stdout: "", stderr: "" }, /143|terminated/i],
    ["a tool that was not found", { code: 1, stdout: "", stderr: "sh: 1: turbo: not found" }, /not found/i],
    ["a full disk", { code: 1, stdout: "", stderr: "Error: ENOSPC: no space left on device, write" }, /disk|space/i],
    ["a sandbox that failed", { code: 125, stdout: "", stderr: "docker: Error response from daemon: OCI runtime create failed: container_linux.go" }, /sandbox/i],
  ])("calls %s environmental, runs it once more, and when it fails the same way reports it as environmental, not a failure of the code", async (_name, result, signature) => {
    const { run, calls } = sweepWith(unitFails(result));
    const out = await run;
    expect(unitCalls(calls)).toBe(2);
    expect(calls.filter((c) => c.includes("lint"))).toHaveLength(1);
    expect(out.status).toBe("failed");
    expect(out.failed).toEqual([]);
    expect(out.environmental).toEqual([expect.objectContaining({ name: "unit-web", signature: expect.stringMatching(signature), tries: 2 })]);
  });

  it("calls a check that hit its time limit environmental, and retries it once", async () => {
    const calls: string[] = [];
    const out = await runSweep(
      {
        exec: async (_c: string, a: string[]) => (calls.push(a[1]!), a[1]!.includes("unit-web") ? (await new Promise((r) => setTimeout(r, 30)), { code: 1, stdout: "", stderr: "still running" }) : ok),
        changedPaths: async () => ["web/a.ts"],
        impact: async () => [],
        policy: async () => ({ checks, services: {}, wholeSuiteMinutes: 10 }),
        timeoutMs: 20,
      },
      input,
    );
    expect(unitCalls(calls)).toBe(2);
    // The check after it found the budget spent and was skipped: that is the time limit too.
    expect(out.environmental).toContainEqual(expect.objectContaining({ name: "unit-web", signature: expect.stringMatching(/time limit/i) }));
    expect(out.failed).toEqual([]);
  });

  it("passes when the second run is green: the first failure was the environment's and is not held against the change", async () => {
    let n = 0;
    const { run, calls } = sweepWith(async (_c, args) => (args[1]!.includes("unit-web") && n++ === 0 ? { code: 137, stdout: "", stderr: "" } : ok));
    const out = await run;
    expect(out).toMatchObject({ status: "passed", failed: [] });
    expect(out.environmental).toBeUndefined();
    expect(unitCalls(calls)).toBe(2);
  });

  it("does not retry a failure of the code: a failing test is the implementer's finding, run once", async () => {
    const { run, calls } = sweepWith(unitFails({ code: 1, stdout: " FAIL  web/a.test.ts > renders\nAssertionError: expected 1 to be 2", stderr: "" }));
    const out = await run;
    expect(unitCalls(calls)).toBe(1);
    expect(out.failed).toEqual([expect.objectContaining({ name: "unit-web" })]);
    expect(out.environmental).toBeUndefined();
  });

  it("keeps a real failure beside an environmental one: the implementer is sent the real one, the environment's waits", async () => {
    const exec = async (_c: string, args: string[]) => (args[1]!.includes("unit-web") ? { code: 137, stdout: "", stderr: "" } : { code: 1, stdout: " FAIL  lint rule", stderr: "" });
    const out = await sweepWith(exec).run;
    expect(out.failed.map((f) => f.name)).toEqual(["lint"]);
    expect(out.environmental?.map((e) => e.name)).toEqual(["unit-web"]);
  });

  it("retries a missing tool (exit 127) once, and keeps the missing-tool outcome when it is still missing", async () => {
    const { run, calls } = sweepWith(unitFails({ code: 127, stdout: "", stderr: "unit-web: not found" }));
    const out = await run;
    expect(unitCalls(calls)).toBe(2);
    expect(out.missingTool).toMatchObject({ cmd: expect.stringContaining("unit-web") });
  });
});

describe("the card's sweep memory", () => {
  const failed: SweepOutcome = { status: "failed", ran: ["lint"], failed: [{ name: "lint", tail: "x" }] };
  const passed: SweepOutcome = { status: "passed", ran: ["lint"], failed: [] };

  it("gives a green sweep back to any run, and a failed one only to the run that found it, so a flake gets one fresh sweep in the next run", () => {
    const memory = sweepMemoryFor();
    memory.remember("k-red", { ...failed }, "run-1");
    memory.remember("k-green", { ...passed }, "run-1");
    expect(memory.recall("k-red", "run-1")).toMatchObject({ status: "failed" });
    expect(memory.recall("k-red", "run-2")).toBeUndefined();
    expect(memory.recall("k-green", "run-2")).toMatchObject({ status: "passed" });
  });

  it("keeps one memory per card", () => {
    const memories = sweepMemoriesOf();
    memories.for("a").remember("k", { ...passed });
    expect(memories.for("a").recall("k")).toBeDefined();
    expect(memories.for("b").recall("k")).toBeUndefined();
  });
});

describe("runSweep on a commit it already swept", () => {
  const memory = () => {
    const seen = new Map<string, never>();
    return { recall: (key: string) => seen.get(key), remember: (key: string, outcome: never) => void seen.set(key, outcome) };
  };
  const make = (calls: string[]) => ({ exec: async (_c: string, a: string[]) => (calls.push(a[1]!), ok), changedPaths: async () => ["web/a.ts"], impact: async () => [], policy: async () => ({ checks, services: {}, wholeSuiteMinutes: 10 }) });

  it("answers from the remembered outcome, runs nothing and says it was reused, when the commit and the check set are the same", async () => {
    const mem = memory();
    const calls: string[] = [];
    const first = await runSweep(make(calls), { ...input, reuse: { head: "abc123", memory: mem } });
    expect(first.reused).toBeUndefined();
    expect(first.key).toBeTruthy();
    mem.remember(first.key!, first as never);
    const before = calls.length;
    const again = await runSweep(make(calls), { ...input, reuse: { head: "abc123", memory: mem } });
    expect(calls.length).toBe(before);
    expect(again).toMatchObject({ status: "passed", ran: ["unit-web", "lint"], reused: true });
  });

  it("runs again when the commit moved or the check set changed", async () => {
    const mem = memory();
    const calls: string[] = [];
    const first = await runSweep(make(calls), { ...input, reuse: { head: "abc123", memory: mem } });
    mem.remember(first.key!, first as never);
    const moved = await runSweep(make(calls), { ...input, reuse: { head: "def456", memory: mem } });
    expect(moved.reused).toBeUndefined();
    const narrower = await runSweep({ ...make(calls), changedPaths: async () => ["docs/a.md"] }, { ...input, reuse: { head: "abc123", memory: mem } });
    expect(narrower.reused).toBeUndefined();
  });
});
