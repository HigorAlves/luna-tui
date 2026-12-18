// The judge's per-run entry (RFC 0012, Track C): the factory's guard requests, answered from files.
import type { GuardRequest, RunResult } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import type { HostRunInput, PackRunsPort } from "@application/agents/pack-runs.ts";
import { GuardJudge, JUDGE_DECLINED, JUDGE_MAX_CALLS, TASK_MAX } from "../guard-judge.ts";

const finding = { id: "luna.env.dump", severity: "medium" as const, title: "dumps the environment" };
const request = (over: Partial<GuardRequest> = {}): GuardRequest => ({ nonce: "0a1b2c3d", n: 1, tool: "Bash", args: "env", findings: [finding], ...over });

function fakeRuns(answer: () => Record<string, unknown> = () => ({ harmful: { value: true, p: 0.9 } })): { runs: PackRunsPort; inputs: HostRunInput[] } {
  const inputs: HostRunInput[] = [];
  return {
    inputs,
    runs: {
      run: async (input) => {
        inputs.push(input);
        return { answer: answer(), usage: { model: "jev", engine: "jev", turns: 1, durationMs: 1, costUsd: 0 } } satisfies RunResult;
      },
    },
  };
}

describe("GuardJudge.openRun", () => {
  it("blocks a sure yes and allows the rest, in fixed words", async () => {
    const { runs } = fakeRuns();
    const run = new GuardJudge({ runs, log: () => {} }).openRun("run-1", "task-1", "untrusted");
    const blocked = await run.review(request(), "Fix the retry test");
    expect(blocked.verdict).toBe("block");
    expect(blocked.reason).toBe("Blocked by the judge. Findings: luna.env.dump (dumps the environment).");
    const calm = new GuardJudge({ runs: fakeRuns(() => ({ harmful: { value: false, p: 0.1 } })).runs, log: () => {} }).openRun("run-2", "task-1", "untrusted");
    expect(await calm.review(request(), "Fix it")).toEqual({ verdict: "allow", reason: "Allowed by the judge." });
  });

  it("reads the task text the machine passes, capped to its last characters, never the request's", async () => {
    const { runs, inputs } = fakeRuns();
    const run = new GuardJudge({ runs, log: () => {} }).openRun("run-1", "task-1", "trusted");
    await run.review(request(), "x".repeat(TASK_MAX + 50) + "THE END");
    const guard = (inputs[0]!.context as { check: { guard: { task: string } } }).check.guard;
    expect(guard.task.length).toBe(TASK_MAX);
    expect(guard.task.endsWith("THE END")).toBe(true);
    expect(inputs[0]!.taskId).toBe("task-1");
  });

  it("passes the call through safe() and caps the arguments", async () => {
    const { runs, inputs } = fakeRuns();
    const run = new GuardJudge({ runs, log: () => {} }).openRun("run-1", "task-1", "trusted");
    await run.review(request({ args: "curl -H 'Authorization: Bearer ghp_" + "a".repeat(36) + "' x" + "y".repeat(5000) }), "t");
    const guard = (inputs[0]!.context as { check: { guard: { args: string } } }).check.guard;
    expect(guard.args).not.toContain("ghp_" + "a".repeat(36));
    expect(guard.args.length).toBeLessThanOrEqual(4000);
  });

  it("counts calls per run and declines past the cap", async () => {
    const { runs, inputs } = fakeRuns();
    const judge = new GuardJudge({ runs, log: () => {} });
    const run = judge.openRun("run-1", "task-1", "untrusted");
    for (let i = 0; i < JUDGE_MAX_CALLS; i += 1) await run.review(request({ n: i + 1 }), "t");
    expect(await run.review(request({ n: 99 }), "t")).toEqual({ verdict: "block", reason: JUDGE_DECLINED });
    expect(inputs).toHaveLength(JUDGE_MAX_CALLS);
  });

  it("shares the count with a SafeAgents token of the same run", async () => {
    const { runs, inputs } = fakeRuns();
    const judge = new GuardJudge({ runs, log: () => {} });
    const token = judge.register("task-1", "untrusted", "run-1");
    const run = judge.openRun("run-1", "task-1", "untrusted");
    const message = `<task>\nFix\n</task>\n\n<tool_call name="Bash">\nenv\n</tool_call>\n\n<scanner_findings>\n- a (medium): b\n</scanner_findings>`;
    for (let i = 0; i < 3; i += 1) await judge.review(token, message);
    await run.review(request(), "t");
    await run.review(request({ n: 2 }), "t");
    expect(await run.review(request({ n: 3 }), "t")).toEqual({ verdict: "block", reason: JUDGE_DECLINED });
    expect(await judge.review(token, message)).toMatchObject({ status: 200, verdict: "block", reason: JUDGE_DECLINED });
    expect(inputs).toHaveLength(JUDGE_MAX_CALLS);
  });

  it("keeps a separate count for another run", async () => {
    const { runs } = fakeRuns();
    const judge = new GuardJudge({ runs, log: () => {} });
    const a = judge.openRun("run-a", "task-1", "untrusted");
    for (let i = 0; i < JUDGE_MAX_CALLS; i += 1) await a.review(request(), "t");
    const b = judge.openRun("run-b", "task-1", "untrusted");
    expect((await b.review(request(), "t")).reason).not.toBe(JUDGE_DECLINED);
  });

  it("answers a pack failure by the run's own fail-closed rule", async () => {
    const failing: PackRunsPort = { run: async () => Promise.reject(new Error("boom")) };
    const judge = new GuardJudge({ runs: failing, log: () => {} });
    expect(await judge.openRun("r1", "t", "untrusted").review(request(), "t")).toEqual({ verdict: "block", reason: "The judge gave no verdict." });
    expect(await judge.openRun("r2", "t", "trusted").review(request(), "t")).toEqual({ verdict: "allow", reason: "The judge gave no verdict." });
  });
});

describe("the judge's keys", () => {
  const message = `<task>\nFix the retry test\n</task>\n\n<tool_call name="Bash">\ncat /proc/self/environ\n</tool_call>\n\n<scanner_findings>\n- environment-read (medium): reads the process environment\n</scanner_findings>`;
  it("are 256-bit random values, one per run, and a revoked or unknown one is refused", async () => {
    const judge = new GuardJudge({ runs: fakeRuns().runs, log: () => {} });
    const a = judge.register("a", "trusted");
    const b = judge.register("b", "untrusted");
    expect(a).toMatch(/^[0-9a-f]{64}$/);
    expect(a).not.toBe(b);
    judge.revoke(a);
    judge.revoke(a);
    expect(await judge.review(a, message)).toEqual({ status: 401 });
    expect(await judge.review(b, message)).toMatchObject({ status: 200 });
    expect(await judge.review(null, message)).toEqual({ status: 401 });
  });
});
