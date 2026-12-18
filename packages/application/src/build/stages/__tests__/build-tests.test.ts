import type { CheckContext, PlanContext } from "@hardness/contracts";
import { RIGHT_REASON_PROBLEM } from "@hardness/domain/build";
import type { Learned } from "@application/agents/decision-truth.ts";
import { beforeEach, describe, expect, it } from "vitest";

import type { ApprovalRow } from "@hardness/domain/tasks";
import type { StageContext, StageResult } from "@application/shared/ports.ts";
import { type BuildTestsDeps, buildTestsStep } from "../build-tests.ts";
import type { SweepOutcome } from "@application/verify/stages/sweep.ts";

const gate = (requested: Record<string, unknown>): ApprovalRow =>
  ({ id: "a", taskId: "t", kind: "awaiting_approval", requested, decision: "approved", reason: null, response: null, createdAt: new Date(0), decidedAt: new Date(0) }) as ApprovalRow;
const plan4 = () => gate({ brief: "b", criteria: ["c1"], slices: [], cases: ["one", "two", "three", "four"].map((title) => ({ title, criterion: "c1", approach: "a" })) });
const v1 = gate({ brief: "b", criteria: ["c1"], slices: [], cases: [{ title: "one", criterion: "c1", approach: "a" }, { title: "two", criterion: "c1", approach: "b" }] });
const v2 = gate({
  plan: { goal: "g", steps: [], acceptance_criteria: [{ id: "C1", text: "c1" }], out_of_scope: [], assumptions: [], rollback: "r", version: 3 },
  cases: [{ id: "S1", title: "one", criterion: "c1", criterion_ref: "C1", approach: "a" }],
});
const context = (approvals: ApprovalRow[], over: Record<string, unknown> = {}): StageContext =>
  ({ task: { id: "abcdef12-0000", route: "feature", repoPath: "/r", worktreePath: "/w" }, stage: "implementing", attempt: 1, runId: "r1", approvals, signal: new AbortController().signal, ...over }) as unknown as StageContext;

const tagged = (...ids: string[]) => ({ nameStatus: "A\tweb/cart.test.ts", diff: ["diff --git a/web/cart.test.ts b/web/cart.test.ts", "--- /dev/null", "+++ b/web/cart.test.ts", "@@ -0,0 +1 @@", ...ids.map((id) => `+it("x @scenario:${id}", () => {})`)].join("\n") });

/** Fakes: the writer leaves the next queued working tree; the git calls and the implementer are recorded in order. */
const allRed = { S1: "FAIL: cart.export is not a function", S2: "FAIL: cart.total is not a function" };
const sweeps: SweepOutcome[] = [];
// The queue is module state: a test that leaves entries must not feed the next one.
beforeEach(() => {
  sweeps.length = 0;
});
function fakes(trees: Array<{ nameStatus: string; diff: string }>, over: Partial<BuildTestsDeps> = {}, reds: Array<Record<string, string>> = [allRed]) {
  const calls: string[] = [];
  const bases: Array<string> = [];
  let headValue = "base0";
  const headNow = () => headValue;
  const reviews: Array<string[] | undefined> = [];
  const quotes: Array<string[] | undefined> = [];
  const implemented: Array<{ scenarioTests?: { scenario: string; file: string }[]; testsFiles?: string[] }> = [];
  let tree = trees[0]!;
  let commit: { subject: string; body: string } | null = null;
  const deps: BuildTestsDeps = {
    implement: async (_c, extra) => {
      calls.push("implement");
      implemented.push(extra);
      return { outcome: "pass" } as StageResult;
    },
    sweep: async () => {
      calls.push("sweep");
      return sweeps.length ? sweeps.shift()! : { status: "passed", ran: ["lint"], failed: [] };
    },
    runWriter: async (_c, extra: { plan?: PlanContext }) => {
      calls.push("writer");
      reviews.push(extra.plan?.fixes);
      quotes.push(extra.plan?.review);
      tree = trees[Math.min(reviews.length - 1, trees.length - 1)]!;
      return { outcome: "pass", workspace: { branch: "task/x", worktreePath: "/w" }, run: { inputCommit: "base0" }, detail: { scenarioReds: reds[Math.min(reviews.length - 1, reds.length - 1)] } };
    },
    judgeRed: async () => ({ verdict: "proceed", problems: [] }),
    checkpoint: async (_c, _where, follows) => void calls.push(`checkpoint:${follows}`),
    holdout: async () => false,
    git: {
      head: async () => headNow(),
      pending: async (_w, base) => (bases.push(base), tree),
      commit: async (_p, subject, body) => {
        calls.push("commit");
        commit = { subject, body };
        return "abc1234";
      },
      reset: async () => void calls.push("discard"),
      readCommit: async () => null,
      branch: async () => "task/x",
    },
    ...over,
  };
  return { deps, calls, reviews, quotes, implemented, bases, moveHead: (sha: string) => void (headValue = sha), commit: () => commit };
}

describe("the red check, per scenario", () => {
  const emitted = () => {
    const rows: Array<[string, Record<string, unknown>]> = [];
    return { rows, emit: async (kind: string, payload: Record<string, unknown>) => void rows.push([kind, payload]) };
  };

  it("asks red_check about each scenario with the fact that its tagged test exists and the writer's failing output, and puts a scenario.red row with the id on the stream", async () => {
    const asked: unknown[] = [];
    const f = fakes([tagged("S1", "S2")], { judgeRed: async (check) => (asked.push(check), { verdict: "proceed", problems: [] }) });
    const e = emitted();
    await buildTestsStep(f.deps)(context([v1], { emit: e.emit }));
    expect(asked).toMatchObject([
      { kind: "red", scenario: { id: "S1" }, exists: true, output: allRed.S1 },
      { kind: "red", scenario: { id: "S2" }, exists: true, output: allRed.S2 },
    ]);
    expect(e.rows.filter(([k]) => k === "scenario.red")).toEqual([["scenario.red", { scenario: "S1" }], ["scenario.red", { scenario: "S2" }]]);
    expect(f.calls).toEqual(["writer", "commit", "checkpoint:red", "implement", "sweep"]);
  });

  it("sends the writer back with the problems of a scenario whose test two askings say fails for the wrong reason", async () => {
    let n = 0;
    const f = fakes([tagged("S1", "S2")], { judgeRed: async (c) => (c.scenario?.id === "S2" && n++ < 2 ? { verdict: "flag", problems: ["the test fails on an import"] } : { verdict: "proceed", problems: [] }) });
    await buildTestsStep(f.deps)(context([v1]));
    expect(f.calls).toEqual(["writer", "writer", "commit", "checkpoint:red", "implement", "sweep"]);
    expect(f.reviews[1]!.join(" ")).toMatch(/S2.*import/);
  });

  it("does not send the writer back for one stray no: the judge is asked again and the majority stands", async () => {
    const asked: string[] = [];
    let n = 0;
    const f = fakes([tagged("S1", "S2")], { judgeRed: async (c) => (asked.push(c.scenario!.id), c.scenario?.id === "S2" && n++ === 0 ? { verdict: "flag", problems: ["the test fails on an import"] } : { verdict: "proceed", problems: [] }) });
    const e = emitted();
    await buildTestsStep(f.deps)({ ...context([v1]), emit: e.emit } as never);
    expect(f.calls).toEqual(["writer", "commit", "checkpoint:red", "implement", "sweep"]);
    expect(asked.filter((id) => id === "S2")).toHaveLength(3);
    expect(asked.filter((id) => id === "S1")).toHaveLength(1);
    expect(e.rows).toContainEqual(["scenario.red_check", expect.objectContaining({ scenario: "S2", verdict: "proceed", asked: 3, flagged: 1 })]);
  });

  it("puts each scenario's verdict on the stream, and on the escalation when the step gives up", async () => {
    const f = fakes([tagged("S1", "S2")], { judgeRed: async (c) => (c.scenario?.id === "S2" ? { verdict: "flag", problems: ["the test fails on an import"] } : { verdict: "proceed", problems: [] }) });
    const e = emitted();
    const result = await buildTestsStep(f.deps)({ ...context([v1]), emit: e.emit } as never);
    expect(e.rows.filter(([k]) => k === "scenario.red_check").map(([, p]) => [p.scenario, p.verdict, p.asked, p.flagged])).toEqual(expect.arrayContaining([["S1", "proceed", 1, 0], ["S2", "flag", 2, 2]]));
    expect(result).toMatchObject({ outcome: "escalated", detail: { testsStep: { status: "failed", redChecks: [{ scenario: "S1", verdict: "proceed" }, { scenario: "S2", verdict: "flag" }] } } });
  });

  it("gives the judge the test's source, read by the machine, beside the writer's report", async () => {
    const seen: Array<string | undefined> = [];
    const f = fakes([tagged("S1")], {
      readTest: async (_w, file, id) => `// ${file} ${id}\nit("x", () => {});`,
      judgeRed: async (c) => (seen.push(c.test), { verdict: "proceed", problems: [] }),
    });
    await buildTestsStep(f.deps)(context([v2]));
    expect(seen).toEqual([expect.stringContaining("it(\"x\"")]);
  });

  it("asks without the source when it cannot be read", async () => {
    const seen: Array<string | undefined> = [];
    const f = fakes([tagged("S1")], { readTest: async () => Promise.reject(new Error("EISDIR")), judgeRed: async (c) => (seen.push(c.test), { verdict: "proceed", problems: [] }) });
    await buildTestsStep(f.deps)(context([v2]));
    expect(seen).toEqual([undefined]);
  });

  it("sends the writer back for a scenario with no red reported, twice at most, and escalates the third time", async () => {
    const f = fakes([tagged("S1", "S2")], {}, [{ S1: "FAIL" }]);
    const result = await buildTestsStep(f.deps)(context([v1]));
    expect(f.calls).toEqual(["writer", "writer", "writer", "discard"]);
    expect(f.reviews[1]!.join(" ")).toMatch(/S2.*red/);
    expect(result).toMatchObject({ outcome: "escalated", detail: { escalation: "other", reason: expect.stringMatching(/S2/) } });
  });

  it("does not block on a check that did not answer: skipped is flagged on the step", async () => {
    const f = fakes([tagged("S1")], { judgeRed: async () => ({ verdict: "skipped", problems: [] }) });
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(f.calls).toEqual(["writer", "commit", "checkpoint:red", "implement", "sweep"]);
    expect(result.detail).toMatchObject({ testsStep: { status: "committed", redCheck: "skipped" } });
  });
});

describe("Rust's inline tests", () => {
  const rustTree = (outside = false) => ({
    nameStatus: "M\tboard/src/ui.rs\nA\tboard/tests/extra.rs",
    diff: [
      "diff --git a/board/src/ui.rs b/board/src/ui.rs",
      "--- a/board/src/ui.rs",
      "+++ b/board/src/ui.rs",
      ...(outside ? ["@@ -20,0 +20 @@", "+fn sneaky() {}"] : []),
      "@@ -100,0 +101,5 @@",
      "+#[cfg(test)]",
      "+mod tests {",
      "+    // @scenario:S1",
      "+    // @scenario:S2",
      "+}",
      "diff --git a/board/tests/extra.rs b/board/tests/extra.rs",
      "--- /dev/null",
      "+++ b/board/tests/extra.rs",
      "@@ -0,0 +1 @@",
      "+// helper",
    ].join("\n"),
    testRegions: { "board/src/ui.rs": [[101, 105]] as Array<[number, number]> },
  });

  it("writes the tests in the source file, commits them, and leaves that file to the implementer: it holds production code", async () => {
    const f = fakes([rustTree()]);
    const result = await buildTestsStep(f.deps)(context([v1]));
    expect(f.calls).toEqual(["writer", "commit", "checkpoint:red", "implement", "sweep"]);
    expect(f.implemented[0]!.scenarioTests).toEqual([{ scenario: "S1", file: "board/src/ui.rs" }, { scenario: "S2", file: "board/src/ui.rs" }]);
    // The test file beside it stays protected; the source file with inline tests does not.
    expect(f.implemented[0]!.testsFiles).toEqual(["board/tests/extra.rs"]);
    expect(result.detail).toMatchObject({ testsStep: { status: "committed" } });
  });

  it("sends the writer back when a line outside the test module was added", async () => {
    const f = fakes([rustTree(true), rustTree()]);
    await buildTestsStep(f.deps)(context([v1]));
    expect(f.calls).toEqual(["writer", "writer", "commit", "checkpoint:red", "implement", "sweep"]);
    expect(f.reviews[1]!.join(" ")).toMatch(/board\/src\/ui\.rs/);
  });
});

describe("a scenario that only runs one of the repo's commands", () => {
  const withCheck = gate({
    plan: { goal: "g", steps: [], acceptance_criteria: [{ id: "C1", text: "c1" }, { id: "C9", text: "site:test and site:lint are clean" }], out_of_scope: [], assumptions: [], rollback: "r", version: 3 },
    cases: [
      { id: "S1", title: "one", criterion: "c1", criterion_ref: "C1", approach: "a" },
      // S13 of the split-card ticket, as its plan wrote it.
      { id: "S13", title: "Both exit 0 with no warnings", criterion: null, criterion_ref: null, given: "The finished change", when: "pnpm site:test and pnpm site:lint run", then: "Both exit 0 with no warnings", approach: "a" },
    ],
  });

  it("needs no test: the step commits S1's and goes on, and says S13 is a check", async () => {
    const asked: string[] = [];
    const f = fakes([tagged("S1")], { repoCommands: async () => ["pnpm site:test"], judgeRed: async (c) => (asked.push(c.scenario!.id), { verdict: "proceed", problems: [] }) }, [{ S1: "FAIL: no part marker" }]);
    const result = await buildTestsStep(f.deps)(context([withCheck]));
    expect(f.calls).toEqual(["writer", "commit", "checkpoint:red", "implement", "sweep"]);
    expect(asked).toEqual(["S1"]);
    expect(result.detail).toMatchObject({ testsStep: { status: "committed", commandChecks: ["S13"] } });
  });

  it("does not show the writer the scenarios it asks no test for, and tells it their ids (FT-002): the command check and the browser scenario", async () => {
    const extras: Array<{ noTestScenarios?: string[]; machineChecks?: string[] }> = [];
    const f = fakes([tagged("S1")], { repoCommands: async () => ["pnpm site:test"] }, [{ S1: "FAIL: no part marker" }]);
    const writer = f.deps.runWriter;
    f.deps.runWriter = async (c, extra) => (extras.push(extra), writer(c, extra));
    await buildTestsStep(f.deps)(context([withCheck]));
    expect(extras[0]).toMatchObject({ noTestScenarios: ["S13"] });
    expect(extras[0]?.machineChecks).toEqual(["S13"]);
  });

  it("still asks for a test when the repo has no such command", async () => {
    const f = fakes([tagged("S1")], { repoCommands: async () => [] }, [{ S1: "FAIL" }]);
    const result = await buildTestsStep(f.deps)(context([withCheck]));
    expect(result).toMatchObject({ outcome: "escalated", detail: { reason: expect.stringMatching(/S13/) } });
  });
});

describe("a plan that only rewrites documentation", () => {
  const docsPlan = gate({
    plan: { goal: "g", steps: [{ title: "Rewrite the READMEs", est_loc: 40, touchpoints: ["board/README.md", "docs/README.md", "contracts/src/readme-ste.test.ts"], acceptance: ["short sentences"] }], acceptance_criteria: [{ id: "C1", text: "c1" }], out_of_scope: [], assumptions: [], rollback: "r", version: 3 },
    cases: [{ id: "S1", title: "No sentence over 25 words", criterion: "c1", criterion_ref: "C1", approach: "count the words" }],
  });

  it("runs the implementer without the tests step: no failing test is written for prose, and nothing is locked", async () => {
    const f = fakes([tagged("S1")]);
    const result = await buildTestsStep(f.deps)(context([docsPlan]));
    expect(f.calls).toEqual(["implement", "sweep"]);
    expect(f.implemented[0]).toEqual({});
    expect(result.detail).toMatchObject({ testsStep: { status: "skipped", why: "docs_only" } });
  });

  it("unlocks a card whose tests step already committed: the scope still starts there, the tests are the change's to fix", async () => {
    const f = fakes([tagged("S1")]);
    const result = await buildTestsStep(f.deps)(context([docsPlan], { testsCommit: "a7aa421" }));
    expect(f.calls).toEqual(["implement", "sweep"]);
    expect(f.implemented[0]).toEqual({ scopeBase: "a7aa421" });
    expect(result.detail).toMatchObject({ testsStep: { status: "skipped", why: "docs_only", commit: "a7aa421", unlocked: true } });
  });

  it("still runs the tests step for a plan that touches code", async () => {
    const codePlan = gate({ ...JSON.parse(JSON.stringify(docsPlan.requested)), plan: { ...(docsPlan.requested.plan as object), steps: [{ title: "x", est_loc: 5, touchpoints: ["web/cart.ts", "docs/api.md"], acceptance: ["a"] }] } });
    const f = fakes([tagged("S1")], {}, [{ S1: "FAIL: cart.export is not a function" }]);
    await buildTestsStep(f.deps)(context([codePlan]));
    expect(f.calls[0]).toBe("writer");
  });
});

describe("scenarios no red test can be written for (the site card)", () => {
  const sitePlan = gate({
    plan: { goal: "g", steps: [{ title: "x", est_loc: 50, touchpoints: ["site/src/content/landing.ts"], acceptance: ["a"] }], acceptance_criteria: [{ id: "C1", text: "c1" }], out_of_scope: [], assumptions: [], rollback: "r", version: 3 },
    cases: [
      { id: "S1", title: "one", criterion: "c1", criterion_ref: "C1", approach: "a" },
      { id: "S14", title: "No dependency is added", criterion: "c1", criterion_ref: "C1", when: "site/package.json and pnpm-lock.yaml are compared", then: "neither file adds a dependency", approach: "a", layer: "integration" },
      { id: "S24", title: "Each new section shows its heading", criterion: "c1", criterion_ref: "C1", when: "a browser loads the page", then: "each of the four new sections shows its h2 heading", approach: "a", layer: "e2e" },
    ],
  });

  it("keeps what an earlier round said already holds when a later round's answer does not repeat it", async () => {
    let round = 0;
    const f = fakes([{ ...tagged("S1"), untagged: true } as never, tagged("S1")], {
      runWriter: async () => ({ outcome: "pass", workspace: { branch: "task/x", worktreePath: "/w" }, run: { inputCommit: "base0" }, detail: { scenarioReds: { S1: "FAIL: no section" }, answer: { kind: "done", summary: "s", ...(round++ === 0 ? { holdsToday: [{ scenario: "S14", reason: "no dependency is added today either" }] } : {}) } } }),
      judgeRed: async () => (round === 1 ? { verdict: "flag", problems: ["fails for another reason"] } : { verdict: "proceed", problems: [] }),
    });
    const result = await buildTestsStep(f.deps)(context([sitePlan]));
    expect(round).toBeGreaterThan(1);
    expect(result.detail).toMatchObject({ testsStep: { status: "committed", holdsToday: [{ scenario: "S14" }] } });
  });

  it("asks no red for a browser scenario, nor for one the writer says already holds, with its reason", async () => {
    const asked: string[] = [];
    const f = fakes([tagged("S1")], {
      runWriter: async () => ({ outcome: "pass", workspace: { branch: "task/x", worktreePath: "/w" }, run: { inputCommit: "base0" }, detail: { scenarioReds: { S1: "FAIL: no section" }, answer: { kind: "done", summary: "s", holdsToday: [{ scenario: "S14", reason: "no dependency is added today either" }] } } }),
      judgeRed: async (c) => (asked.push(c.scenario!.id), { verdict: "proceed", problems: [] }),
    });
    const result = await buildTestsStep(f.deps)(context([sitePlan]));
    expect(asked).toEqual(["S1"]);
    expect(result.detail).toMatchObject({ testsStep: { status: "committed", browserChecks: ["S24"], holdsToday: [{ scenario: "S14", reason: "no dependency is added today either" }] } });
  });

  it("still asks for a test when the writer gives no reason", async () => {
    const f = fakes([tagged("S1")], {
      runWriter: async () => ({ outcome: "pass", workspace: { branch: "task/x", worktreePath: "/w" }, run: { inputCommit: "base0" }, detail: { scenarioReds: { S1: "FAIL" }, answer: { kind: "done", summary: "s", holdsToday: [{ scenario: "S14", reason: " " }] } } }),
    });
    const result = await buildTestsStep(f.deps)(context([sitePlan]));
    expect(result).toMatchObject({ outcome: "escalated", detail: { reason: expect.stringMatching(/S14/) } });
  });
});

describe("a red judged right once", () => {
  it("keeps its verdict in the next round while its test and output are the same; a changed red is judged again", async () => {
    const asked: string[] = [];
    let s2Calls = 0;
    // Round one: S1 is right, S2 is flagged twice (sent back). Round two: S1 unchanged is not asked again; S2's new red is judged and passes.
    const f = fakes([tagged("S1", "S2"), tagged("S1", "S2")], {
      judgeRed: async (c) => {
        asked.push(c.scenario!.id);
        if (c.scenario!.id === "S2" && s2Calls++ < 2) return { verdict: "flag", problems: ["the test fails on an import"] };
        return { verdict: "proceed", problems: [] };
      },
    }, [{ S1: "FAIL: no export", S2: "FAIL: cannot find module" }, { S1: "FAIL: no export", S2: "FAIL: no total" }]);
    const e = { rows: [] as Array<[string, Record<string, unknown>]> };
    await buildTestsStep(f.deps)({ ...context([v1]), emit: async (k: string, p: Record<string, unknown>) => void e.rows.push([k, p]) } as never);
    expect(f.calls).toEqual(["writer", "writer", "commit", "checkpoint:red", "implement", "sweep"]);
    expect(asked.filter((id) => id === "S1")).toHaveLength(1);
    expect(e.rows).toContainEqual(["scenario.red_check", expect.objectContaining({ scenario: "S1", kept: true })]);
  });
});

describe("scenario.green", () => {
  const emitted = () => {
    const rows: Array<[string, Record<string, unknown>]> = [];
    return { rows, emit: async (kind: string, payload: Record<string, unknown>) => void rows.push([kind, payload]) };
  };

  it("puts a scenario.green row with the id for each scenario's test when the stage passes, and lists the tests with their files on the step", async () => {
    sweeps.length = 0;
    const f = fakes([tagged("S1", "S2")]);
    const e = emitted();
    const result = await buildTestsStep(f.deps)(context([v1], { emit: e.emit }));
    expect(e.rows.filter(([k]) => k === "scenario.green")).toEqual([["scenario.green", { scenario: "S1" }], ["scenario.green", { scenario: "S2" }]]);
    expect(result.detail).toMatchObject({ testsStep: { scenarioTests: [{ scenario: "S1", file: "web/cart.test.ts" }, { scenario: "S2", file: "web/cart.test.ts" }] } });
  });

  it("puts none when the implementer or the sweep did not pass", async () => {
    sweeps.length = 0;
    const f = fakes([tagged("S1")], { implement: async () => ({ outcome: "fail" }) as StageResult });
    const e = emitted();
    await buildTestsStep(f.deps)(context([v2], { emit: e.emit }));
    expect(e.rows.filter(([k]) => k === "scenario.green")).toEqual([]);
  });
});

describe("the regression sweep in Build", () => {
  const failing: SweepOutcome = { status: "failed", ran: ["lint"], failed: [{ name: "lint", tail: "no-unused-vars at a.ts:3" }] };
  const emitted = () => {
    const rows: Array<[string, Record<string, unknown>]> = [];
    return { rows, emit: async (kind: string, payload: Record<string, unknown>) => void rows.push([kind, payload]) };
  };

  it("carries each check's wall time with the sweep's summary", async () => {
    sweeps.length = 0;
    sweeps.push({ status: "passed", ran: ["lint", "unit"], failed: [], timings: [{ name: "lint", ms: 1200 }, { name: "unit", ms: 54_000 }] });
    const f = fakes([tagged("S1")]);
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(result.detail).toMatchObject({ sweep: { timings: [{ name: "lint", ms: 1200 }, { name: "unit", ms: 54_000 }] } });
  });

  it("runs after the implementer's last slice is green, and its result rides on the stage", async () => {
    sweeps.length = 0;
    const f = fakes([tagged("S1")]);
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(f.calls).toEqual(["writer", "commit", "checkpoint:red", "implement", "sweep"]);
    expect(result.detail).toMatchObject({ sweep: { status: "passed", ran: ["lint"] } });
  });

  it("runs the implementer again with the failing check's name and output, and counts the failed sweep as an iteration row", async () => {
    sweeps.length = 0;
    sweeps.push(failing);
    const f = fakes([tagged("S1")]);
    const e = emitted();
    const result = await buildTestsStep(f.deps)(context([v2], { emit: e.emit }));
    expect(f.calls.filter((c) => c === "implement")).toHaveLength(2);
    expect(f.implemented[1]).toMatchObject({ sweepFailures: [{ name: "lint", tail: "no-unused-vars at a.ts:3" }] });
    expect(e.rows.filter(([k]) => k === "build.sweep_failed")).toEqual([["build.sweep_failed", { checks: ["lint"] }]]);
    expect(result.outcome).toBe("pass");
  });

  it("does not pass the stage when the sweep still fails after two fix runs", async () => {
    sweeps.length = 0;
    sweeps.push(failing, failing, failing, failing);
    const f = fakes([tagged("S1")]);
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(f.calls.filter((c) => c === "implement")).toHaveLength(3);
    expect(result).toMatchObject({ outcome: "fail", detail: { error: expect.stringMatching(/regression sweep failed: lint/), sweep: { status: "failed" } } });
    // The next Build run is handed what failed (DISC-53: the run after a spent budget was told "Prior findings: (none)").
    expect(result.findings).toEqual([expect.objectContaining({ title: "lint failed in the regression sweep", body: expect.stringContaining("no-unused-vars at a.ts:3"), severity: "test" })]);
  });

  it("returns the summed usage when a fix run fails, and puts only the check names on the stage's result", async () => {
    sweeps.length = 0;
    sweeps.push(failing);
    let runs = 0;
    const f = fakes([tagged("S1")], {
      implement: async () => (runs++ === 0 ? ({ outcome: "pass", usage: { turns: 2, costUsd: 1, tokens: { input: 100, output: 10 } } } as StageResult) : ({ outcome: "fail", usage: { turns: 3, costUsd: 2, tokens: { input: 200, output: 20 } } } as StageResult)),
    });
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(result.outcome).toBe("fail");
    expect(result.usage).toMatchObject({ turns: 5, tokens: { input: 300, output: 30 } });
    sweeps.length = 0;
    sweeps.push(failing, failing, failing, failing);
    const g = fakes([tagged("S1")]);
    const stopped = await buildTestsStep(g.deps)(context([v2]));
    expect(stopped.detail?.sweepFailures).toEqual(["lint"]);
    expect(JSON.stringify(stopped.detail)).not.toContain("no-unused-vars");
  });

  it("reads the budget before each fix run and gives that run the minutes left, and stops when it is spent", async () => {
    sweeps.length = 0;
    sweeps.push(failing, failing, failing);
    const seenMinutes: Array<number | undefined> = [];
    // Read before the writer, before the implementer and before each fix run.
    const states = [{ spent: false, minutesLeft: 50 }, { spent: false, minutesLeft: 40 }, { spent: false, minutesLeft: 25 }, { spent: true, minutesLeft: 0 }];
    const f = fakes([tagged("S1")], {
      implement: async (c) => (seenMinutes.push(c.budgetMinutes), { outcome: "pass" } as StageResult),
      budget: async () => states.shift()!,
    });
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(seenMinutes).toEqual([40, 25]);
    expect(result).toMatchObject({ outcome: "fail", detail: { error: expect.stringMatching(/sweep failed/) } });
  });

  const envFailure: SweepOutcome = { status: "failed", ran: ["unit"], failed: [], environmental: [{ name: "unit", cmd: "run unit", signature: "the process was killed (SIGKILL), most likely out of memory, exit 137", tail: "(the check printed nothing and exited 137)", tries: 2 }] };

  it("stops with an environment escalation, and never sends the environment's failure to the implementer as a finding", async () => {
    sweeps.length = 0;
    sweeps.push(envFailure);
    const f = fakes([tagged("S1")]);
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(f.calls.filter((c) => c === "implement")).toHaveLength(1);
    expect(result.findings).toBeUndefined();
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({
      escalation: "env_broken",
      envBroken: true,
      fault: "environment",
      reason: expect.stringMatching(/unit.*killed/s),
      options: [expect.stringMatching(/sweep again/i)],
      failing: expect.stringMatching(/137/),
      tried: [expect.stringMatching(/unit.*twice/)],
    });
  });

  it("sends the real failures to the implementer and keeps the environment's for the next sweep", async () => {
    sweeps.length = 0;
    sweeps.push({ ...envFailure, failed: [{ name: "lint", tail: "no-unused-vars at a.ts:3" }] });
    const f = fakes([tagged("S1")]);
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(f.calls.filter((c) => c === "implement")).toHaveLength(2);
    expect(f.implemented[1]).toMatchObject({ sweepFailures: [{ name: "lint", tail: "no-unused-vars at a.ts:3" }] });
    expect(result.outcome).toBe("pass");
  });

  it("gives a missing tool the same contract: fault environment, a suggestion, what was tried", async () => {
    sweeps.length = 0;
    sweeps.push({ status: "failed", ran: ["unit"], failed: [], missingTool: { cmd: "turbo run test", tail: "turbo: not found" } });
    const f = fakes([tagged("S1")]);
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(result).toMatchObject({ outcome: "escalated", detail: { envBroken: true, fault: "environment", options: [expect.any(String)], tried: [expect.stringMatching(/twice/)], failing: expect.stringMatching(/not found/) } });
  });

  it("does not run the implementer again for a sweep outcome that was reused: the same commit with the same failure means the fix round changed nothing, so it stops and says so", async () => {
    sweeps.length = 0;
    sweeps.push(failing, { ...failing, reused: true });
    const f = fakes([tagged("S1")]);
    const e = emitted();
    const result = await buildTestsStep(f.deps)(context([v2], { emit: e.emit }));
    expect(f.calls.filter((c) => c === "implement")).toHaveLength(2);
    expect(result).toMatchObject({ outcome: "fail", detail: { error: expect.stringMatching(/regression sweep failed: lint/) } });
    expect(e.rows).toContainEqual(["build.sweep_reused", expect.objectContaining({ status: "failed", checks: ["lint"] })]);
    expect(result.findings).toEqual([expect.objectContaining({ title: "lint failed in the regression sweep" })]);
  });

  it("accepts a reused green sweep and says it was reused", async () => {
    sweeps.length = 0;
    sweeps.push({ status: "passed", ran: ["lint"], failed: [], reused: true });
    const f = fakes([tagged("S1")]);
    const e = emitted();
    const result = await buildTestsStep(f.deps)(context([v2], { emit: e.emit }));
    expect(result.outcome).toBe("pass");
    expect(e.rows).toContainEqual(["build.sweep_reused", expect.objectContaining({ status: "passed", checks: ["lint"] })]);
  });

  it("says a repository with no checks was not swept, and leaves a PR route and a failing implementer unswept", async () => {
    sweeps.length = 0;
    sweeps.push({ status: "skipped", ran: [], failed: [], note: "the repository declares no checks" });
    const f = fakes([tagged("S1")]);
    expect((await buildTestsStep(f.deps)(context([v2]))).detail).toMatchObject({ sweep: { status: "skipped", note: expect.stringMatching(/no checks/) } });
    const g = fakes([tagged("S1")], { implement: async () => ({ outcome: "fail" }) as StageResult });
    await buildTestsStep(g.deps)(context([v2]));
    expect(g.calls).not.toContain("sweep");
    const h = fakes([tagged("S1")]);
    await buildTestsStep(h.deps)(context([v2], { task: { id: "abcdef12", route: "pr", repoPath: "/r", worktreePath: "/w" } }));
    expect(h.calls).not.toContain("sweep");
  });

  it("escalates when a check cannot run because the image lacks its tool", async () => {
    sweeps.length = 0;
    sweeps.push({ status: "failed", ran: ["lint"], failed: [{ name: "lint", tail: "x" }], missingTool: { cmd: "eslint .", tail: "eslint: not found" } });
    const f = fakes([tagged("S1")]);
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(result).toMatchObject({ outcome: "escalated", detail: { envBroken: true, reason: expect.stringMatching(/cannot run.*eslint/) } });
    expect(f.calls.filter((c) => c === "implement")).toHaveLength(1);
  });
});

describe("a sweep that could not run for the environment", () => {
  it("escalates with the sweep's own detail (env_broken, the same step names Verify uses) and does not go round again", async () => {
    sweeps.length = 0;
    const detail = { escalation: "env_broken", envBroken: true, step: "install", tool: "pnpm", lockfile: "pnpm-lock.yaml", reason: "x", logTail: "boom", options: [] };
    sweeps.push({ status: "failed", ran: [], failed: [], escalated: detail });
    const f = fakes([tagged("S1")]);
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(result).toMatchObject({ outcome: "escalated", detail: { ...detail, sweep: { status: "failed" } } });
    expect(f.calls.filter((c) => c === "implement")).toHaveLength(1);
  });
});

describe("Build's tests step", () => {
  it("runs the test writer, commits its tests with the plan's version, then runs the implementer with the tests listed by scenario", async () => {
    const f = fakes([tagged("S1")]);
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(f.calls).toEqual(["writer", "commit", "checkpoint:red", "implement", "sweep"]);
    expect(f.commit()).toEqual({ subject: "test(abcdef12): scenarios", body: expect.stringMatching(/plan version 3/) });
    expect(f.implemented[0]!.scenarioTests).toEqual([{ scenario: "S1", file: "web/cart.test.ts" }]);
    expect(result.detail).toMatchObject({ testsStep: { status: "committed", commit: "abc1234" } });
  });

  it("sends the writer back once with the missing scenarios, and goes on when the second try tags them", async () => {
    const f = fakes([tagged("S1"), tagged("S1", "S2")]);
    await buildTestsStep(f.deps)(context([v1]));
    expect(f.calls).toEqual(["writer", "writer", "commit", "checkpoint:red", "implement", "sweep"]);
    expect(f.reviews[0]).toBeUndefined();
    expect(f.reviews[1]!.join(" ")).toMatch(/S2/);
  });

  it("goes on while each round leaves fewer scenarios untested, and stops when one leaves as many", async () => {
    const plan = plan4();
    const f = fakes([tagged("S1"), tagged("S1", "S2"), tagged("S1", "S2", "S3"), tagged("S1", "S2", "S3", "S4")], {}, [{ S1: "FAIL: a", S2: "FAIL: b", S3: "FAIL: c", S4: "FAIL: d" }]);
    await buildTestsStep(f.deps)(context([plan]));
    expect(f.calls.filter((c) => c === "writer")).toHaveLength(4);
    expect(f.calls).toContain("commit");
    const stuck = fakes([tagged("S1"), tagged("S1", "S2"), tagged("S1", "S2")]);
    const result = await buildTestsStep(stuck.deps)(context([plan]));
    expect(stuck.calls).toEqual(["writer", "writer", "writer"]);
    expect(result).toMatchObject({ outcome: "escalated", detail: { reason: expect.stringMatching(/S3, S4/) } });
  });

  it("escalates on a second miss that is no better, keeps the tests that were written and never runs the implementer", async () => {
    const f = fakes([tagged("S1")]);
    const result = await buildTestsStep(f.deps)(context([v1]));
    expect(f.calls).toEqual(["writer", "writer"]);
    expect(result).toMatchObject({ outcome: "escalated", detail: { escalation: "other", reason: expect.stringMatching(/S2/) } });
  });

  it("refuses a production file in the tests step's diff", async () => {
    const dirty = { ...tagged("S1"), nameStatus: "A\tweb/cart.test.ts\nM\tsrc/cart.ts" };
    const f = fakes([dirty]);
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(f.calls).not.toContain("commit");
    expect(f.calls).not.toContain("implement");
    expect(result.detail?.reason).toMatch(/src\/cart\.ts/);
  });

  it("skips the step under holdout_cases and says so", async () => {
    const f = fakes([tagged("S1")], { holdout: async () => true });
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(f.calls).toEqual(["implement", "sweep"]);
    expect(result.detail).toMatchObject({ testsStep: { status: "skipped", why: "holdout_cases" } });
  });

  it("keeps the cache writes when it adds the runs' tokens", async () => {
    const f = fakes([tagged("S1")], {
      runWriter: async () => ({ outcome: "pass", run: { inputCommit: "base0" }, detail: { scenarioReds: { S1: "FAIL" } }, usage: { turns: 1, costUsd: 0.1, tokens: { input: 100, output: 20, cached: 3, cacheWrite5m: 60 } } }) as StageResult,
      implement: async () => ({ outcome: "pass", usage: { turns: 1, costUsd: 0.1, tokens: { input: 1000, output: 200, cached: 4, cacheWrite5m: 10, cacheWrite1h: 500 } } }) as StageResult,
    });
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(result.usage?.tokens).toEqual({ input: 1100, output: 220, cached: 7, cacheWrite5m: 70, cacheWrite1h: 500 });
  });

  it("adds the writer's usage to the run's, so the budget counts the tests step's tokens and turns", async () => {
    const f = fakes([tagged("S1")], {
      runWriter: async () => ({ outcome: "pass", run: { inputCommit: "base0" }, detail: { scenarioReds: { S1: "FAIL" } }, usage: { turns: 4, costUsd: 0.25, tokens: { input: 100, output: 20 } } }) as StageResult,
      implement: async () => ({ outcome: "pass", usage: { turns: 10, costUsd: 1, tokens: { input: 1000, output: 200 } } }) as StageResult,
    });
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(result.usage).toEqual({ turns: 14, costUsd: 1.25, tokens: { input: 1100, output: 220, cached: 0 } });
  });

  it("leaves a PR route and a resumed run alone", async () => {
    const f = fakes([tagged("S1")]);
    await buildTestsStep(f.deps)(context([v2], { task: { id: "abcdef12", route: "pr", repoPath: "/r", worktreePath: "/w" } }));
    await buildTestsStep(f.deps)(context([v2], { resume: { container: "c", inputCommit: null } }));
    expect(f.calls).toEqual(["implement", "implement", "sweep"]);
  });

  const recordedCommit = (parent = "base0", tree = tagged("S1")) => ({ ...tree, parent });

  it("accepts a recorded tests commit with no tag for a scenario the step recorded as already holding (the site card's S9 and S14)", async () => {
    const f = fakes([tagged("S1")], { git: { ...fakes([tagged("S1")]).deps.git, readCommit: async () => recordedCommit("base0", tagged("S1")) } });
    const result = await buildTestsStep(f.deps)(context([v1], { testsCommit: "def5678", firstInputCommit: "base0", testsHoldsToday: ["S2"] }));
    expect(f.calls).toEqual(["implement", "sweep"]);
    expect(result.detail).toMatchObject({ testsStep: { status: "committed", resumed: true, holdsToday: [{ scenario: "S2" }] } });
  });

  it("accepts a scenario a re-plan added after the tests commit, with no tag in it: Verify judges it", async () => {
    const f = fakes([tagged("S1")], { git: { ...fakes([tagged("S1")]).deps.git, readCommit: async () => recordedCommit("base0", tagged("S1")) } });
    const result = await buildTestsStep(f.deps)(context([v1], { testsCommit: "def5678", firstInputCommit: "base0", planChangedSinceTests: true }));
    expect(f.calls).toEqual(["implement", "sweep"]);
    expect(result.detail).toMatchObject({ testsStep: { status: "committed", resumed: true, addedSinceTests: ["S2"] } });
  });

  it("says what is wrong when a recorded tests commit misses a tag, not that the branch moved", async () => {
    const f = fakes([tagged("S1")], { git: { ...fakes([tagged("S1")]).deps.git, readCommit: async () => recordedCommit("base0", tagged("S1")) } });
    const result = await buildTestsStep(f.deps)(context([v1], { testsCommit: "def5678", firstInputCommit: "base0" }));
    expect(result).toMatchObject({ outcome: "escalated", detail: { reason: expect.stringMatching(/no longer passes its own check: .*S2/) } });
  });

  it("does not write the tests twice: a card whose tests commit exists goes straight to the implementer, with the tests listed from that commit, the scope measured from it and every path in it protected", async () => {
    const reads: string[] = [];
    const f = fakes([tagged("S1")], { git: { ...fakes([tagged("S1")]).deps.git, readCommit: async (_w, sha) => (reads.push(sha), { ...recordedCommit(), nameStatus: "A\tweb/cart.test.ts\nA\tweb/__fixtures__/cart.json" }) } });
    await buildTestsStep(f.deps)(context([v2], { testsCommit: "def5678", firstInputCommit: "base0" }));
    expect(f.calls).toEqual(["implement", "sweep"]);
    expect(reads).toEqual(["def5678"]);
    expect(f.implemented[0]).toMatchObject({ scenarioTests: [{ scenario: "S1", file: "web/cart.test.ts" }], scopeBase: "def5678", testsFiles: ["web/cart.test.ts", "web/__fixtures__/cart.json"] });
  });

  it("reads the recorded tests commit the same way on a resume", async () => {
    const f = fakes([tagged("S1")], { git: { ...fakes([tagged("S1")]).deps.git, readCommit: async () => recordedCommit() } });
    await buildTestsStep(f.deps)(context([v2], { testsCommit: "def5678", firstInputCommit: "base0", resume: { container: "c", inputCommit: null } }));
    expect(f.implemented[0]).toMatchObject({ scopeBase: "def5678", scenarioTests: [{ scenario: "S1", file: "web/cart.test.ts" }] });
  });

  it("follows a tests commit the machine's own rebase replayed (DISCOVER-301): the one copy on the card's start is used, logged and recorded, not head_moved", async () => {
    const rows: Array<[string, Record<string, unknown>]> = [];
    const git = { ...fakes([tagged("S1")]).deps.git, readCommit: async (_w: string, sha: string) => (sha === "abc0001" ? recordedCommit("base1") : null), rebasedCopy: async (_w: string, sha: string, base: string) => (sha === "def5678" && base === "base1" ? "abc0001" : null) };
    const f = fakes([tagged("S1")], { git });
    const result = await buildTestsStep(f.deps)(context([v2], { testsCommit: "def5678", firstInputCommit: "base1", emit: async (kind: string, payload: Record<string, unknown>) => void rows.push([kind, payload]) }));
    expect(f.calls).toEqual(["implement", "sweep"]);
    expect(f.implemented[0]).toMatchObject({ scopeBase: "abc0001" });
    expect(result.detail).toMatchObject({ testsStep: { status: "committed", commit: "abc0001" } });
    expect(rows).toContainEqual(["build.tests_commit_remapped", { from: "def5678", to: "abc0001" }]);
  });

  it("follows the copy too when the old tests commit can still be read but sits on the old start (DISCOVER-300)", async () => {
    const rows: Array<[string, Record<string, unknown>]> = [];
    const git = { ...fakes([tagged("S1")]).deps.git, readCommit: async (_w: string, sha: string) => (sha === "abc0001" ? recordedCommit("base1") : sha === "def5678" ? recordedCommit("base0") : null), rebasedCopy: async (_w: string, sha: string, base: string) => (sha === "def5678" && base === "base1" ? "abc0001" : null) };
    const f = fakes([tagged("S1")], { git });
    const result = await buildTestsStep(f.deps)(context([v2], { testsCommit: "def5678", firstInputCommit: "base1", emit: async (kind: string, payload: Record<string, unknown>) => void rows.push([kind, payload]) }));
    expect(f.calls).toEqual(["implement", "sweep"]);
    expect(result.detail).toMatchObject({ testsStep: { status: "committed", commit: "abc0001" } });
    expect(rows).toContainEqual(["build.tests_commit_remapped", { from: "def5678", to: "abc0001" }]);
  });

  it("stays head_moved when the copy of the tests commit does not sit on the card's start: a person moved the branch", async () => {
    const git = { ...fakes([tagged("S1")]).deps.git, readCommit: async (_w: string, sha: string) => (sha === "abc0001" ? recordedCommit("elsewhere") : null), rebasedCopy: async () => "abc0001" };
    const f = fakes([tagged("S1")], { git });
    const result = await buildTestsStep(f.deps)(context([v2], { testsCommit: "def5678", firstInputCommit: "base1" }));
    expect(f.calls).toEqual([]);
    expect(result).toMatchObject({ outcome: "escalated", detail: { escalation: "head_moved" } });
  });

  it("escalates head_moved when the recorded tests commit is no longer on the branch: the writer never runs on a HEAD the container moved", async () => {
    const g = fakes([tagged("S1")], { git: { ...fakes([tagged("S1")]).deps.git, readCommit: async () => null } });
    const result = await buildTestsStep(g.deps)(context([v2], { testsCommit: "def5678", firstInputCommit: "base0" }));
    expect(g.calls).toEqual([]);
    expect(result).toMatchObject({ outcome: "escalated", detail: { escalation: "head_moved", headMoved: true } });
  });

  it("does not accept a recorded commit whose parent is not the commit the card's first run started from, or whose own diff does not check out", async () => {
    const parent = fakes([tagged("S1")], { git: { ...fakes([tagged("S1")]).deps.git, readCommit: async () => recordedCommit("forged") } });
    expect(await buildTestsStep(parent.deps)(context([v2], { testsCommit: "def5678", firstInputCommit: "base0" }))).toMatchObject({ outcome: "escalated", detail: { escalation: "head_moved" } });
    expect(parent.calls).toEqual([]);
    const production = fakes([tagged("S1")], { git: { ...fakes([tagged("S1")]).deps.git, readCommit: async () => ({ ...recordedCommit(), nameStatus: "A\tweb/cart.test.ts\nM\tsrc/auth/guard.ts" }) } });
    expect(await buildTestsStep(production.deps)(context([v2], { testsCommit: "def5678", firstInputCommit: "base0" }))).toMatchObject({ outcome: "escalated" });
    expect(production.calls).toEqual([]);
    const unknown = fakes([tagged("S1")], { git: { ...fakes([tagged("S1")]).deps.git, readCommit: async () => recordedCommit() } });
    expect(await buildTestsStep(unknown.deps)(context([v2], { testsCommit: "def5678" }))).toMatchObject({ outcome: "escalated" });
  });

  it("checks the worktree is on the writer's branch before it commits, and escalates when the container switched it", async () => {
    const f = fakes([tagged("S1")], { git: { ...fakes([tagged("S1")]).deps.git, branch: async () => "main" } });
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(f.calls).not.toContain("commit");
    expect(result).toMatchObject({ outcome: "escalated", detail: { escalation: "head_moved" } });
  });

  it("passes every path of the tests it committed on, so each is protected, with the scope measured from the commit it made", async () => {
    const two = { nameStatus: "A\tweb/cart.test.ts\nA\tweb/helper.test.ts", diff: tagged("S1").diff };
    const f = fakes([two]);
    await buildTestsStep(f.deps)(context([v2]));
    expect(f.implemented[0]).toMatchObject({ scopeBase: "abc1234", testsFiles: ["web/cart.test.ts", "web/helper.test.ts"] });
  });

  it("reads the writer's changes against the base it started from, and refuses a HEAD the container moved: the tree goes back to the base and the writer is sent back once, then a person", async () => {
    const f = fakes([tagged("S1")]);
    f.moveHead("forged1");
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(f.calls).toEqual(["writer", "discard", "writer", "discard"]);
    expect(f.reviews[1]!.join(" ")).toMatch(/commit/);
    expect(result).toMatchObject({ outcome: "escalated" });
    const ok = fakes([tagged("S1")]);
    await buildTestsStep(ok.deps)(context([v2]));
    expect(ok.bases).toEqual(["base0"]);
  });

  it("fails closed when the run does not say what it started from", async () => {
    const f = fakes([tagged("S1")], { runWriter: async () => ({ outcome: "pass", detail: { scenarioReds: { S1: "x" } } }) as StageResult });
    expect(await buildTestsStep(f.deps)(context([v2]))).toMatchObject({ outcome: "fail" });
    expect(f.calls).toEqual([]);
  });

  it("sends back a test line that carries several scenario ids", async () => {
    const one = { nameStatus: "A\tweb/cart.test.ts", diff: ["diff --git a/web/cart.test.ts b/web/cart.test.ts", "--- /dev/null", "+++ b/web/cart.test.ts", "@@ -0,0 +1 @@", '+it("x @scenario:S1 @scenario:S2", () => {})'].join("\n") };
    const f = fakes([one]);
    const result = await buildTestsStep(f.deps)(context([v1]));
    expect(f.reviews[1]!.join(" ")).toMatch(/several/);
    expect(result).toMatchObject({ outcome: "escalated" });
  });

  it("passes a writer's failure or usage limit straight up", async () => {
    const f = fakes([tagged("S1")], { runWriter: async () => ({ outcome: "fail", rateLimited: true }) as StageResult });
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(result).toMatchObject({ rateLimited: true });
    expect(f.calls).toEqual([]);
  });
});

describe("Build's budget across the tests step", () => {
  it("hands each writer round and the implementer the minutes that remain of one shared deadline, and stops when none remain", async () => {
    let clock = 0;
    const minutes: Array<number | undefined> = [];
    const f = fakes([tagged("S1")], {
      now: () => clock,
      runWriter: async (c) => {
        minutes.push(c.budgetMinutes);
        clock += 3 * 60_000;
        return { outcome: "pass", workspace: { branch: "task/x", worktreePath: "/w" }, run: { inputCommit: "base0" }, detail: { scenarioReds: {} } };
      },
    });
    const result = await buildTestsStep(f.deps)(context([v2], { budgetMinutes: 5 }));
    // The first round gets 5, the second 2, and the third finds the deadline passed: nothing more runs.
    expect(minutes).toEqual([5, 2]);
    expect(result).toMatchObject({ outcome: "escalated", detail: { budgetSpent: true } });
    expect(f.calls).not.toContain("implement");
  });

  it("clamps the implementer to the minutes the writer left, and reads the store's budget before each run", async () => {
    let clock = 0;
    const implementerMinutes: Array<number | undefined> = [];
    const f = fakes([tagged("S1")], {
      now: () => clock,
      budget: async () => ({ spent: false, minutesLeft: 40 }),
      runWriter: async () => {
        clock += 4 * 60_000;
        return { outcome: "pass", workspace: { branch: "task/x", worktreePath: "/w" }, run: { inputCommit: "base0" }, detail: { scenarioReds: { S1: "FAIL" } } };
      },
      implement: async (c) => (implementerMinutes.push(c.budgetMinutes), { outcome: "pass" } as StageResult),
    });
    await buildTestsStep(f.deps)(context([v2], { budgetMinutes: 10 }));
    expect(implementerMinutes).toEqual([6]);
  });

  it("escalates instead of running the implementer when the store says the budget is spent", async () => {
    const f = fakes([tagged("S1")], { budget: async () => ({ spent: true, minutesLeft: 0 }) });
    const result = await buildTestsStep(f.deps)(context([v2], { budgetMinutes: 10 }));
    expect(result).toMatchObject({ outcome: "escalated", detail: { budgetSpent: true } });
    expect(f.calls).toEqual([]);
  });
});

describe("a red that fails only because the code the plan creates is not there yet", () => {
  const newModule = gate({
    plan: { goal: "g", steps: [{ title: "The cart module", est_loc: 80, touchpoints: ["web/cart.ts"], acceptance: ["a"] }], acceptance_criteria: [{ id: "C1", text: "c1" }], out_of_scope: [], assumptions: [], rollback: "r", version: 3 },
    cases: [{ id: "S1", title: "one", criterion: "c1", criterion_ref: "C1", approach: "a" }],
  });

  it("waives the wrong-reason question for a missing module the plan creates, and still asks whether the test is tautological (DISC-53: a new lambda's tests cannot import it yet)", async () => {
    const waived: Array<readonly string[] | undefined> = [];
    const rows: Array<[string, Record<string, unknown>]> = [];
    // The judge says "wrong reason" unless that question is waived.
    const f = fakes([tagged("S1")], { judgeRed: async (_c, _r, waive) => (waived.push(waive), waive?.includes("right_reason") ? { verdict: "proceed", problems: [] } : { verdict: "flag", problems: ["the test fails on an import"] }) }, [{ S1: "Error: Cannot find module 'web/cart.ts' imported from web/cart.test.ts" }]);
    await buildTestsStep(f.deps)(context([newModule], { emit: async (kind: string, payload: Record<string, unknown>) => void rows.push([kind, payload]) }));
    expect(waived).toEqual([["right_reason"]]);
    expect(f.calls).toEqual(["writer", "commit", "checkpoint:red", "implement", "sweep"]);
    expect(rows).toContainEqual(["scenario.red_check", expect.objectContaining({ scenario: "S1", verdict: "proceed", planned: "web/cart.ts" })]);
  });

  it("resolves an importer named without its folder against the scenario's tagged test file", async () => {
    const waived: Array<readonly string[] | undefined> = [];
    const f = fakes([tagged("S1")], { judgeRed: async (_c, _r, waive) => (waived.push(waive), { verdict: "proceed", problems: [] }) }, [{ S1: "Error: Cannot find module './cart' imported from cart.test.ts" }]);
    await buildTestsStep(f.deps)(context([newModule]));
    expect(waived).toEqual([["right_reason"]]);
  });

  it("still escalates a tautological test whose module the plan creates", async () => {
    const f = fakes([tagged("S1")], { judgeRed: async () => ({ verdict: "flag", problems: ["the test would still pass without the behaviour"] }) }, [{ S1: "Error: Cannot find module 'web/cart.ts'" }]);
    const result = await buildTestsStep(f.deps)(context([newModule]));
    expect(result).toMatchObject({ outcome: "escalated", detail: { reason: expect.stringMatching(/S1: the test would still pass/) } });
  });

  it("still asks the judge about a missing module the plan does not create (a typo)", async () => {
    const asked: string[] = [];
    const waived: Array<readonly string[] | undefined> = [];
    const f = fakes([tagged("S1")], { judgeRed: async (c, _r, waive) => (asked.push(c.scenario!.id), waived.push(waive), { verdict: "proceed", problems: [] }) }, [{ S1: "Error: Cannot find module 'web/crat.ts' imported from web/cart.test.ts" }]);
    await buildTestsStep(f.deps)(context([newModule]));
    expect(asked).toEqual(["S1"]);
    expect(waived).toEqual([undefined]);
  });
});

describe("a test file under .github/ that the approved plan names", () => {
  const path = ".github/scripts/notify.test.sh";
  const shellTagged = { nameStatus: `A\t${path}`, diff: [`diff --git a/${path} b/${path}`, "--- /dev/null", `+++ b/${path}`, "@@ -0,0 +1 @@", "+# @scenario:S1"].join("\n") };
  const planning = (touchpoints: string[]) =>
    gate({
      plan: { goal: "g", steps: [{ title: "Alert on a failed refresh", est_loc: 40, touchpoints, acceptance: ["a"] }], acceptance_criteria: [{ id: "C1", text: "c1" }], out_of_scope: [], assumptions: [], rollback: "r", version: 3 },
      cases: [{ id: "S1", title: "one", criterion: "c1", criterion_ref: "C1", approach: "a" }],
    });

  it("is the scenario's test when the plan a person approved names it", async () => {
    const f = fakes([shellTagged]);
    await buildTestsStep(f.deps)(context([planning([".github/scripts/notify.sh", path])]));
    expect(f.calls).toEqual(["writer", "commit", "checkpoint:red", "implement", "sweep"]);
  });

  it("is still the control plane when the plan does not name it", async () => {
    const f = fakes([shellTagged, shellTagged, shellTagged]);
    const result = await buildTestsStep(f.deps)(context([planning([".github/scripts/notify.sh"])]));
    expect(result).toMatchObject({ outcome: "escalated", detail: { reason: expect.stringContaining(`not ${path}`) } });
  });
});

describe("what the writer is told when a test is rejected", () => {
  const withThen = gate({
    plan: { goal: "g", steps: [{ title: "Search", est_loc: 80, touchpoints: ["web/search.ts"], acceptance: ["a"] }], acceptance_criteria: [{ id: "C1", text: "c1" }], out_of_scope: [], assumptions: [], rollback: "r", version: 3 },
    cases: [{ id: "S1", title: "visible participants", criterion: "c1", criterion_ref: "C1", given: "a manager", when: "evaluations are searched", then: "only that manager's visible participants are returned", approach: "a" }],
  });

  it("names the scenario's outcome to assert, not only the judge's words (DISC-53: the writer kept every flagged test unchanged)", async () => {
    let n = 0;
    const tautological = "the test would still pass without the behaviour: it asserts its own setup (a scenario that already holds before the change goes in holdsToday, with its reason, and gets no test)";
    const f = fakes([tagged("S1")], { judgeRed: async () => (n++ < 2 ? { verdict: "flag", problems: [tautological] } : { verdict: "proceed", problems: [] }) }, [{ S1: "AssertionError: expected 0 to be 3" }]);
    await buildTestsStep(f.deps)(context([withThen]));
    // The machine's instruction is machine text; the scenario's own words go in the quoted list only.
    expect(f.reviews[1]!.join("\n")).toContain("Assert the outcome given for S1 below");
    expect(f.reviews[1]!.join("\n")).not.toContain("only that manager's visible participants");
    expect(f.quotes[1]).toEqual([`S1: "only that manager's visible participants are returned"`]);
  });
});

describe("rounds of the tests step on a big card", () => {
  const many = gate({
    plan: { goal: "g", steps: [{ title: "x", est_loc: 80, touchpoints: ["web/cart.ts"], acceptance: ["a"] }], acceptance_criteria: [{ id: "C1", text: "c1" }], out_of_scope: [], assumptions: [], rollback: "r", version: 3 },
    cases: ["S1", "S2", "S3", "S4", "S5"].map((id) => ({ id, title: id, criterion: "c1", criterion_ref: "C1", approach: "a" })),
  });
  const reds = { S1: "AssertionError: x", S2: "AssertionError: x", S3: "AssertionError: x", S4: "AssertionError: x", S5: "AssertionError: x" };

  it("keeps sending the writer back while each round flags fewer scenarios, past the third (DISC-53: 30 scenarios, a few fixed each round)", async () => {
    let round = 0;
    const flaggedIn = (r: number) => ["S1", "S2", "S3", "S4"].slice(r); // round 0: four flagged, round 4: none
    const f = fakes([tagged("S1", "S2", "S3", "S4", "S5")], {
      runWriter: async () => (round += 1, { outcome: "pass", workspace: { branch: "task/x", worktreePath: "/w" }, run: { inputCommit: "base0" }, detail: { scenarioReds: reds } }) as StageResult,
      judgeRed: async (c) => (flaggedIn(round - 1).includes(c.scenario!.id) ? { verdict: "flag", problems: ["the test fails on an import"] } : { verdict: "proceed", problems: [] }),
    });
    const result = await buildTestsStep(f.deps)(context([many]));
    expect(round).toBe(5);
    expect(result.outcome).not.toBe("escalated");
  });

  it("stops after the third round when a round flags as many as the one before", async () => {
    let round = 0;
    const f = fakes([tagged("S1", "S2", "S3", "S4", "S5")], {
      runWriter: async () => (round += 1, { outcome: "pass", workspace: { branch: "task/x", worktreePath: "/w" }, run: { inputCommit: "base0" }, detail: { scenarioReds: reds } }) as StageResult,
      judgeRed: async (c) => (c.scenario!.id === "S1" ? { verdict: "flag", problems: ["the test fails on an import"] } : { verdict: "proceed", problems: [] }),
    });
    const result = await buildTestsStep(f.deps)(context([many]));
    expect(round).toBe(3);
    expect(result.outcome).toBe("escalated");
  });

  it("sends a red that is the writer's summary, with no error line, back without asking the judge", async () => {
    const asked: string[] = [];
    const f = fakes([tagged("S1")], { judgeRed: async (c) => (asked.push(c.scenario!.id), { verdict: "proceed", problems: [] }) }, [{ S1: "behaviour.integration.test.ts: ./testing/harness missing (lambda not built)" }, { S1: "Error: Cannot find module 'web/cart.ts'" }]);
    await buildTestsStep(f.deps)(context([v2]));
    expect(asked).toEqual(["S1"]);
    expect(f.reviews[1]!.join(" ")).toMatch(/S1: .*runner's own/);
  });
});

describe("a gate that fails after the implementer's run", () => {
  const scopeRed = (usage?: StageResult["usage"]): StageResult =>
    ({
      outcome: "fail",
      ...(usage ? { usage } : {}),
      detail: { scopeRed: true, error: "scope check failed: file outside the plan, not declared (src/extra.ts)" },
      findings: [{ path: "src/extra.ts", line: 0, start_line: null, severity: "scope", title: "file outside the plan, not declared", body: "Revert it.", suggestion_code: null, confidence: 1 }],
    }) as StageResult;
  const leftover = (): StageResult =>
    ({
      outcome: "fail",
      detail: { error: "implementer left uncommitted changes: ?? probe/a.txt", uncommitted: ["?? probe/a.txt"] },
      findings: [{ path: "", line: 0, start_line: null, severity: "scope", title: "uncommitted changes left", body: "Commit or remove: ?? probe/a.txt", suggestion_code: null, confidence: 1 }],
    }) as StageResult;
  const queue = (results: StageResult[]) => {
    const seen: StageContext[] = [];
    return { seen, implement: async (c: StageContext) => (seen.push(c), results.shift() ?? ({ outcome: "pass" } as StageResult)) };
  };
  const emitted = () => {
    const rows: Array<[string, Record<string, unknown>]> = [];
    return { rows, emit: async (kind: string, payload: Record<string, unknown>) => void rows.push([kind, payload]) };
  };

  it("hands the scope blockers back to the implementer inside the same run, and says so", async () => {
    sweeps.length = 0;
    const q = queue([scopeRed()]);
    const e = emitted();
    const f = fakes([tagged("S1")], { implement: q.implement });
    const result = await buildTestsStep(f.deps)(context([v2], { emit: e.emit }));
    expect(result.outcome).toBe("pass");
    expect(q.seen[1]!.priorFindings).toEqual([expect.objectContaining({ path: "src/extra.ts", body: "Revert it." })]);
    expect(e.rows.filter(([k]) => k === "build.gate_failed")).toEqual([["build.gate_failed", { kind: "scope" }]]);
  });

  it("hands the uncommitted files back the same way", async () => {
    sweeps.length = 0;
    const q = queue([leftover()]);
    const e = emitted();
    const f = fakes([tagged("S1")], { implement: q.implement });
    const result = await buildTestsStep(f.deps)(context([v2], { emit: e.emit }));
    expect(result.outcome).toBe("pass");
    expect(q.seen[1]!.priorFindings).toEqual([expect.objectContaining({ title: "uncommitted changes left" })]);
    expect(e.rows.filter(([k]) => k === "build.gate_failed")).toEqual([["build.gate_failed", { kind: "uncommitted" }]]);
  });

  it("gives each kind one round: a blocker that survives its round still fails the stage", async () => {
    sweeps.length = 0;
    const q = queue([scopeRed(), scopeRed()]);
    const f = fakes([tagged("S1")], { implement: q.implement });
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(q.seen).toHaveLength(2);
    expect(result).toMatchObject({ outcome: "fail", detail: { scopeRed: true, error: expect.stringMatching(/^scope check failed/) } });
    expect(result.findings).toHaveLength(1);
  });

  it("gives a second kind its own round", async () => {
    sweeps.length = 0;
    const q = queue([scopeRed(), leftover()]);
    const f = fakes([tagged("S1")], { implement: q.implement });
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(q.seen).toHaveLength(3);
    expect(result.outcome).toBe("pass");
  });

  it("adds the usage of the fix round", async () => {
    sweeps.length = 0;
    const q = queue([scopeRed({ turns: 2, costUsd: 1, tokens: { input: 100, output: 10 } }), { outcome: "pass", usage: { turns: 3, costUsd: 2, tokens: { input: 200, output: 20 } } } as StageResult]);
    const f = fakes([tagged("S1")], { implement: q.implement });
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(result.usage).toMatchObject({ turns: 5, tokens: { input: 300, output: 30 } });
  });

  it("runs no fix round when the budget is spent", async () => {
    sweeps.length = 0;
    const q = queue([scopeRed()]);
    const states = [{ spent: false, minutesLeft: 50 }, { spent: false, minutesLeft: 40 }, { spent: true, minutesLeft: 0 }];
    const f = fakes([tagged("S1")], { implement: q.implement, budget: async () => states.shift()! });
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(q.seen).toHaveLength(1);
    expect(result).toMatchObject({ outcome: "fail", detail: { scopeRed: true } });
  });

  it("gives the fix round the minutes that are left", async () => {
    sweeps.length = 0;
    const q = queue([scopeRed()]);
    const states = [{ spent: false, minutesLeft: 50 }, { spent: false, minutesLeft: 40 }, { spent: false, minutesLeft: 25 }];
    const f = fakes([tagged("S1")], { implement: q.implement, budget: async () => states.shift()! });
    await buildTestsStep(f.deps)(context([v2]));
    expect(q.seen.map((c) => c.budgetMinutes)).toEqual([40, 25]);
  });
});

describe("the machine's own run of the tagged tests", () => {
  const taggedPy = (...ids: string[]) => ({ nameStatus: "A\ttests/test_cart.py", diff: ["diff --git a/tests/test_cart.py b/tests/test_cart.py", "--- /dev/null", "+++ b/tests/test_cart.py", "@@ -0,0 +1 @@", ...ids.map((id) => `+# @scenario:${id}`)].join("\n") });
  const exportSource = ["import pytest", "from acme.cart import export", "", "# @scenario:S1", "def test_export_lists_items(cart):", "    cart.add('apple')", "    result = export(cart)", "    assert result == ['apple']"].join("\n");
  const exportRun = ["============ FAILURES ============", "    def test_export_lists_items(cart):", "        cart.add('apple')", ">       result = export(cart)", "E       NameError: name 'export' is not defined", "tests/test_cart.py:7: NameError", "FAILED tests/test_cart.py::test_export_lists_items - NameError"].join("\n");
  const checkoutSource = ["import pytest", "from acme.cart import place_order", "", "# @scenario:S1", "def test_order_clears_cart(cart):", "    cart.add('apple')", "    assert cart.count() == 1", "    place_order(cart)", "    assert cart.count() == 0"].join("\n");
  const checkoutRun = ["    def test_order_clears_cart(cart):", "        cart.add('apple')", ">       assert cart.count() == 1", "E       AssertionError: assert 0 == 1", "tests/test_cart.py:7: AssertionError", "FAILED tests/test_cart.py::test_order_clears_cart - AssertionError"].join("\n");
  const writersWords = { S1: "FAIL: the writer says the export is missing, AssertionError in its own words" };
  const rows = () => {
    const out: Array<[string, Record<string, unknown>]> = [];
    return { out, emit: async (kind: string, payload: Record<string, unknown>) => void out.push([kind, payload]) };
  };

  it("judges the machine's own run lines, not the writer's commentary", async () => {
    const seen: CheckContext[] = [];
    const asked: string[][] = [];
    const f = fakes([taggedPy("S1")], {
      readSource: async () => exportSource,
      runTagged: async (_c, _w, files) => (asked.push(files), { text: exportRun }),
      judgeRed: async (check) => (seen.push(check), { verdict: "proceed", problems: [] }),
    }, [writersWords]);
    await buildTestsStep(f.deps)(context([v2]));
    expect(asked).toEqual([["tests/test_cart.py"]]);
    expect(seen).toHaveLength(1);
    expect(seen[0]).toMatchObject({ outputSource: "machine", failingLine: 7, language: "python", runner: "pytest", touchpoints: [] });
    expect(seen[0]!.output).toContain("NameError: name 'export' is not defined");
    expect(seen[0]!.output).not.toContain("the writer says");
    expect(seen[0]!.test).toContain("> 7 |     result = export(cart)");
  });

  describe("when every scenario fails with the same error", () => {
    const two = gate({
      plan: { goal: "g", steps: [], acceptance_criteria: [{ id: "C1", text: "c1" }], out_of_scope: [], assumptions: [], rollback: "r", version: 3 },
      cases: [{ id: "S1", title: "one", criterion: "c1", criterion_ref: "C1", approach: "a" }, { id: "S2", title: "two", criterion: "c1", criterion_ref: "C1", approach: "b" }],
    });
    const pairSource = ["import pytest", "", "# @scenario:S1", "def test_export_lists_items(cart):", "    assert export(cart) == ['apple']", "", "# @scenario:S2", "def test_total_is_zero(cart):", "    assert total(cart) == 0"].join("\n");
    const words = { S1: writersWords.S1, S2: "FAIL: the writer says the total is missing, AssertionError in its own words" };
    const block = (name: string, line: number, error: string) => [`___ ${name} ___`, `    def ${name}(cart):`, `>       assert x`, `E       ${error}`, `tests/test_cart.py:${line}: ProgrammingError`].join("\n");
    const table = "pymysql.err.ProgrammingError: (1146, \"Table 'acme.cases' doesn't exist\")";
    const run = (a: string, b: string) => `${block("test_export_lists_items", 5, a)}\n${block("test_total_is_zero", 9, b)}`;

    it("uses the writer's report for every scenario and says why in one note", async () => {
      const seen: CheckContext[] = [];
      const notes: string[] = [];
      const f = fakes([taggedPy("S1", "S2")], { readSource: async () => pairSource, runTagged: async () => ({ text: run(table, table) }), judgeRed: async (check) => (seen.push(check), { verdict: "proceed", problems: [] }) }, [words]);
      await buildTestsStep(f.deps)(context([two], { note: async (t: string) => void notes.push(t) }));
      expect(seen.map((c) => [c.scenario?.id, c.outputSource, c.output])).toEqual(expect.arrayContaining([["S1", "writer", words.S1], ["S2", "writer", words.S2]]));
      expect(notes).toHaveLength(1);
      expect(notes[0]).toContain("Table 'acme.cases' doesn't exist");
      expect(notes[0]).toContain("narrow");
    });

    it("keeps the machine's lines when the scenarios fail with different errors", async () => {
      const seen: CheckContext[] = [];
      const notes: string[] = [];
      const f = fakes([taggedPy("S1", "S2")], { readSource: async () => pairSource, runTagged: async () => ({ text: run(table, "assert 1 == 0") }), judgeRed: async (check) => (seen.push(check), { verdict: "proceed", problems: [] }) }, [words]);
      await buildTestsStep(f.deps)(context([two], { note: async (t: string) => void notes.push(t) }));
      expect(seen.map((c) => c.outputSource)).toEqual(["machine", "machine"]);
      expect(notes).toEqual([]);
    });
  });

  it("falls back to the writer's report when runTagged returns null", async () => {
    const seen: CheckContext[] = [];
    const f = fakes([taggedPy("S1")], { readSource: async () => exportSource, runTagged: async () => null, judgeRed: async (check) => (seen.push(check), { verdict: "proceed", problems: [] }) }, [writersWords]);
    await buildTestsStep(f.deps)(context([v2]));
    expect(seen[0]).toMatchObject({ output: writersWords.S1, outputSource: "writer" });
  });

  it("falls back to the writer's report for a scenario with no frame in its range", async () => {
    const seen: CheckContext[] = [];
    const f = fakes([taggedPy("S1")], { readSource: async () => exportSource, runTagged: async () => ({ text: "tests/test_cart.py:1: ImportError" }), judgeRed: async (check) => (seen.push(check), { verdict: "proceed", problems: [] }) }, [writersWords]);
    await buildTestsStep(f.deps)(context([v2]));
    expect(seen[0]).toMatchObject({ output: writersWords.S1, outputSource: "writer" });
  });

  it("takes a tagged test that passes in the machine's run as tautological, with no judge call", async () => {
    let judged = 0;
    const f = fakes([taggedPy("S1"), taggedPy("S1")], { readSource: async () => exportSource, runTagged: async () => ({ text: "tests/test_cart.py::test_export_lists_items PASSED\n1 passed in 0.1s" }), judgeRed: async () => (judged++, { verdict: "proceed", problems: [] }) }, [writersWords]);
    await buildTestsStep(f.deps)(context([v2]));
    expect(judged).toBe(0);
    expect(f.reviews[1]!.join(" ")).toMatch(/S1: the test passes without the behaviour/);
  });

  it("sends a red that fails at a setup assertion back with its line and the outcome", async () => {
    const f = fakes([taggedPy("S1"), taggedPy("S1")], {
      readSource: async () => checkoutSource,
      runTagged: async () => ({ text: checkoutRun }),
      judgeRed: async () => ({ verdict: "flag", problems: [RIGHT_REASON_PROBLEM] }),
    }, [writersWords]);
    await buildTestsStep(f.deps)(context([v2]));
    expect(f.reviews[1]!.join(" ")).toMatch(/S1: the test fails at line 7, an assertion before its last action/);
    expect(f.quotes[1]!.join(" ")).toContain("S1:");
  });

  it("accepts the same setup red after one send-back, with setupRed, and does not escalate", async () => {
    const f = fakes([taggedPy("S1"), taggedPy("S1")], {
      readSource: async () => checkoutSource,
      runTagged: async () => ({ text: checkoutRun }),
      judgeRed: async () => ({ verdict: "flag", problems: [RIGHT_REASON_PROBLEM] }),
    }, [writersWords]);
    const result = await buildTestsStep(f.deps)(context([v2]));
    expect(f.calls).toEqual(["writer", "writer", "commit", "checkpoint:red", "implement", "sweep"]);
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ testsStep: { status: "committed", scenarioTests: [{ scenario: "S1", file: "tests/test_cart.py", setupRed: true }] } });
  });

  it("puts the site, fails_at and the output source on the scenario.red_check row", async () => {
    const e = rows();
    const f = fakes([taggedPy("S1")], { readSource: async () => exportSource, runTagged: async () => ({ text: exportRun }), judgeRed: async () => ({ verdict: "proceed", problems: [], failsAt: "outcome_assertion" }) }, [writersWords]);
    await buildTestsStep(f.deps)(context([v2], { emit: e.emit }));
    expect(e.out).toContainEqual(["scenario.red_check", expect.objectContaining({ scenario: "S1", site: { kind: "action", line: 7 }, failsAt: "outcome_assertion", outputSource: "machine" })]);
  });

  it("proceeds on a confident split and says so on the card", async () => {
    const e = rows();
    let n = 0;
    const f = fakes([taggedPy("S1")], { readSource: async () => exportSource, runTagged: async () => ({ text: exportRun }), judgeRed: async () => (n++ === 0 ? { verdict: "flag", problems: [RIGHT_REASON_PROBLEM], confidence: 0.98 } : { verdict: "proceed", problems: [], confidence: 0.99 }) }, [writersWords]);
    await buildTestsStep(f.deps)(context([v2], { emit: e.emit }));
    expect(f.calls).toEqual(["writer", "commit", "checkpoint:red", "implement", "sweep"]);
    expect(e.out).toContainEqual(["red_check.split", { scenario: "S1" }]);
  });
});

describe("truth from the implementer's green", () => {
  const learnedBy = () => {
    const facts: Learned[] = [];
    return { facts, truth: { learned: async (fact: Learned) => (facts.push(fact), true) } };
  };
  const judged = { judgeRed: async () => ({ verdict: "proceed", problems: [], recordId: "red-7" }) };

  it("writes scenario_green truth when the tagged test turns green with the test file unchanged", async () => {
    const t = learnedBy();
    const f = fakes([tagged("S1")], { ...judged, truth: t.truth, git: { ...fakes([tagged("S1")]).deps.git, changedSince: async () => [] } });
    await buildTestsStep(f.deps)(context([v2]));
    expect(t.facts).toEqual([{ pack: "red_check", recordId: "red-7", label: { right_reason: { value: true } }, kind: "fact", source: "scenario_green", taskId: "abcdef12-0000" }]);
  });

  it("writes none when the test file changed", async () => {
    const t = learnedBy();
    const f = fakes([tagged("S1")], { ...judged, truth: t.truth, git: { ...fakes([tagged("S1")]).deps.git, changedSince: async () => ["web/cart.test.ts"] } });
    await buildTestsStep(f.deps)(context([v2]));
    expect(t.facts).toEqual([]);
  });
});
