import { type PlanContext, planOf } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { resumeLedger } from "@hardness/domain/build";
import type { TaskRow } from "@hardness/domain/tasks";
import type { StageContext, StageResult } from "@application/shared/ports.ts";
import { councilDue, COVERAGE_ROUNDS, PLAN_ROUNDS, type PlanDeps, planStage } from "../plan.ts";

const slices = [{ title: "guard j", est_loc: 12, touchpoints: ["board/src/keys.rs"], acceptance: ["no panic", "stays selected"] }];
const record = { source: "manual", kind: "bug", goal: "Stop the panic", size: "small", urgency: "high", risk: "medium", signals: {}, qa: [], decision: "plan", reason: "r", at: "2026-11-04T00:00:00.000Z", model: "m" };
const task = { id: "t1", title: "Panic", description: "d", criteria: ["no panic"], repoPath: "/repo", record } as unknown as TaskRow;
const context = (over: Partial<StageContext> = {}): StageContext => ({
  task, stage: "test_design", attempt: 1, runId: "r1", approvals: [], signal: new AbortController().signal,
  started: async () => {}, resume: { container: "c", inputCommit: null }, engine: "claude:opus", ...over,
});

const planned = (over: Record<string, unknown> = {}): StageResult => ({
  outcome: "pass",
  detail: { summary: "planned", brief: "Guard the empty list", criteria: ["no panic", "stays selected"], assumptions: ["machine only"], slices, rollback: "revert the commit", ...over },
  events: [{ at: "t", kind: "stage.note", payload: { from: "plan" } }],
  usage: { turns: 3, costUsd: 0.5 },
  run: { containerId: "plan-container", transcriptPath: "/runs/r1-plan/transcript.log" },
});
const cased = (...criteria: Array<string | null>): StageResult => ({
  outcome: "pass",
  detail: { summary: "designed", cases: criteria.map((criterion, i) => ({ title: `case ${i}`, criterion, approach: "run it" })) },
  events: [{ at: "t", kind: "stage.note", payload: { from: "tests" } }],
  usage: { turns: 2, costUsd: 0.25 },
  artifacts: [{ kind: "log", path: "/a", label: "a", sha256: "x" } as never],
  run: { containerId: "tests-container", transcriptPath: "/runs/r1-tests/transcript.log" },
});

/** v2 scenarios by criterion id: `S1`... in order, each `[ref, type]` (type happy when left out). */
const scenes = (...rows: Array<[string] | [string, string]>): StageResult => ({
  outcome: "pass",
  detail: { summary: "designed", cases: rows.map(([ref, type], i) => ({ id: `S${i + 1}`, title: `s${i + 1}`, criterion: null, criterion_ref: ref, type: type ?? "happy", approach: "a" })) },
  events: [{ at: "t", kind: "stage.note", payload: { from: "tests" } }],
});
const notPinned = { pins: { value: false, p: 0.05 }, redundancy: { score: 0, confidence: 0.9 }, untestable: { value: false, p: 0.05 } };

const good = {
  risk_score: { blast_radius: { score: 0, confidence: 0.9 }, reversibility: { score: 0, confidence: 0.9 }, data_sensitivity: { score: 0, confidence: 0.9 }, complexity: { choice: "S", confidence: 0.9 } },
  coverage_check: { pins: { value: true, p: 0.95 }, redundancy: { score: 0, confidence: 0.9 }, untestable: { value: false, p: 0.05 } },
  plan_check: { fits_record: { score: 2, confidence: 0.9 }, risk_appropriate: { value: true, p: 0.95 } },
};
const bad = { ...good.plan_check, risk_appropriate: { value: false, p: 0.05 } };
const mapped = (over: Record<string, unknown> = {}): StageResult => ({
  outcome: "pass",
  detail: { summary: "mapped", map: { components: ["board keys"], files: ["board/src/keys.rs"], owners: ["@marta"], confidence: 0.8 }, ...over },
  events: [{ at: "t", kind: "stage.note", payload: { from: "map" } }],
  usage: { turns: 1, costUsd: 0.01 },
});
// What the stage hands on after parsing: a plain-string file reads as a file to change.
const theMap = { components: ["board keys"], files: [{ path: "board/src/keys.rs", role: "change" }], entry_points: [], owners: ["@marta"], confidence: 0.8 };
const withGraph = { graph: { stampOf: async () => ({ commit: "c" }) } };
const located = (over: Record<string, unknown> = {}) => ({ files: ["board/src/keys.rs"], symbols: ["handleKey"], components: ["board keys"], confidence: 0.6, owners: [{ path: "board/src/keys.rs", owners: ["@marta"] }], codeowners: true, stale: false, behind: 3, ...over });
const locating = (over: Record<string, unknown> | null = {}) => ({ graph: { stampOf: async () => ({ commit: "c" }), locate: async () => (over === null ? null : located(over)) } });

/** A council member's answer: a summary and findings (none is silence). */
const member = (summary: string, findings: Array<{ title: string; body?: string }> = []): StageResult => ({
  outcome: "pass",
  detail: { summary, findings: findings.map((f) => ({ path: "plan", line: 1, severity: "security", title: f.title, body: f.body ?? "why", confidence: 0.9 })) },
  events: [{ at: "t", kind: "stage.note", payload: { from: "council" } }],
  usage: { turns: 1, costUsd: 0.1 },
});
const silent = (): StageResult => member("nothing to add");

interface Call { pack: string; runId: string; context: StageContext; plan?: PlanContext }
const fastTask = { ...task, record: { ...record, decision: "fast_lane", risk: "low" } } as unknown as TaskRow;
const needsFull: StageResult = { outcome: "pass", detail: { summary: "a second component appears", needsFullPlan: true }, events: [{ at: "t", kind: "stage.note", payload: { from: "fast" } }] };

function setup(script: { design_spec?: StageResult[]; plan?: StageResult[]; test_design?: StageResult[]; plan_fast?: StageResult[]; test_design_fast?: StageResult[]; code_map?: StageResult[]; council_security?: StageResult[]; council_second?: StageResult[]; answers?: Partial<Record<"risk_score" | "coverage_check" | "plan_check", Array<Record<string, unknown> | Error>>> } = {}, over: Partial<PlanDeps> = {}) {
  const calls: Call[] = [];
  const decided: Array<{ pack: string; plan: PlanContext; repo: string | null }> = [];
  const queues = {
    design_spec: [...(script.design_spec ?? [specced()])],
    plan: [...(script.plan ?? [planned()])],
    test_design: [...(script.test_design ?? [cased("no panic", "stays selected")])],
    plan_fast: [...(script.plan_fast ?? [planned()])],
    test_design_fast: [...(script.test_design_fast ?? [cased("no panic", "stays selected")])],
    code_map: [...(script.code_map ?? [mapped()])],
    council_security: [...(script.council_security ?? [silent()])],
    council_second: [...(script.council_second ?? [silent()])],
  };
  const answers = Object.fromEntries((["risk_score", "coverage_check", "plan_check"] as const).map((p) => [p, [...(script.answers?.[p] ?? [])]]));
  const deps: PlanDeps = {
    runPack: async (pack, ctx, extra) => {
      calls.push({ pack, runId: ctx.runId, context: ctx, ...(extra.plan ? { plan: extra.plan } : {}) });
      const queue = queues[pack];
      return queue.length > 1 ? queue.shift()! : queue[0]!;
    },
    decide: async (pack, plan, repo) => {
      decided.push({ pack, plan, repo });
      const next = answers[pack]!.length > 1 ? answers[pack]!.shift()! : (answers[pack]![0] ?? good[pack]);
      if (next instanceof Error) throw next;
      return next;
    },
    policies: { for: async () => ({ decisions: {}, graph: true }) },
    log: () => {},
    ...over,
  };
  return { run: planStage(deps), calls, decided, deps };
}

describe("planStage's code map", () => {
  it("runs code_map first, under <runId>-map, when the repo has a graph, and hands the map to the planner and every decision", async () => {
    const { run, calls, decided } = setup({}, withGraph);
    const result = await run(context());
    expect(calls.map((c) => [c.pack, c.runId])).toEqual([["code_map", "r1-map"], ["plan", "r1-plan"], ["test_design", "r1-tests-1"]]);
    expect(calls[1]!.plan).toMatchObject({ record, map: theMap });
    for (const d of decided.filter((k) => k.pack !== "coverage_check")) expect(d.plan).toMatchObject({ map: theMap });
    expect(result.detail).toMatchObject({ map: theMap });
    expect(result.events).toContainEqual({ at: "t", kind: "stage.note", payload: { from: "map" } });
    expect(result.usage?.turns).toBe(6);
  });

  it("seeds the mapper with the graph's shortlist (files, symbols, components, owners) and says nothing is stale when the graph is current", async () => {
    const { run, calls } = setup({}, locating());
    const result = await run(context());
    expect(calls[0]).toMatchObject({ pack: "code_map", plan: { record, shortlist: { files: ["board/src/keys.rs"], symbols: ["handleKey"], components: ["board keys"], owners: ["@marta"] } } });
    expect(result.detail).toMatchObject({ map: { ...theMap, stale: false, behind: 3 }, flagged: [] });
    expect(result.detail).not.toHaveProperty("mapNote");
  });

  it("looks the goal up in the graph with the ticket's title and description and the repo's stale bar", async () => {
    const seen: Array<{ text: string; options?: { staleCommits?: number } }> = [];
    const graph = { stampOf: async () => ({ commit: "c" }), locate: async (_repo: string, text: string, options?: { staleCommits?: number }) => { seen.push({ text, options }); return located(); } };
    const repo = { policies: { for: async () => ({ decisions: {}, graph: true, factory: { plan: { coverage_rounds: 3, plan_check_retries: 2 }, graph: { stale_commits: 7, first_build_minutes: 10 } } }) } };
    await setup({}, { graph, ...repo }).run(context());
    expect(seen).toEqual([{ text: "Panic\nd", options: { staleCommits: 7 } }]);
  });

  it("waits for the repository's graph before it maps, and escalates as an environment problem when it cannot be built", async () => {
    const waited: string[] = [];
    const ok = setup({}, { ...locating(), graphReady: async (i: { skip: boolean }) => (waited.push(`ready skip=${i.skip}`), { state: "ready" as const }) });
    expect((await ok.run(context())).outcome).not.toBe("escalated");
    expect(waited).toEqual(["ready skip=false"]);
    const broken = setup({}, { ...locating(), graphReady: async () => ({ state: "failed" as const, reason: "exit code 1" }) });
    const result = await broken.run(context());
    expect(result).toMatchObject({ outcome: "escalated", detail: { escalation: "env_broken", envBroken: true, reason: expect.stringContaining("exit code 1") } });
    expect(broken.calls).toHaveLength(0);
  });

  it("seeds the mapper's shortlist with the files earlier cards declared outside the map, after what the goal located", async () => {
    const graph = { stampOf: async () => ({ commit: "c" }), locate: async () => located(), pastMisses: async () => ["board/src/keys.rs", "docs/extra.md"] };
    const { calls } = await (async () => { const t = setup({}, { graph }); await t.run(context()); return t; })();
    expect(calls[0]!.plan?.shortlist?.files).toEqual(["board/src/keys.rs", "docs/extra.md"]);
    const none = { stampOf: async () => ({ commit: "c" }), locate: async () => null, pastMisses: async () => ["only/misses.ts"] };
    const t2 = setup({}, { graph: none });
    await t2.run(context());
    expect(t2.calls[0]!.plan?.shortlist).toMatchObject({ files: ["only/misses.ts"], symbols: [], components: [], owners: [] });
  });

  it("flags a stale map on the gate with how far behind the graph is", async () => {
    const { run } = setup({}, locating({ stale: true, behind: 120 }));
    const result = await run(context());
    expect(result.detail).toMatchObject({ map: { stale: true, behind: 120 }, flagged: ["map stale"] });
  });

  it("goes on with an unseeded mapper and an unmarked map when the graph cannot locate", async () => {
    const { run, calls } = setup({}, locating(null));
    const result = await run(context());
    expect(calls[0]!.plan?.shortlist).toBeUndefined();
    expect(result.detail?.map).toEqual(theMap);
    const throwing = { graph: { stampOf: async () => ({ commit: "c" }), locate: async () => { throw new Error("graph unreadable"); } } };
    expect((await setup({}, throwing).run(context())).detail?.map).toEqual(theMap);
  });

  it("says on the gate that there is no map when the repo has no graph, or the mapper gave none", async () => {
    const none = await setup().run(context());
    expect(none.detail).toMatchObject({ map: null, mapNote: expect.stringMatching(/no code graph/i) });
    const failed = await setup({ code_map: [{ outcome: "fail", detail: { error: "timed out" } }] }, withGraph).run(context());
    expect(failed.detail).toMatchObject({ map: null, mapNote: expect.stringMatching(/code map could not be made/i) });
  });

  it("keeps the first 40 files and entry points of a map and drops what is not a plain repo path, the plan check naming it", async () => {
    const files = [{ path: "**", role: "change" }, { path: "/etc/passwd", role: "read" }, ...Array.from({ length: 60 }, (_, i) => ({ path: `src/f${i}.ts`, role: "change" }))];
    const entry_points = ["keys::handle", "src/*", ...Array.from({ length: 60 }, (_, i) => `e${i}`)];
    const big = { outcome: "pass" as const, detail: { summary: "mapped", map: { components: ["c"], files, entry_points, owners: ["@marta"], confidence: 0.8 } } };
    const { run } = setup({ code_map: [big], plan: [planned({ slices: [{ title: "g", est_loc: 1, touchpoints: ["src/f0.ts"], acceptance: ["no panic", "stays selected"] }] })] }, withGraph);
    const result = await run(context());
    const map = result.detail?.map as { files: Array<{ path: string }>; entry_points: string[]; dropped: string[] };
    expect(map.files).toHaveLength(40);
    expect(map.files[0]!.path).toBe("src/f0.ts");
    expect(map.entry_points).toHaveLength(40);
    expect(map.entry_points.slice(0, 2)).toEqual(["keys::handle", "e0"]);
    expect(map.dropped).toEqual(["**", "/etc/passwd", "src/*"]);
    expect(result.detail?.planIssues).toEqual([expect.stringMatching(/code map named a path that is not a plain repo-relative path: \*\*/), expect.stringMatching(/\/etc\/passwd/), expect.stringMatching(/src\/\*/)]);
  });

  it("does not call code_map without a graph, or with the repo's graph off, and the detail says map null", async () => {
    for (const over of [{}, { graph: { stampOf: async () => null } }, { ...withGraph, policies: { for: async () => ({ decisions: {}, graph: false }) } }]) {
      const { run, calls, decided } = setup({}, over);
      const result = await run(context());
      expect(calls.map((c) => c.pack)).toEqual(["plan", "test_design"]);
      expect(calls[0]!.plan?.map ?? null).toBeNull();
      for (const d of decided) expect(d.plan.map ?? null).toBeNull();
      expect(result.detail).toMatchObject({ map: null });
    }
  });

  it("goes on without a map when code_map fails, and says why in the log", async () => {
    const lines: string[] = [];
    const { run, calls } = setup({ code_map: [{ outcome: "fail", detail: { error: "timed out" } }] }, { ...withGraph, log: (l) => lines.push(l) });
    const result = await run(context());
    expect(calls.map((c) => c.pack)).toEqual(["code_map", "plan", "test_design"]);
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ map: null });
    expect(lines).toEqual([expect.stringContaining("code_map")]);
  });

  it("keeps the map on the planner's re-runs", async () => {
    const { run, calls } = setup({ answers: { plan_check: [bad, good.plan_check] } }, withGraph);
    await run(context());
    const replans = calls.filter((c) => c.pack === "plan");
    expect(replans).toHaveLength(2);
    expect(replans[1]!.plan).toMatchObject({ map: theMap, round: 2 });
  });

  describe("the plan check's facts, by script", () => {
    const outside = planned({ slices: [{ title: "guard j", est_loc: 12, touchpoints: ["board/src/other.rs"], acceptance: ["no panic", "stays selected"] }] });

    it("sends the planner back with a step's file the map does not name, only when a map exists", async () => {
      const withMap = setup({ plan: [outside] }, withGraph);
      const result = await withMap.run(context());
      const replans = withMap.calls.filter((c) => c.pack === "plan");
      expect(replans.length).toBeGreaterThan(1);
      expect(replans[1]!.plan?.review).toEqual([expect.stringMatching(/P1 touches board\/src\/other\.rs.*code map/)]);
      expect(result.detail).toMatchObject({ verdicts: { plan: "flag" }, planIssues: [expect.stringMatching(/other\.rs/)] });
      const noMap = setup({ plan: [outside] });
      const clean = await noMap.run(context());
      expect(noMap.calls.filter((c) => c.pack === "plan")).toHaveLength(1);
      expect(clean.detail).toMatchObject({ verdicts: { plan: "proceed" }, flagged: [], planIssues: [] });
    });

    it("puts the plan's groups on the gate: how many, their sizes in steps and the largest, and a plan that says nothing is one group", async () => {
      const step = (title: string, file: string, needs?: number[]) => ({ title, est_loc: 5, touchpoints: [file], acceptance: ["no panic", "stays selected"], ...(needs ? { needs } : {}) });
      const apart = setup({ plan: [planned({ slices: [step("a", "board/src/a.rs", []), step("b", "board/src/b.rs", []), step("c", "board/src/c.rs", [2])] })] });
      expect((await apart.run(context())).detail?.groups).toEqual({ count: 2, sizes: [1, 2], largest: 2 });
      const old = setup({ plan: [planned({ slices: [step("a", "board/src/a.rs"), step("b", "board/src/b.rs")] })] });
      expect((await old.run(context())).detail?.groups).toEqual({ count: 1, sizes: [2], largest: 2 });
    });

    it("sends the planner back for a need that is not an earlier step, and only notes a step that reads another's new file without needing it", async () => {
      const stepsWith = (needsB: number[], droppedB: number[] = []) => [
        { title: "make", description: "make", est_loc: 5, files: ["board/src/cap.rs"], new_files: ["board/src/cap.rs"], done_when: ["no panic"], touchpoints: ["board/src/cap.rs"], acceptance: ["no panic"], needs: [] },
        { title: "use", description: "use", est_loc: 5, files: ["board/src/keys.rs"], done_when: ["stays selected: board/src/keys.rs calls board/src/cap.rs"], touchpoints: ["board/src/keys.rs"], acceptance: ["stays selected"], needs: needsB, ...(droppedB.length ? { dropped_needs: droppedB } : {}) },
      ];
      const note = setup({ plan: [planned({ steps: stepsWith([]) })] });
      const noted = await note.run(context());
      expect(note.calls.filter((c) => c.pack === "plan")).toHaveLength(1);
      expect(noted.detail).toMatchObject({ planIssues: [], planNotes: [expect.stringMatching(/P2's done_when names board\/src\/cap\.rs, a new file of P1/)], verdicts: { plan: "proceed" } });
      const bad = setup({ plan: [planned({ steps: stepsWith([1], [3]) })] });
      const flagged = await bad.run(context());
      expect(bad.calls.filter((c) => c.pack === "plan")[1]!.plan?.review).toEqual([expect.stringMatching(/P2 needs step 3, which is not a step of the plan/)]);
      expect(flagged.detail).toMatchObject({ verdicts: { plan: "flag" }, planIssues: [expect.stringMatching(/P2 needs step 3/)] });
    });

    it("lets a step declare a new file instead", async () => {
      const declared = planned({ steps: [{ title: "guard j", description: "guard j", est_loc: 12, files: ["board/src/other.rs"], new_files: ["board/src/other.rs"], done_when: ["no panic", "stays selected"], touchpoints: ["board/src/other.rs"], acceptance: ["no panic", "stays selected"] }] });
      const { run, calls } = setup({ plan: [declared] }, withGraph);
      const result = await run(context());
      expect(calls.filter((c) => c.pack === "plan")).toHaveLength(1);
      expect(result.detail).toMatchObject({ planIssues: [], verdicts: { plan: "proceed" } });
    });

    it("sends the planner back for a missing rollback and for a criterion no step's done_when names, without asking a model", async () => {
      const lines: string[] = [];
      const { run, calls } = setup({ plan: [planned({ rollback: "" , slices: [{ title: "g", est_loc: 1, touchpoints: ["board/src/keys.rs"], acceptance: ["no panic"] }] })] }, { decide: null, log: (l) => lines.push(l) });
      const result = await run(context());
      expect(calls.filter((c) => c.pack === "plan").length).toBe(PLAN_ROUNDS + 1);
      expect(calls.filter((c) => c.pack === "plan")[1]!.plan?.review).toEqual(["C2 appears in no step's done_when: stays selected", "the plan has no rollback"]);
      expect(result.detail?.planIssues).toEqual(["C2 appears in no step's done_when: stays selected", "the plan has no rollback"]);
    });

    it("adds the script's issues to the decision's: either sends the planner back, and a decision that proceeds does not clear the script", async () => {
      const { run, calls } = setup({ plan: [outside, planned()], answers: { plan_check: [bad] } }, withGraph);
      await run(context());
      expect(calls.filter((c) => c.pack === "plan")[1]!.plan?.review).toEqual([expect.stringMatching(/other\.rs/), expect.stringMatching(/appropriate to its medium risk/)]);
    });
  });

  it("gives plan_check the record, the scenarios, the map, the risk and the steps, without the plan's brief, assumptions or rollback", async () => {
    const { run, decided } = setup({}, withGraph);
    await run(context());
    const input = decided.find((d) => d.pack === "plan_check")!.plan;
    expect(input).toMatchObject({ record, brief: "", assumptions: [], slices, cases: [{ title: "case 0" }, { title: "case 1" }], map: theMap, risk: { level: "medium" } });
    expect(input).not.toHaveProperty("rollback");
    expect(input.criteria).toEqual(["no panic", "stays selected"]);
  });

  it("reads a plan_check answer written before risk_appropriate: it is judged on the questions it has", async () => {
    const v1 = { fits_record: { score: 2, confidence: 0.9 }, slices_cover_criteria: { value: true, p: 0.95 }, rollback_stated: { value: true, p: 0.95 }, touchpoints_in_map: { value: true, p: 0.95 } };
    const { run } = setup({ answers: { plan_check: [v1] } });
    const result = await run(context());
    expect(result.detail).toMatchObject({ verdicts: { plan: "proceed" }, flagged: [] });
  });

});

describe("planStage", () => {
  it("runs the planner, the test designer, then coverage, plan and risk decisions, and returns the plan for the one approval", async () => {
    const { run, calls, decided } = setup();
    const result = await run(context());
    expect(calls.map((c) => c.pack)).toEqual(["plan", "test_design"]);
    expect(decided.map((d) => d.pack)).toEqual(["risk_score", "coverage_check", "plan_check"]);
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({
      brief: "Guard the empty list", criteria: ["no panic", "stays selected"], assumptions: ["machine only"], slices, rollback: "revert the commit",
      cases: [{ title: "case 0", criterion: "no panic" }, { title: "case 1", criterion: "stays selected" }],
      risk: { level: "medium", scores: { blast_radius: 0, reversibility: 0, data_sensitivity: 0 } },
      verdicts: { coverage: "proceed", plan: "proceed", risk: "proceed" },
      rounds: { tests: 1, plan: 1 },
      flagged: [],
      lane: "full",
    });
    expect(result.detail).not.toHaveProperty("outcome");
    expect(result.detail).not.toHaveProperty("laneNote");
  });

  it("stores the v2.2 Plan on the gate beside today's keys: ids by position, out of scope, migration, flags, a version", async () => {
    const steps = [{ title: "guard j", description: "guard j", est_loc: 12, files: ["board/src/keys.rs", "board/src/keys_new.rs"], new_files: ["board/src/keys_new.rs"], done_when: ["no panic", "stays selected"], touchpoints: ["board/src/keys.rs", "board/src/keys_new.rs"], acceptance: ["no panic", "stays selected"] }];
    const { run } = setup({ plan: [planned({ steps, outOfScope: ["the help text"], migration: "none", flags: ["guard_j"], slices: [{ title: "guard j", est_loc: 12, touchpoints: ["board/src/keys.rs", "board/src/keys_new.rs"], acceptance: ["no panic", "stays selected"] }] })] });
    const result = await run(context());
    expect(result.detail).toMatchObject({
      brief: "Guard the empty list", criteria: ["no panic", "stays selected"], rollback: "revert the commit",
      slices: [{ title: "guard j", touchpoints: ["board/src/keys.rs", "board/src/keys_new.rs"] }],
      plan: {
        goal: "Guard the empty list",
        steps: [{ id: "P1", description: "guard j", files: ["board/src/keys.rs", "board/src/keys_new.rs"], new_files: ["board/src/keys_new.rs"], done_when: ["no panic", "stays selected"] }],
        acceptance_criteria: [{ id: "C1", text: "no panic" }, { id: "C2", text: "stays selected" }],
        out_of_scope: ["the help text"], assumptions: ["machine only"], rollback: "revert the commit", migration: "none", flags: ["guard_j"], version: 1,
      },
    });
  });

  it("builds the Plan from a v1 planner answer (slices only): steps from the slices, no migration or flags, version 1", async () => {
    const result = await setup().run(context());
    expect(result.detail?.plan).toMatchObject({ steps: [{ id: "P1", title: "guard j", files: ["board/src/keys.rs"], done_when: ["no panic", "stays selected"] }], out_of_scope: [], version: 1 });
    expect(result.detail?.plan).not.toHaveProperty("migration");
    expect(result.detail?.plan).not.toHaveProperty("flags");
  });

  it("raises the Plan's version with every planner re-run", async () => {
    const { run } = setup({ answers: { plan_check: [bad, bad, good.plan_check] } });
    const result = await run(context());
    expect(result.detail).toMatchObject({ rounds: { plan: 3 }, plan: { version: 3 } });
  });

  it("reads a risk_score answer without the complexity question: the level comes from the three scores and the complexity is left out", async () => {
    const { complexity: _omitted, ...old } = good.risk_score;
    const { run } = setup({ answers: { risk_score: [{ ...old, blast_radius: { score: 2, confidence: 0.9 }, reversibility: { score: 2, confidence: 0.9 } }] } });
    const result = await run(context());
    expect(result.detail).toMatchObject({ risk: { level: "medium", product: 9 }, verdicts: { risk: "proceed" } });
    expect((result.detail?.risk as Record<string, unknown>).complexity).toBeUndefined();
    expect(result.detail?.flagged).toEqual([]);
  });

  it("runs each sub-run under a derived run id, not resumable and not pinned to the stage's engine", async () => {
    const { run, calls } = setup();
    await run(context());
    expect(calls.map((c) => c.runId)).toEqual(["r1-plan", "r1-tests-1"]);
    for (const call of calls) expect(call.context).toMatchObject({ stage: "test_design", started: undefined, resume: undefined, engine: undefined });
  });

  it("hands the test designer the criteria and the goal, and the decisions the plan with its scenarios and the record", async () => {
    const { run, calls, decided } = setup();
    await run(context());
    // The designer is handed the criteria and the record's goal, never the steps, the brief, the assumptions, the map or the risk.
    expect(calls[1]!.plan).toEqual({ record, brief: "", criteria: ["no panic", "stays selected"], assumptions: [], slices: [], round: 1 });
    for (const d of decided.filter((k) => k.pack === "plan_check")) expect(d.plan).toMatchObject({ record, brief: "", slices, cases: [{ title: "case 0" }, { title: "case 1" }] });
    expect(decided[0]!.repo).toBe("/repo");
  });

  describe("a person's raised risk survives a re-plan", () => {
    const approval = (overrides: unknown, kind = "awaiting_approval") => ({ kind, decision: "sent_back", requested: { overrides } }) as never;

    it("takes the higher of the raised level and the scored one as the floor, written to risk.machine, so the new gate is high too", async () => {
      const raised = approval({ risk: { level: "high", reason: "touches billing", applied: true } });
      const result = await setup({}, { policies: { for: async () => ({ decisions: {}, factory: { plan: { coverage_rounds: 3, plan_check_retries: 2, approvers: { low: 1, medium: 1, high: 2, outside_owning_team: true } } } }) } }).run(context({ approvals: [approval({ risk: { level: "low", reason: "r", applied: false } }), raised] }));
      expect(result.detail).toMatchObject({ risk: { level: "high", machine: "high" }, approvalRule: { needed: 2 } });
    });

    it("ignores a lowered override (kept, not applied) and a gate that is not the plan's, and never lowers the scored level", async () => {
      const lowered = approval({ risk: { level: "low", reason: "behind a flag", applied: false } });
      expect((await setup().run(context({ approvals: [lowered] }))).detail).toMatchObject({ risk: { level: "medium", machine: "medium" } });
      const elsewhere = approval({ risk: { level: "high", reason: "r", applied: true } }, "awaiting_ship");
      expect((await setup().run(context({ approvals: [elsewhere] }))).detail).toMatchObject({ risk: { level: "medium" } });
      const low = approval({ risk: { level: "medium", reason: "r", applied: true } });
      const high = { ...task, record: { ...record, risk: "high" } } as unknown as TaskRow;
      expect((await setup().run(context({ task: high, approvals: [low] }))).detail).toMatchObject({ risk: { level: "high" } });
    });

    it("reads a malformed override as none", async () => {
      for (const bad of [{ risk: { level: "huge", applied: true } }, { risk: "high" }, null, "x"]) {
        expect((await setup().run(context({ approvals: [approval(bad)] }))).detail).toMatchObject({ risk: { level: "medium" } });
      }
    });
  });

  describe("a plan that reaches the control plane", () => {
    const lowTask = { ...task, record: { ...record, risk: "low" } } as unknown as TaskRow;
    const touching = (...files: string[]) => planned({ slices: [{ title: "g", est_loc: 3, touchpoints: files, acceptance: ["no panic", "stays selected"] }] });

    it.each([".github/workflows/release.yml", "CODEOWNERS", "luna.yaml", "pnpm-lock.yaml", "docs/CODEOWNERS"])("raises a low risk to high when a step touches %s, and the approvers rule reads it", async (file) => {
      const { run } = setup({ plan: [touching("board/src/keys.rs", file)] }, { policies: { for: async () => ({ decisions: {}, factory: { plan: { coverage_rounds: 3, plan_check_retries: 2, approvers: { low: 1, medium: 1, high: 2, outside_owning_team: true } } } }) } });
      const result = await run(context({ task: lowTask }));
      expect(result.detail).toMatchObject({ risk: { level: "high", machine: "high" }, approvalRule: { needed: 2 }, riskRaised: expect.stringContaining(file) });
    });

    it("leaves an ordinary plan's level alone, and never lowers a high one", async () => {
      const calm = await setup({ plan: [touching("board/src/keys.rs")] }).run(context({ task: lowTask }));
      expect(calm.detail).toMatchObject({ risk: { level: "low" }, approvalRule: { needed: 1 } });
      expect(calm.detail).not.toHaveProperty("riskRaised");
      const high = { ...task, record: { ...record, risk: "high" } } as unknown as TaskRow;
      expect((await setup({ plan: [touching("CODEOWNERS")] }).run(context({ task: high }))).detail).toMatchObject({ risk: { level: "high" } });
    });

    it("reads the files the fast lane's plan names too", async () => {
      const lowFast = { ...fastTask } as unknown as TaskRow;
      const result = await setup({ plan_fast: [touching(".github/workflows/ci.yml")] }).run(context({ task: lowFast }));
      expect(result.detail).toMatchObject({ risk: { level: "high" } });
    });

    it("flags a step file outside the map's change and test files: a file the map marks read, or does not name", async () => {
      const readOnly = { outcome: "pass" as const, detail: { summary: "m", map: { components: ["c"], files: [{ path: "board/src/keys.rs", role: "change" }, { path: "board/src/app.rs", role: "read" }, { path: "board/src/keys_test.rs", role: "test" }], entry_points: [], owners: [], confidence: 0.8 } } };
      const outside = await setup({ code_map: [readOnly], plan: [touching("board/src/app.rs")] }, withGraph).run(context());
      expect(outside.detail?.flagged).toContain("plan outside map");
      const inside = await setup({ code_map: [readOnly], plan: [touching("board/src/keys.rs", "board/src/keys_test.rs")] }, withGraph).run(context());
      expect(inside.detail?.flagged).not.toContain("plan outside map");
      const created = planned({ steps: [{ title: "g", description: "g", est_loc: 3, files: ["board/src/new.rs"], new_files: ["board/src/new.rs"], done_when: ["no panic", "stays selected"], touchpoints: ["board/src/new.rs"], acceptance: ["no panic", "stays selected"] }] });
      expect((await setup({ code_map: [readOnly], plan: [created] }, withGraph).run(context())).detail?.flagged).not.toContain("plan outside map");
      // Without a map there is nothing to be outside of.
      expect((await setup({ plan: [touching("board/src/app.rs")] }).run(context())).detail?.flagged).not.toContain("plan outside map");
    });
  });

  describe("the map's owners", () => {
    const owning = (found: { owners: Array<{ path: string; owners: string[] }>; codeowners: boolean } | null | "throws") => ({
      graph: { stampOf: async () => ({ commit: "c" }), owners: async () => { if (found === "throws") throw new Error("boom"); return found; } },
    });
    const mapped2 = (owners: string[]) => ({ outcome: "pass" as const, detail: { summary: "m", map: { ...theMap, owners } } });

    it("comes from CODEOWNERS, not from what the mapper wrote, when the repository has the file", async () => {
      const deps = owning({ owners: [{ path: "board/src/keys.rs", owners: ["@marta", "@lee"] }], codeowners: true });
      const result = await setup({ code_map: [mapped2(["@guess"])] }, deps).run(context());
      expect(result.detail?.map).toMatchObject({ owners: ["@marta", "@lee"] });
    });

    it("keeps the mapper's list when there is no CODEOWNERS, or the lookup fails or gives nothing", async () => {
      for (const deps of [owning({ owners: [], codeowners: false }), owning(null), owning("throws")]) {
        const result = await setup({ code_map: [mapped2(["a. dev"])] }, deps).run(context());
        expect(result.detail?.map).toMatchObject({ owners: ["a. dev"] });
      }
    });
  });

  describe("who may approve", () => {
    const repo = (approvers = { low: 1, medium: 1, high: 3, outside_owning_team: true }) => ({ policies: { for: async () => ({ decisions: {}, graph: true, factory: { plan: { coverage_rounds: 3, plan_check_retries: 2, approvers } } }) } });
    const highTask = { ...task, record: { ...record, risk: "high" } } as unknown as TaskRow;
    const asked: string[][] = [];
    const codeowners = (owners: string[][] | null, codeownersFile = true) => ({
      stampOf: async () => ({ commit: "c" }),
      locate: async () => located(),
      owners: async (_repo: string, paths: string[]) => (asked.push(paths), owners === null ? null : { owners: owners.map((o, i) => ({ path: paths[i] ?? "x", owners: o })), codeowners: codeownersFile }),
    });

    it("reads the owners for the rule from CODEOWNERS for the map's change and test files and the plan's step files, never from the mapper", async () => {
      asked.length = 0;
      const map = { outcome: "pass" as const, detail: { summary: "m", map: { components: ["c"], files: [{ path: "board/src/keys.rs", role: "change" }, { path: "board/src/app.rs", role: "read" }, { path: "board/src/keys_test.rs", role: "test" }], entry_points: [], owners: ["@nobody"], confidence: 0.8 } } };
      const result = await setup({ code_map: [map] }, { graph: codeowners([["@marta"]]), ...repo() }).run(context({ task: highTask }));
      expect(asked.at(-1)!.sort()).toEqual(["board/src/keys.rs", "board/src/keys_test.rs"]);
      expect(result.detail).toMatchObject({ risk: { level: "high", machine: "high" }, approvalRule: { needed: 3, outside: "required", text: expect.stringMatching(/3 approvers.*marta.*attestation/s) } });
      expect(result.detail?.approvalRule).toMatchObject({ text: expect.not.stringContaining("@nobody") });
      expect(result.detail).toMatchObject({ ruleOwners: { state: "ok", owners: ["@marta"] } });
    });

    it("is not moved by what the mapper says the owners are: an empty list or a stranger changes nothing about the rule", async () => {
      for (const owners of [[], ["@nobody"]]) {
        const map = { outcome: "pass" as const, detail: { summary: "m", map: { components: ["c"], files: [{ path: "board/src/keys.rs", role: "change" }], entry_points: [], owners, confidence: 0.8 } } };
        const result = await setup({ code_map: [map] }, { graph: codeowners([["@marta"]]), ...repo() }).run(context({ task: highTask }));
        expect(result.detail).toMatchObject({ approvalRule: { outside: "required" }, ruleOwners: { state: "ok", owners: ["@marta"] } });
      }
    });

    it("skips the condition only when the repo has no CODEOWNERS or no rule matches, and says so", async () => {
      for (const deps of [codeowners([[]]), codeowners([["@a"]], false)]) {
        const result = await setup({}, { graph: deps, ...repo() }).run(context({ task: highTask }));
        expect(result.detail).toMatchObject({ approvalRule: { needed: 3, outside: "skipped", text: expect.stringMatching(/no CODEOWNERS rule matches/i) } });
      }
    });

    it("flags the gate and says the condition is not enforced when the owners could not be read: no port, no graph, a failed lookup", async () => {
      const failing = { ...codeowners([["@a"]]), owners: async () => { throw new Error("boom"); } };
      const noPort = { stampOf: async () => ({ commit: "c" }), locate: async () => located() };
      for (const graph of [codeowners(null), failing, noPort]) {
        const result = await setup({}, { graph, ...repo() }).run(context({ task: highTask }));
        expect(result.detail).toMatchObject({ approvalRule: { outside: "not_checked", text: expect.stringMatching(/could not be checked.*not enforced/i) }, ruleOwners: { state: "not_checked" } });
        expect(result.detail?.flagged).toEqual(expect.arrayContaining([expect.stringMatching(/^outside approver not checked: /)]));
      }
      // No graph at all (a repo without one): nothing to read, the condition is not enforced and the gate says so.
      const bare = await setup({}, repo()).run(context({ task: highTask }));
      expect(bare.detail).toMatchObject({ approvalRule: { outside: "not_checked" } });
    });

    it("asks one name of a plan that is not high, and does not flag the lookup", async () => {
      const medium = await setup({}, { graph: codeowners(null), ...repo() }).run(context());
      expect(medium.detail).toMatchObject({ approvalRule: { needed: 1, outside: "off", text: "Needs 1 approver." } });
      expect(medium.detail?.flagged).not.toEqual(expect.arrayContaining([expect.stringMatching(/outside approver/)]));
    });

    it("uses the diagram's numbers when the repo says nothing", async () => {
      const result = await setup({}, { graph: codeowners([["@marta"]]) }).run(context({ task: highTask }));
      expect(result.detail).toMatchObject({ approvalRule: { needed: 1, outside: "off" } });
    });
  });

  it("keeps the designer blind to the plan on every round and on the fast lane, and tells it only the gaps and its earlier scenarios", async () => {
    const { run, calls } = setup({ test_design: [cased("no panic"), cased("no panic", "stays selected")] }, withGraph);
    await run(context());
    const rounds = calls.filter((c) => c.pack === "test_design");
    expect(rounds).toHaveLength(2);
    expect(rounds[1]!.plan).toEqual({ record, brief: "", criteria: ["no panic", "stays selected"], assumptions: [], slices: [], cases: [{ title: "case 0", criterion: "no panic", approach: "run it" }], coverage_notes: ["C2 has no scenario: stays selected"], round: 2 });
    const fast = setup({}, withGraph);
    await fast.run(context({ task: fastTask }));
    expect(fast.calls.find((c) => c.pack === "test_design_fast")!.plan).toEqual({ record: fastTask.record, brief: "", criteria: ["no panic", "stays selected"], assumptions: [], slices: [], round: 1 });
  });

  it("scores the risk before the plan, from the record and the code map alone, and writes the plan knowing it", async () => {
    const answer = { blast_radius: { score: 2, confidence: 0.9 }, reversibility: { score: 2, confidence: 0.9 }, data_sensitivity: { score: 0, confidence: 0.9 }, complexity: { choice: "L", confidence: 0.8 } };
    const { run, calls, decided } = setup({ answers: { risk_score: [answer] } }, withGraph);
    const result = await run(context());
    // The order is the code map, risk_score, the plan, the scenarios; risk_score needs no plan.
    expect(calls.map((c) => c.pack)).toEqual(["code_map", "plan", "test_design"]);
    expect(decided[0]).toMatchObject({ pack: "risk_score", plan: { record, map: theMap, slices: [], brief: "" } });
    const risk = { level: "medium", product: 9, scores: { blast_radius: 2, reversibility: 2, data_sensitivity: 0 }, complexity: "L" };
    expect(calls[1]!.plan).toMatchObject({ record, risk });
    // The designer reads the criteria and the goal, not the risk the plan was written for.
    expect(calls[2]!.plan).not.toHaveProperty("risk");
    expect(result.detail).toMatchObject({ risk });
  });

  it("keeps the risk on the planner's re-runs and hands it to the plan check", async () => {
    const { run, calls, decided } = setup({ answers: { plan_check: [bad, good.plan_check] } });
    await run(context());
    for (const c of calls.filter((k) => k.pack === "plan")) expect(c.plan).toMatchObject({ risk: { level: "medium", product: 1 } });
    for (const d of decided.filter((k) => k.pack === "plan_check")) expect(d.plan).toMatchObject({ risk: { level: "medium" } });
    expect(decided.filter((d) => d.pack === "risk_score")).toHaveLength(1);
  });

  it("tells the test designer that the repository has no browser checks when it can get no browser run, and nothing otherwise (FT-001)", async () => {
    const asked: Array<string | null> = [];
    const none = setup({}, { browserChecks: async (repo) => (asked.push(repo), false) });
    await none.run(context());
    expect(none.calls.find((c) => c.pack === "test_design")!.plan).toMatchObject({ browser: "none" });
    expect(asked).toHaveLength(1);
    const web = setup({}, { browserChecks: async () => true });
    await web.run(context());
    expect(web.calls.find((c) => c.pack === "test_design")!.plan).not.toHaveProperty("browser");
    // A check that fails says nothing: the designer is not told to drop e2e on a guess.
    const broken = setup({}, { browserChecks: async () => Promise.reject(new Error("unreadable")) });
    await broken.run(context());
    expect(broken.calls.find((c) => c.pack === "test_design")!.plan).not.toHaveProperty("browser");
    const absent = setup();
    await absent.run(context());
    expect(absent.calls.find((c) => c.pack === "test_design")!.plan).not.toHaveProperty("browser");
  });

  it("re-runs the test designer with the criteria no case names, until they are all covered", async () => {
    const { run, calls, decided } = setup({ test_design: [cased("no panic"), cased("no panic", "stays selected")] });
    const result = await run(context());
    expect(calls.map((c) => [c.pack, c.runId])).toEqual([["plan", "r1-plan"], ["test_design", "r1-tests-1"], ["test_design", "r1-tests-2"]]);
    // The open criterion reaches the designer once, with its id, in the coverage notes (FT-013): no second list without ids.
    expect(calls[2]!.plan).toMatchObject({ round: 2, cases: [{ criterion: "no panic" }], coverage_notes: [expect.stringMatching(/^C2 has no scenario: stays selected/)] });
    expect(calls[2]!.plan).not.toHaveProperty("gaps");
    expect(decided.filter((d) => d.pack === "coverage_check")).toHaveLength(2);
    // coverage_check is told no gap: it reads the criteria and the scenarios and the machine counts the rest.
    expect(decided.find((d) => d.pack === "coverage_check")!.plan).toMatchObject({ criteria: ["no panic", "stays selected"], cases: [{ criterion: "no panic" }] });
    expect(result.detail).toMatchObject({ rounds: { tests: 2, plan: 1 }, flagged: [], cases: [{ criterion: "no panic" }, { criterion: "stays selected" }] });
  });

  describe("coverage by id", () => {
    const limited = planned({ criteria: ["no panic", "locks after five failures"], slices: [{ title: "guard j", est_loc: 12, touchpoints: ["board/src/keys.rs"], acceptance: ["no panic", "locks after five failures"] }] });

    it("sends the designer back when a criterion that names a limit or an error has no edge or failure scenario, with what is missing", async () => {
      const { run, calls } = setup({ plan: [limited], test_design: [scenes(["C1"], ["C2"]), scenes(["C1"], ["C2"], ["C2", "failure"])] });
      const result = await run(context());
      expect(calls.filter((c) => c.pack === "test_design")).toHaveLength(2);
      expect(calls[2]!.plan?.coverage_notes).toEqual([expect.stringMatching(/^C2: no `edge` or `failure` scenario; its text has "(locks|failures?)", a word that often marks a limit or an error\. Criterion: /)]);
      expect(calls[2]!.plan).toMatchObject({ round: 2, cases: [{ id: "S1" }, { id: "S2" }] });
      expect(result.detail).toMatchObject({ rounds: { tests: 2 }, coverageReport: { score: 1, gaps: [], thin: [] }, flagged: [] });
    });

    it("sends the designer back when coverage_check confidently says a scenario does not pin its criterion", async () => {
      const { run, calls, decided } = setup({ test_design: [scenes(["C1"], ["C2"])], answers: { coverage_check: [notPinned, good.coverage_check] } });
      const result = await run(context());
      expect(calls.filter((c) => c.pack === "test_design")).toHaveLength(2);
      expect(calls[2]!.plan?.coverage_notes).toEqual(["At least one scenario does not pin its criterion. The coverage check did not say which."]);
      expect(decided.filter((d) => d.pack === "coverage_check")).toHaveLength(2);
      expect(result.detail).toMatchObject({ verdicts: { coverage: "proceed" }, flagged: [] });
    });

    it("does not send the designer back for an unsure 'does not pin': that one is flagged for a person", async () => {
      const unsure = { ...notPinned, pins: { value: false, p: 0.4 } };
      const { run, calls } = setup({ test_design: [scenes(["C1"], ["C2"])], answers: { coverage_check: [unsure] } });
      const result = await run(context());
      expect(calls.filter((c) => c.pack === "test_design")).toHaveLength(1);
      expect(result.detail).toMatchObject({ flagged: ["coverage"] });
    });

    it(`stops after ${COVERAGE_ROUNDS} rounds and the gate shows what is still open`, async () => {
      const { run, calls } = setup({ test_design: [scenes(["C1"])] });
      const result = await run(context());
      expect(calls.filter((c) => c.pack === "test_design")).toHaveLength(COVERAGE_ROUNDS);
      expect(result.detail).toMatchObject({ flagged: ["coverage"], coverageReport: { score: 0.5, gaps: ["C2"], open: [expect.stringMatching(/stays selected/)] } });
    });

    it("carries the per-criterion coverage, the score and the repo's bar on the gate", async () => {
      const repo = { policies: { for: async () => ({ decisions: {}, factory: { plan: { coverage_rounds: 3, plan_check_retries: 2, coverage_score_min: 0.6 } } }) } };
      const { run } = setup({ test_design: [scenes(["C1"], ["C2"], ["C2", "edge"])] }, repo);
      const result = await run(context());
      expect(result.detail?.coverageReport).toEqual({
        score: 1, bar: 0.6, gaps: [], thin: [], untestable: [], open: [],
        per: [{ id: "C1", text: "no panic", scenarios: ["S1"], types: ["happy"] }, { id: "C2", text: "stays selected", scenarios: ["S2", "S3"], types: ["happy", "edge"] }],
      });
      const defaults = await setup({ test_design: [scenes(["C1"], ["C2"])] }).run(context());
      expect(defaults.detail?.coverageReport).toMatchObject({ bar: 0.85 });
    });

    it("flags the gate when the score is under the bar even after the last round", async () => {
      const repo = { policies: { for: async () => ({ decisions: {}, factory: { plan: { coverage_rounds: 1, plan_check_retries: 2, coverage_score_min: 0.9 } } }) } };
      const result = await setup({ test_design: [scenes(["C1"])] }, repo).run(context());
      expect(result.detail).toMatchObject({ flagged: ["coverage"], coverageReport: { score: 0.5, bar: 0.9 } });
    });

    it("leaves a criterion coverage_check confidently calls untestable out of the score and the loop", async () => {
      const untestable = { ...good.coverage_check, untestable: { value: true, p: 0.95 } };
      const { run, calls } = setup({ test_design: [scenes(["C1"])], answers: { coverage_check: [untestable] } });
      const result = await run(context());
      expect(calls.filter((c) => c.pack === "test_design")).toHaveLength(1);
      expect(result.detail).toMatchObject({ coverageReport: { score: 1, gaps: ["C2"], untestable: ["C2"] }, verdicts: { coverage: "flag" } });
      expect(result.detail?.flagged).toEqual(expect.arrayContaining(["coverage", "coverage: excused as untestable, not covered: C2 (stays selected)"]));
      expect(result.detail?.flagged).toHaveLength(2);
    });

    it("never lets an excused criterion leave the coverage verdict at proceed, whatever the decision's own bars say", async () => {
      const untestable = { ...good.coverage_check, untestable: { value: true, p: 0.95 } };
      const lax = { policies: { for: async () => ({ decisions: { coverage_check: { untestable: { proceed: 0, flag: 0 } } }, graph: true }) } };
      const { run } = setup({ test_design: [scenes(["C1"])], answers: { coverage_check: [untestable] } }, lax);
      const result = await run(context());
      expect(result.detail).toMatchObject({ coverageReport: { untestable: ["C2"] }, verdicts: { coverage: "flag" } });
      expect(result.detail?.flagged).toContain("coverage");
    });

    it("hands coverage_check the criteria with their ids and the scenarios, and no steps, brief, map, risk or record", async () => {
      const { run, decided } = setup({ test_design: [scenes(["C1"], ["C2"])] }, withGraph);
      await run(context());
      const input = decided.find((d) => d.pack === "coverage_check")!.plan;
      expect(input).toMatchObject({ record: null, brief: "", criteria: ["no panic", "stays selected"], assumptions: [], slices: [], cases: [{ id: "S1", criterion_ref: "C1" }, { id: "S2", criterion_ref: "C2" }] });
      expect(input).not.toHaveProperty("map");
      expect(input).not.toHaveProperty("risk");
    });
  });

  it(`stops after ${COVERAGE_ROUNDS} designer rounds and goes on, flagging coverage`, async () => {
    const { run, calls } = setup({ test_design: [cased("no panic")] });
    const result = await run(context());
    expect(calls.filter((c) => c.pack === "test_design")).toHaveLength(COVERAGE_ROUNDS);
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ flagged: ["coverage"], rounds: { tests: COVERAGE_ROUNDS } });
  });

  it("re-runs the planner with what the plan check found, then the designer again, up to the cap", async () => {
    const { run, calls, decided } = setup({ answers: { plan_check: [bad, good.plan_check] } });
    const result = await run(context());
    expect(calls.map((c) => [c.pack, c.runId])).toEqual([["plan", "r1-plan"], ["test_design", "r1-tests-1"], ["plan", "r1-plan-2"], ["test_design", "r1-tests-2"]]);
    expect(calls[2]!.plan).toMatchObject({ round: 2, review: [expect.stringMatching(/risk/i)], brief: "Guard the empty list" });
    expect(decided.filter((d) => d.pack === "plan_check")).toHaveLength(2);
    expect(result.detail).toMatchObject({ rounds: { tests: 2, plan: 2 }, verdicts: { plan: "proceed" }, flagged: [] });

    const stubborn = setup({ answers: { plan_check: [bad] } });
    const capped = await stubborn.run(context());
    expect(stubborn.calls.filter((c) => c.pack === "plan")).toHaveLength(PLAN_ROUNDS + 1);
    expect(capped.detail).toMatchObject({ verdicts: { plan: "flag" }, flagged: ["plan"], rounds: { plan: PLAN_ROUNDS + 1 } });
  });

  it("takes the designer's rounds and the planner's re-runs from the repo's luna.yaml `plan` section", async () => {
    const factory = (coverage_rounds: number, plan_check_retries: number) => ({ policies: { for: async () => ({ decisions: {}, factory: { plan: { coverage_rounds, plan_check_retries } } }) } });
    const fewer = setup({ test_design: [cased("no panic")] }, factory(1, 0));
    await fewer.run(context());
    expect(fewer.calls.filter((c) => c.pack === "test_design")).toHaveLength(1);
    const more = setup({ test_design: [cased("no panic")] }, factory(5, 2));
    await more.run(context());
    expect(more.calls.filter((c) => c.pack === "test_design")).toHaveLength(5);
    const noRetry = setup({ answers: { plan_check: [bad] } }, factory(3, 0));
    await noRetry.run(context());
    expect(noRetry.calls.filter((c) => c.pack === "plan")).toHaveLength(1);
    const four = setup({ answers: { plan_check: [bad] } }, factory(3, 4));
    await four.run(context());
    expect(four.calls.filter((c) => c.pack === "plan")).toHaveLength(5);
  });

  it("scores the risk with riskLevelOf and judges each verdict by the pack's bars and the repo's overrides", async () => {
    const risky = { blast_radius: { score: 2, confidence: 0.9 }, reversibility: { score: 2, confidence: 0.4 }, data_sensitivity: { score: 1, confidence: 0.9 }, complexity: { choice: "M", confidence: 0.9 } };
    const { run } = setup({ answers: { risk_score: [risky] } }, { policies: { for: async () => ({ decisions: { risk_score: { reversibility: { flag: 0.3 } } } }) } });
    const result = await run(context());
    expect(result.detail).toMatchObject({ risk: { level: "high", product: 18, scores: { blast_radius: 2, reversibility: 2, data_sensitivity: 1 } }, verdicts: { risk: "flag" }, flagged: expect.arrayContaining(["risk"]) });
    // The product, not the sum: 3 x 3 x 1 is medium though the three levels add to 7.
    const wide = { blast_radius: { score: 2, confidence: 0.9 }, reversibility: { score: 2, confidence: 0.9 }, data_sensitivity: { score: 0, confidence: 0.9 }, complexity: { choice: "M", confidence: 0.9 } };
    const { run: runWide } = setup({ answers: { risk_score: [wide] } });
    expect((await runWide(context())).detail).toMatchObject({ risk: { level: "medium", product: 9 } });
  });

  it("never rates the risk below triage's grade: a decision can raise it, not lower it", async () => {
    const mild = good.risk_score;
    const { run } = setup({ answers: { risk_score: [mild] } });
    const graded = { ...task, record: { ...(task.record ?? {}), risk: "high" } as TaskRow["record"] };
    const result = await run(context({ task: graded }));
    expect(result.detail).toMatchObject({ risk: { level: "high", scores: { blast_radius: 0, reversibility: 0, data_sensitivity: 0 } } });
  });

  it("ends needs_input with the questions when the planner or the designer asks, and calls nothing after", async () => {
    const ask: StageResult = { outcome: "needs_input", needsInput: [{ question: "Which OS?", recommended: "macOS" }], detail: { questions: [{ question: "Which OS?", recommended: "macOS" }] } };
    const first = setup({ plan: [ask] });
    expect(await first.run(context())).toMatchObject({ outcome: "needs_input", needsInput: [{ question: "Which OS?" }] });
    expect(first.calls.map((c) => c.pack)).toEqual(["plan"]);
    const second = setup({ test_design: [ask] });
    expect(await second.run(context())).toMatchObject({ outcome: "needs_input" });
    // Risk is scored before the planner; nothing else is decided after the designer asks.
    expect(second.decided.map((d) => d.pack)).toEqual(["risk_score"]);
  });

  it("ends the stage with a sub-run's failure or usage limit as it is, with the events so far", async () => {
    const failed: StageResult = { outcome: "fail", detail: { error: "timed out" } };
    expect(await setup({ plan: [failed] }).run(context())).toMatchObject({ outcome: "fail", detail: { error: "timed out" } });
    const limited = await setup({ test_design: [{ outcome: "fail", rateLimited: true }] }).run(context());
    expect(limited).toMatchObject({ outcome: "fail", rateLimited: true });
    expect(limited.events).toEqual([{ at: "t", kind: "stage.note", payload: { from: "plan" } }]);
  });

  it("skips a decision that cannot run (no credential, a failed call) with a log line, and the stage goes on", async () => {
    const lines: string[] = [];
    const { run } = setup({ answers: { risk_score: [new Error("no credential")] } }, { log: (l) => lines.push(l) });
    const result = await run(context());
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ verdicts: { coverage: "proceed", plan: "proceed", risk: "skipped" }, risk: { level: "medium", scores: {} } });
    expect(lines).toEqual([expect.stringContaining("risk_score")]);
    const none = await setup({}, { decide: null }).run(context());
    expect(none.detail).toMatchObject({ verdicts: { coverage: "skipped", plan: "skipped", risk: "skipped" }, risk: { level: "medium" } });
  });

  it("merges the sub-runs' events and artifacts, sums their usage, and keeps the last run's facts", async () => {
    const { run } = setup();
    const result = await run(context());
    expect(result.events).toEqual([{ at: "t", kind: "stage.note", payload: { from: "plan" } }, { at: "t", kind: "stage.note", payload: { from: "tests" } }]);
    expect(result.artifacts).toHaveLength(1);
    expect(result.usage).toEqual({ turns: 5, costUsd: 0.75 });
    expect(result.run).toMatchObject({ containerId: "tests-container" });
  });

  it("sums the sub-runs' tokens with every field, the cache writes too", async () => {
    const withTokens = (result: StageResult, tokens: NonNullable<NonNullable<StageResult["usage"]>["tokens"]>): StageResult => ({ ...result, usage: { ...result.usage!, tokens } });
    const { run } = setup({
      plan: [withTokens(planned(), { input: 100, output: 10, cached: 5, cacheWrite5m: 40 })],
      test_design: [withTokens(cased("no panic", "stays selected"), { input: 50, output: 5, cached: 1, cacheWrite1h: 7 })],
    });
    const result = await run(context());
    expect(result.usage?.tokens).toEqual({ input: 150, output: 15, cached: 6, cacheWrite5m: 40, cacheWrite1h: 7 });
  });

  it("falls back to the ticket's criteria when the planner gave none", async () => {
    const { run } = setup({ plan: [planned({ criteria: undefined })], test_design: [cased("no panic")] });
    const result = await run(context());
    expect(result.detail).toMatchObject({ criteria: ["no panic"], flagged: [] });
  });

  describe("the fast lane", () => {
    const fast = (script: Parameters<typeof setup>[0] = {}, over: Partial<PlanDeps> = {}) => setup(script, over);
    const ctx = () => context({ task: fastTask });

    it("plans and designs on the fast packs, skips coverage_check, runs plan_check once and risk_score", async () => {
      const { run, calls, decided } = fast();
      const result = await run(ctx());
      expect(calls.map((c) => [c.pack, c.runId])).toEqual([["plan_fast", "r1-plan"], ["test_design_fast", "r1-tests-1"]]);
      expect(decided.map((d) => d.pack)).toEqual(["risk_score", "plan_check"]);
      expect(result.detail).toMatchObject({ lane: "fast", verdicts: { coverage: "skipped", plan: "proceed", risk: "proceed" }, rounds: { tests: 1, plan: 1 }, flagged: [] });
      expect(result.detail).not.toHaveProperty("laneNote");
    });

    it("does not re-run anything on a finding: it flags the plan and goes on", async () => {
      const { run, calls } = fast({ answers: { plan_check: [bad] } });
      const result = await run(ctx());
      expect(calls.map((c) => c.pack)).toEqual(["plan_fast", "test_design_fast"]);
      expect(result.detail).toMatchObject({ lane: "fast", verdicts: { plan: "flag" }, flagged: ["plan"] });
    });

    it("flags coverage when a criterion has no scenario, without a second designer round", async () => {
      const { run, calls } = fast({ test_design_fast: [cased("no panic")] });
      const result = await run(ctx());
      expect(calls.filter((c) => c.pack === "test_design_fast")).toHaveLength(1);
      expect(result.detail).toMatchObject({ lane: "fast", flagged: ["coverage"] });
    });

    it("plans in full, in the same run, when the fast planner says the ticket is bigger than it looked", async () => {
      const { run, calls, decided } = fast({ plan_fast: [needsFull] });
      const result = await run(ctx());
      expect(calls.map((c) => [c.pack, c.runId])).toEqual([["plan_fast", "r1-plan"], ["plan", "r1-plan-2"], ["test_design", "r1-tests-1"]]);
      expect(decided.map((d) => d.pack)).toEqual(["risk_score", "coverage_check", "plan_check"]);
      expect(result.detail).toMatchObject({ lane: "full", laneNote: expect.stringMatching(/fast planner.*a second component appears/i), rounds: { plan: 2, tests: 1 } });
      expect(result.events).toContainEqual({ at: "t", kind: "stage.note", payload: { from: "fast" } });
    });

    it("plans in full when the plan check cannot tell whether the fast plan fits", async () => {
      const unsure = { ...good.plan_check, fits_record: { score: 2, confidence: 0.3 } };
      const { run, calls } = fast({ answers: { plan_check: [unsure, good.plan_check] } });
      const result = await run(ctx());
      expect(calls.map((c) => c.pack)).toEqual(["plan_fast", "test_design_fast", "plan", "test_design"]);
      expect(result.detail).toMatchObject({ lane: "full", laneNote: expect.stringMatching(/plan check/i), verdicts: { coverage: "proceed", plan: "proceed" } });
    });

    describe("as drawn: locate only, one run, owners from the plan's own files", () => {
      const graphOf = (over: Record<string, unknown> = {}) => ({ stampOf: async () => ({ commit: "c" }), locate: async () => located(), ...over });
      const owners = (teams: string[][], codeowners = true) => async (_repo: string, paths: string[]) => ({ owners: teams.map((t, i) => ({ path: paths[i] ?? "x", owners: t })), codeowners });

      it("asks the graph's locate and nothing else: no code_map agent, a map from what locate found", async () => {
        const { run, calls } = fast({}, { graph: graphOf({ owners: owners([["@marta"]]) }) });
        const result = await run(ctx());
        expect(calls.map((c) => c.pack)).toEqual(["plan_fast", "test_design_fast"]);
        expect(result.detail).toMatchObject({ lane: "fast", map: { components: ["board keys"], files: [{ path: "board/src/keys.rs", role: "change" }], owners: ["@marta"], stale: false, behind: 3 } });
        expect(calls[0]!.plan).toMatchObject({ map: { files: [{ path: "board/src/keys.rs" }] } });
      });

      it("has no map without a graph or when locate found no file, and still does not run the agent", async () => {
        for (const graph of [graphOf({ locate: async () => null }), graphOf({ locate: async () => located({ files: [] }) })]) {
          const { run, calls } = fast({}, { graph });
          const result = await run(ctx());
          expect(calls.map((c) => c.pack)).toEqual(["plan_fast", "test_design_fast"]);
          expect(result.detail).toMatchObject({ map: null });
        }
      });

      it("plans again in full with the full map when the planner refuses the lane: the agent runs now, in the same stage run", async () => {
        const { run, calls } = fast({ plan_fast: [needsFull] }, { graph: graphOf({ owners: owners([["@marta"]]) }) });
        const result = await run(ctx());
        expect(calls.map((c) => c.pack)).toEqual(["plan_fast", "code_map", "plan", "test_design"]);
        expect(calls[2]!.plan).toMatchObject({ map: theMap });
        expect(result.detail).toMatchObject({ lane: "full", map: { files: [{ path: "board/src/keys.rs", role: "change" }] } });
      });

      it("plans again in full with the full map when the plan check cannot tell whether the fast plan fits", async () => {
        const unsure = { ...good.plan_check, fits_record: { score: 2, confidence: 0.3 } };
        const { run, calls } = fast({ answers: { plan_check: [unsure, good.plan_check] } }, { graph: graphOf({ owners: owners([["@marta"]]) }) });
        await run(ctx());
        expect(calls.map((c) => c.pack)).toEqual(["plan_fast", "test_design_fast", "code_map", "plan", "test_design"]);
      });

      it("leaves the lane when the fast plan's own files reach more than one owning team, and checks the plan's files, not the ticket's words", async () => {
        const asked: string[][] = [];
        const { run, calls } = fast({}, { graph: graphOf({ owners: async (_r: string, paths: string[]) => (asked.push(paths), { owners: [{ path: "a", owners: ["@marta"] }, { path: "b", owners: ["@lee"] }], codeowners: true }) }) });
        const result = await run(ctx());
        // The first question is the lane's; the map the full plan then makes is asked about once more, for its own owners.
        expect(asked[0]).toEqual(["board/src/keys.rs"]);
        expect(calls.map((c) => c.pack)).toEqual(["plan_fast", "code_map", "plan", "test_design"]);
        expect(result.detail).toMatchObject({ lane: "full", laneNote: expect.stringMatching(/2 owning teams/) });
      });

      it("stays on the lane for one team, or several when the repo's fast_lane.cross_team allows it", async () => {
        const one = fast({}, { graph: graphOf({ owners: owners([["@marta"], ["@marta"]]) }) });
        expect((await one.run(ctx())).detail).toMatchObject({ lane: "fast", flagged: [] });
        const open = { policies: { for: async () => ({ decisions: {}, graph: true, factory: { plan: { coverage_rounds: 3, plan_check_retries: 2 }, fast_lane: { max_risk: "low" as const, max_size: "S" as const, excluded_types: [], cross_team: true } } }) } };
        const many = fast({}, { graph: graphOf({ owners: owners([["@marta"], ["@lee"]]) }), policies: open.policies as never });
        expect((await many.run(ctx())).detail).toMatchObject({ lane: "fast" });
      });

      it("flags `owners not checked` when some of the plan's paths could not be looked up, never reading them as owner-free", async () => {
        const dropping = { owners: async (_r: string, paths: string[]) => ({ owners: [{ path: paths[0] ?? "x", owners: ["@marta"] }], codeowners: true, dropped: 2 }) };
        const result = await fast({}, { graph: graphOf(dropping) }).run(ctx());
        expect(result.detail).toMatchObject({ lane: "fast", flagged: [expect.stringMatching(/^owners not checked: 2 paths could not be looked up/)] });
      });

      it("keeps the lane and says why when the owners could not be checked: no CODEOWNERS, no files, no answer", async () => {
        const cases: Array<[Record<string, unknown>, RegExp]> = [
          [{ owners: owners([["@marta"]], false) }, /no CODEOWNERS/],
          [{ owners: async () => null }, /no code graph/],
          [{ owners: async () => { throw new Error("boom"); } }, /could not be asked/],
          [{}, /no code graph|could not be checked/],
        ];
        for (const [over, why] of cases) {
          const result = await fast({}, { graph: graphOf(over) }).run(ctx());
          expect(result.detail).toMatchObject({ lane: "fast", flagged: [expect.stringMatching(/^owners not checked: /)] });
          expect((result.detail?.flagged as string[])[0]).toMatch(why);
        }
      });
    });

    it("stays on the full path for a ticket triage did not send to the fast lane", async () => {
      const { run, calls } = setup();
      await run(context());
      expect(calls.map((c) => c.pack)).toEqual(["plan", "test_design"]);
    });
  });

  it("lists the triage signals that went through under their bar as triage.<field> on the gate", async () => {
    const classification = { kind: "bug", ready: true, size: 1, sizeBucket: "S", priority: "P2", riskPrelim: "low", confidence: 0.9, at: "", model: "m", signals: { kind: { answer: "bug", confidence: 0.7 }, size: { answer: "S", confidence: 0.9 }, risk_prelim: { answer: "low", confidence: 0.9 } } };
    const flagged = await setup({}).run(context({ task: { ...task, classification } as never }));
    expect(flagged.detail).toMatchObject({ flagged: ["triage.kind"] });
  });

  it("lists a fast lane taken without the owners checked on the gate, with why", async () => {
    const record = { source: "manual", kind: "bug", goal: "g", size: "S", urgency: "P3", risk: "low", signals: {}, qa: [], decision: "fast_lane", reason: "r", at: "2026-11-05T00:00:00.000Z", model: "m", ownersNotChecked: "the code graph is stale (80 commits behind)" };
    const flagged = await setup({}).run(context({ task: { ...task, record } as never }));
    expect(flagged.detail?.flagged).toContain("owners not checked: the code graph is stale (80 commits behind)");
    const planned = await setup({}).run(context({ task: { ...task, record: { ...record, decision: "plan" } } as never }));
    expect(planned.detail?.flagged).not.toContain("owners not checked: the code graph is stale (80 commits behind)");
  });
});

describe("planStage's size guard", () => {
  const sizeAnswer = (loc: number, confidence = 0.95, reviewable = true) => ({ est_loc: { score: loc, confidence }, est_files: { score: 1, confidence }, reviewable: { value: reviewable, p: reviewable ? 0.95 : 0.05 } });
  const near = planned({ slices: [{ title: "export", est_loc: 220, touchpoints: ["a.ts"], acceptance: ["no panic"] }, { title: "route", est_loc: 230, touchpoints: ["b.ts"], acceptance: ["stays selected"] }] });
  const withSize = (answer: Record<string, unknown> | Error, over: Partial<PlanDeps> = {}) => {
    const asked: Array<{ title: string; hard: number; repo: string | null }> = [];
    const order: string[] = [];
    const base = setup({ plan: [near] }, over);
    const runPack = base.deps.runPack;
    const decide = base.deps.decide!;
    base.deps.runPack = async (pack, ctx, extra) => (order.push(pack), runPack(pack, ctx, extra));
    base.deps.decide = async (pack, plan, repo) => (order.push(pack), decide(pack, plan, repo));
    base.deps.size = {
      decide: async (size, repo) => {
        order.push("size_estimate");
        asked.push({ title: size.title, hard: size.limit.hard, repo });
        if (answer instanceof Error) throw answer;
        return answer;
      },
    };
    return { run: planStage(base.deps), asked, order };
  };
  const big = planned({ slices: [{ title: "everything", est_loc: 3000, touchpoints: ["a.ts"], acceptance: ["x"] }] });

  it("asks size_estimate after risk_score and before the planner, on the full lane, and records its answer on the gate", async () => {
    const { run, asked, order } = withSize(sizeAnswer(2));
    const result = await run(context());
    expect(order.slice(0, 3)).toEqual(["risk_score", "size_estimate", "plan"]);
    expect(asked).toEqual([{ title: "Panic", hard: 2500, repo: "/repo" }]);
    expect(result.detail).toMatchObject({ size: { estLoc: 500, planned: 450, verdict: "within", by: "plan", limit: { target: [1000, 2000], hard: 2500 } }, flagged: [] });
  });

  it("flags a plan whose own steps add up over the hard limit, and still passes it to the gate: slice 4 turns the flag into the split exit", async () => {
    const base = setup({ plan: [big] });
    base.deps.size = { decide: async () => sizeAnswer(2) };
    const result = await planStage(base.deps)(context());
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ size: { planned: 3000, verdict: "over", by: "plan" } });
    expect((result.detail as { flagged: string[] }).flagged).toContain("over the size limit");
  });

  it("asks nothing of the decision on the fast lane, but still sums the plan's estimates", async () => {
    let asked = 0;
    const base = setup({ plan_fast: [big] });
    base.deps.size = { decide: async () => (asked++, sizeAnswer(2)) };
    const result = await planStage(base.deps)(context({ task: fastTask }));
    expect(asked).toBe(0);
    expect(result.detail).toMatchObject({ lane: "fast", size: { planned: 3000, verdict: "over" } });
  });

  it("reads an unsure answer into nothing and survives a failed call", async () => {
    const unsure = withSize(sizeAnswer(6, 0.1));
    const a = await unsure.run(context());
    expect((a.detail as { flagged: string[] }).flagged).toEqual([]);
    const failed = withSize(new Error("no runtime"));
    const b = await failed.run(context());
    expect(b.outcome).toBe("pass");
    expect(b.detail).toMatchObject({ size: { estLoc: null, planned: 450, verdict: "within" } });
  });

  it("flags a confident not-reviewable inside the limits", async () => {
    const { run } = withSize(sizeAnswer(2, 0.95, false));
    expect(((await run(context())).detail as { flagged: string[] }).flagged).toEqual(["size: hard to review as one change"]);
  });

  it("takes the limits from the repository's luna.yaml size section", async () => {
    const base = setup();
    base.deps.policies = { for: async () => ({ decisions: {}, graph: true, factory: { plan: { coverage_rounds: 3, plan_check_retries: 2 }, size: { target_loc: [5, 8], hard_limit_loc: 10, max_children: 8, max_rounds: 3, depth: 2 } } }) };
    const result = await planStage(base.deps)(context());
    expect(result.detail).toMatchObject({ size: { planned: 12, verdict: "over", limit: { target: [5, 8], hard: 10 } } });
  });

  it("changes nothing for a card on a repository with no size dependency: the plan's sum is the only addition", async () => {
    const { run } = setup();
    const result = await run(context());
    expect(result.detail).toMatchObject({ size: { estLoc: null, planned: 12, verdict: "within" }, flagged: [] });
  });
});

describe("planStage's split exit", () => {
  const sizeAnswer = (loc: number, confidence = 0.95) => ({ est_loc: { score: loc, confidence }, est_files: { score: 1, confidence }, reviewable: { value: true, p: 0.95 } });
  const words = (n: number) => Array.from({ length: n }, (_, i) => `w${i}`).join(" ");
  const part = (over: Record<string, unknown> = {}) => ({ title: "Part", goal: words(25), acceptance_criteria: ["it works"], covers: [] as string[], files_hint: [], est_loc: 400, depends_on: [] as number[], order: 1, ...over });
  const validSplit = () => ({ children: [part({ covers: ["C1"], order: 1 }), part({ covers: ["C2"], depends_on: [1], order: 2 })] });
  const yes = { covers: { value: true, p: 0.95 }, no_overlap: { value: true, p: 0.95 }, stand_alone: { value: true, p: 0.95 } };
  const big = planned({ slices: [{ title: "everything", est_loc: 3000, touchpoints: ["a.ts"], acceptance: ["x"] }] });
  const twoCriteria = { ...task, criteria: ["csv downloads", "pdf downloads"] } as unknown as TaskRow;

  function withSplit(opts: { size?: Record<string, unknown>; plan?: StageResult; split?: Record<string, unknown> | Error; depth?: number; config?: Record<string, unknown>; repos?: import("../../candidate-repos.ts").CandidateRepo[]; test_design?: StageResult[] } = {}) {
    const base = setup({ plan: [opts.plan ?? planned()], ...(opts.test_design ? { test_design: opts.test_design } : {}) });
    if (opts.repos) base.deps.repos = { candidates: async () => opts.repos! };
    const calls: string[] = [];
    const runPack = base.deps.runPack;
    base.deps.runPack = async (pack, ctx, extra) => (calls.push(pack), runPack(pack, ctx, extra));
    const decomposed: Array<{ context: import("@hardness/contracts").SplitContext; repo: string | null }> = [];
    const checked: unknown[] = [];
    base.deps.size = { decide: async () => opts.size ?? sizeAnswer(6) };
    base.deps.split = {
      decompose: async (context, repo) => {
        decomposed.push({ context, repo });
        if (opts.split instanceof Error) throw opts.split;
        return opts.split ?? validSplit();
      },
      check: async (context) => (checked.push(context), yes),
      ...(opts.depth !== undefined ? { depthOf: async () => opts.depth! } : {}),
    };
    if (opts.config) base.deps.policies = { for: async () => ({ decisions: {}, graph: true, factory: { plan: { coverage_rounds: 3, plan_check_retries: 2 }, size: { target_loc: [1000, 2000], hard_limit_loc: 2500, max_children: 8, max_rounds: 3, depth: 2, ...opts.config } } }) };
    return { run: planStage(base.deps), calls, decomposed, checked };
  }
  const approved = (response: Record<string, unknown>, requested: Record<string, unknown> = { outcome: "split" }) => ({ id: "a1", taskId: "t1", kind: "awaiting_approval", requested, decision: "approved", reason: null, response, createdAt: new Date(), decidedAt: new Date() }) as never;
  const sentBack = (reason: string) => ({ id: "a2", taskId: "t1", kind: "awaiting_approval", requested: { outcome: "split" }, decision: "sent_back", reason, response: null, createdAt: new Date(), decidedAt: new Date() }) as never;

  it("when the estimate is over the hard limit, never runs the planner: the stage ends pass with a split proposal and no plan", async () => {
    const { run, calls } = withSplit();
    const result = await run(context({ task: twoCriteria }));
    expect(result.outcome).toBe("pass");
    expect(calls).not.toContain("plan");
    expect(calls).not.toContain("test_design");
    expect(result.detail).toMatchObject({ outcome: "split", split: { rounds: 1, judged: true, via: "cards", children: [expect.any(Object), expect.any(Object)] }, size: { verdict: "over", by: "decision" } });
    expect(result.detail).not.toHaveProperty("plan");
    expect(result.detail).not.toHaveProperty("cases");
    // The gate says who may approve it: the rule of a plan at the origin's level.
    const level = (result.detail as { risk: { level: "low" | "medium" | "high" } }).risk.level;
    expect(result.detail).toMatchObject({ approvalRule: { needed: level === "high" ? 2 : 1 } });
    expect(result.detail).toHaveProperty("risk");
    expect(result.detail).toHaveProperty("decisions");
  });

  describe("a ticket whose Jira project spans repositories", () => {
    const candidates = [{ slug: "acme/app", path: "/dev/app", folders: ["web"], kind: "Node: next" }, { slug: "acme/backend", path: null, folders: [], kind: "" }];
    const perRepo = { children: [part({ covers: ["C1"], order: 1, repo: "acme/backend" }), part({ covers: ["C2"], depends_on: [1], order: 2, repo: "acme/app" })] };

    it("shows the planner the repositories, and splits a plan that changes two of them whatever its size, one part per repository", async () => {
      const t = withSplit({ size: sizeAnswer(2), plan: planned({ repos: ["acme/app", "ACME/backend"] }), split: perRepo, repos: candidates });
      const result = await t.run(context({ task: twoCriteria }));
      expect(t.decomposed[0]!.context.repos).toEqual(["acme/app", "acme/backend"]);
      expect(result.detail).toMatchObject({ outcome: "split", split: { via: "cards", repos: [{ slug: "acme/app", path: "/dev/app" }, { slug: "acme/backend", path: null }], children: [{ repo: "acme/backend" }, { repo: "acme/app" }] } });
    });

    it("splits a plan that names two repositories before test design, after a split was sent back: a test designer in one repository cannot stop it (GATHERAPP-6)", async () => {
      const elsewhere: StageResult = {
        outcome: "needs_input",
        detail: { answer: { kind: "questions", summary: "C1 is backend behaviour that belongs in acme/backend.", questions: [{ question: "Should C1 be moved to a backend part of the ticket?" }] } },
        events: [],
      };
      const t = withSplit({ size: sizeAnswer(2), plan: planned({ repos: ["acme/app", "acme/backend"] }), split: perRepo, repos: candidates, test_design: [elsewhere] });
      const result = await t.run(context({ task: { ...twoCriteria, repoPath: "/dev/app" } as unknown as TaskRow, approvals: [sentBack("Split again. Set repo on every part.")] }));
      expect(t.calls).not.toContain("test_design");
      expect(result.outcome).toBe("pass");
      expect(result.detail).toMatchObject({ outcome: "split", split: { children: [{ repo: "acme/backend" }, { repo: "acme/app" }] } });
      expect(t.decomposed[0]!.context.note).toMatch(/Split again/);
    });

    it("gives the decomposer each repository's folders and stack, and puts a part with no repo in the repository its folders name (GATHERAPP-6)", async () => {
      const unnamed = { children: [part({ covers: ["C1"], order: 1, repo: "acme/backend" }), part({ covers: ["C2"], depends_on: [1], order: 2, files_hint: ["web/billing/Modal.tsx"] })] };
      const t = withSplit({ size: sizeAnswer(2), plan: planned({ repos: ["acme/app", "acme/backend"] }), split: unnamed, repos: board });
      const result = await t.run(context({ task: { ...twoCriteria, repoPath: "/dev/backend" } as unknown as TaskRow }));
      expect(t.decomposed[0]!.context.repoFacts).toEqual([{ slug: "acme/app", folders: ["web"], kind: "Node: next" }, { slug: "acme/backend", folders: ["routes"], kind: "Python: flask" }]);
      expect(result.detail).toMatchObject({ outcome: "split", split: { children: [{ repo: "acme/backend" }, { repo: "acme/app" }], repos: [{ slug: "acme/app", path: "/dev/app", folders: ["web"], kind: "Node: next" }, { slug: "acme/backend" }] } });
    });

    it("splits one plan whose steps reach another repository although the planner named no `repos` (GR-1606)", async () => {
      const steps = [
        { title: "backend: send `source` on each document", est_loc: 30, touchpoints: ["backend/routes/cases.py"], acceptance: ["a"] },
        { title: "app: show the source", est_loc: 40, touchpoints: ["web/records.tsx"], acceptance: ["b"] },
      ];
      const t = withSplit({ size: sizeAnswer(2), plan: planned({ steps }), split: perRepo, repos: candidates });
      const result = await t.run(context({ task: { ...twoCriteria, repoPath: "/dev/app" } as unknown as TaskRow }));
      expect(t.decomposed[0]!.context.repos).toEqual(["acme/app", "acme/backend"]);
      expect(result.detail).toMatchObject({ outcome: "split", split: { via: "cards" } });
    });

    it("does not split a plan entirely for the board's other repository: it names that one as the card's home (GATHERAPP-6)", async () => {
      const steps = [
        { title: "backend: add the QuickBooks columns", est_loc: 30, touchpoints: ["backend/routes/billing.py"], acceptance: ["a"] },
        { title: "Test the export", est_loc: 20, touchpoints: ["backend/tests/test_export.py"], acceptance: ["b"] },
      ];
      const t = withSplit({ size: sizeAnswer(2), plan: planned({ steps }), split: perRepo, repos: candidates });
      const result = await t.run(context({ task: { ...twoCriteria, repoPath: "/dev/app" } as unknown as TaskRow }));
      expect(t.decomposed).toHaveLength(0);
      expect(result.detail).not.toMatchObject({ outcome: "split" });
      expect(result.detail).toMatchObject({ home: "acme/backend" });
    });

    const board = [{ slug: "acme/app", path: "/dev/app", folders: ["web"], kind: "Node: next" }, { slug: "acme/backend", path: "/dev/backend", folders: ["routes"], kind: "Python: flask" }];
    const onApp = { ...twoCriteria, repoPath: "/dev/app" } as unknown as TaskRow;
    const whichRepo: StageResult = {
      outcome: "needs_input",
      detail: { answer: { kind: "questions", summary: "/work is the frontend; the export is not here.", questions: [{ question: "Is the target backend repository the one to design and test in?", recommended: "Re-run against the backend repository." }] } },
      events: [],
    };
    const withBoard = (script: Parameters<typeof setup>[0]) => {
      const base = setup(script);
      base.deps.repos = { candidates: async () => board };
      base.deps.size = { decide: async () => sizeAnswer(2) };
      return base;
    };

    it("moves the card before test design when the plan is entirely for the board's other repository: no scenario is designed in the wrong one", async () => {
      const { run, calls } = withBoard({ plan: [planned({ repos: ["acme/backend"] })] });
      const result = await run(context({ task: onApp }));
      expect(result.outcome).toBe("pass");
      expect(result.detail).toMatchObject({ home: "acme/backend", rehome: true });
      expect(calls.map((c) => c.pack)).not.toContain("test_design");
    });

    it("asks the planner again, once, when the test designer asks which repository: the planner names it and the card moves (GATHERAPP-6)", async () => {
      const { run, calls } = withBoard({ plan: [planned(), planned({ repos: ["acme/backend"] })], test_design: [whichRepo] });
      const result = await run(context({ task: onApp }));
      expect(calls.filter((c) => c.pack === "plan")).toHaveLength(2);
      expect(calls.filter((c) => c.pack === "test_design")).toHaveLength(1);
      expect(calls.filter((c) => c.pack === "plan")[1]!.plan?.review?.join(" ")).toMatch(/repos\[\]/);
      expect(result.detail).toMatchObject({ home: "acme/backend", rehome: true });
    });

    it("gives a second which-repository question to the person, as before", async () => {
      const { run } = withBoard({ plan: [planned()], test_design: [whichRepo] });
      const result = await run(context({ task: onApp }));
      expect(result.outcome).toBe("needs_input");
    });

    it("gives a question about the code to the person at once, whatever the board", async () => {
      const codeQuestion: StageResult = { outcome: "needs_input", detail: { answer: { kind: "questions", summary: "s", questions: [{ question: "Should an empty export return 204 or an empty CSV?" }] } }, events: [] };
      const { run, calls } = withBoard({ plan: [planned()], test_design: [codeQuestion] });
      const result = await run(context({ task: onApp }));
      expect(result.outcome).toBe("needs_input");
      expect(calls.filter((c) => c.pack === "plan")).toHaveLength(1);
    });

    it("plans as before when the plan changes one repository, or the ticket has no candidates", async () => {
      expect((await withSplit({ size: sizeAnswer(2), plan: planned({ repos: ["acme/app"] }), repos: candidates }).run(context({ task: twoCriteria }))).detail).not.toMatchObject({ outcome: "split" });
      expect((await withSplit({ size: sizeAnswer(2), plan: planned({ repos: ["acme/app", "acme/backend"] }) }).run(context({ task: twoCriteria }))).detail).not.toMatchObject({ outcome: "split" });
    });
  });

  it("when the plan's own steps add up over the limit, drops that plan and proposes the split", async () => {
    const { run, calls } = withSplit({ size: sizeAnswer(2), plan: big });
    const result = await run(context({ task: twoCriteria }));
    expect(calls).toContain("plan");
    expect(result.detail).toMatchObject({ outcome: "split", size: { verdict: "over", by: "plan", planned: 3000 } });
    expect(result.detail).not.toHaveProperty("plan");
    expect(result.detail).not.toHaveProperty("cases");
  });

  it("gives the decomposer the origin's criteria with ids, the repository path and the limits", async () => {
    const { run, decomposed } = withSplit();
    await run(context({ task: twoCriteria }));
    expect(decomposed[0]).toMatchObject({ repo: "/repo", context: { origin: { title: "Panic", criteria: [{ id: "C1", text: "csv downloads" }, { id: "C2", text: "pdf downloads" }] }, limit: { hard: 2500, maxChildren: 8 }, round: 1 } });
  });

  it("when no round finds a valid split, ends pass as split_failed with the reason, the last children and the issues", async () => {
    const { run } = withSplit({ split: { children: [part({ covers: ["C1"] }), part({ covers: [] })] } });
    const result = await run(context({ task: twoCriteria }));
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ outcome: "split_failed", reason: "no valid split after 3 rounds", split: { rounds: 3, issues: ["criterion C2 is covered by no child"], children: [expect.any(Object), expect.any(Object)] } });
  });

  it("when only split_check objects, opens a split a person can approve and puts the objections on the gate", async () => {
    const base = setup();
    base.deps.size = { decide: async () => sizeAnswer(6) };
    base.deps.split = { decompose: async () => validSplit(), check: async () => ({ ...yes, stand_alone: { value: false, p: 0.05 } }) };
    const result = await planStage(base.deps)(context({ task: twoCriteria }));
    expect(result.detail).toMatchObject({ outcome: "split", split: { rounds: 3, judged: true, via: "cards", issues: ["a child cannot be merged and tested on its own"], children: [expect.any(Object), expect.any(Object)] } });
    expect(result.detail).toMatchObject({ summary: expect.stringContaining("split check objects") });
    expect((result.detail as { flagged: string[] }).flagged).toContain("The split check objects: a child cannot be merged and tested on its own");
    expect((result.detail as { decisions: Record<string, unknown> }).decisions).not.toHaveProperty("split_check");
  });

  it("never splits a card whose depth is not under the limit: a child of a split is not split again", async () => {
    const { run, decomposed } = withSplit({ depth: 2 });
    const result = await run(context({ task: twoCriteria }));
    expect(decomposed).toHaveLength(0);
    expect(result.detail).toMatchObject({ outcome: "split_failed", reason: expect.stringContaining("depth") });
    expect(result.detail).not.toHaveProperty("plan");
  });

  it("asks a person, with the reason, when the repository's limits leave no room to split", async () => {
    for (const config of [{ max_children: 1 }, { max_rounds: 0 }]) {
      const { run, decomposed } = withSplit({ config });
      const result = await run(context({ task: twoCriteria }));
      expect(decomposed).toHaveLength(0);
      expect(result.detail, JSON.stringify(config)).toMatchObject({ outcome: "split_failed", reason: expect.any(String) });
    }
  });

  it("takes max_rounds from the repository's luna.yaml", async () => {
    const { run, decomposed } = withSplit({ config: { max_rounds: 1 }, split: { children: [part()] } });
    const result = await run(context({ task: twoCriteria }));
    expect(decomposed).toHaveLength(1);
    expect(result.detail).toMatchObject({ outcome: "split_failed", reason: "no valid split after 1 rounds" });
  });

  it("with a person's keep-whole on record, skips the guard, plans, and flags the gate with who decided", async () => {
    const { run, decomposed, calls } = withSplit({ size: sizeAnswer(2), plan: big });
    const result = await run(context({ task: twoCriteria, approvals: [approved({ keepWhole: true })] }));
    expect(decomposed).toHaveLength(0);
    expect(calls).toContain("plan");
    expect(result.detail).not.toHaveProperty("outcome");
    expect(result.detail).toHaveProperty("plan");
    expect((result.detail as { flagged: string[] }).flagged).toContain("over the size limit: kept whole by a person");
  });

  it("holds a keep-whole for a later plan of the card too, and reads only a person's approved answer", async () => {
    const a = withSplit({ size: sizeAnswer(6) });
    const kept = await a.run(context({ task: twoCriteria, approvals: [approved({ keepWhole: true }), approved({}, {})] }));
    expect(kept.detail).not.toHaveProperty("outcome");
    // A keepWhole on a gate nobody approved, or on one that is not a plan gate, is no keep-whole.
    const b = withSplit({ size: sizeAnswer(6) });
    const notKept = await b.run(context({ task: twoCriteria, approvals: [{ ...(approved({ keepWhole: true }) as object), decision: "sent_back" } as never, { ...(approved({ keepWhole: true }) as object), kind: "awaiting_ship" } as never, approved({ keepWhole: "yes" })] }));
    expect(notKept.detail).toMatchObject({ outcome: "split" });
  });

  it("hands a sent-back comment to the loop as a flattened note", async () => {
    const { run, decomposed } = withSplit();
    await run(context({ task: twoCriteria, approvals: [sentBack("split by layer\nnot by screen")] }));
    expect(decomposed[0]!.context.note).toBe("split by layer not by screen");
  });

  it("with no split wiring the size flag alone stays, as before", async () => {
    const base = setup({ plan: [big] });
    base.deps.size = { decide: async () => sizeAnswer(2) };
    const result = await planStage(base.deps)(context());
    expect(result.detail).not.toHaveProperty("outcome");
    expect((result.detail as { flagged: string[] }).flagged).toContain("over the size limit");
  });
});

describe("planStage's risk floor and the way a split is made", () => {
  it("never scores a part of a split below its origin: the level is raised to the floor and the gate says why", async () => {
    const part = { ...task, card: { riskFloor: "high" } } as unknown as TaskRow;
    const { run } = setup();
    const result = await run(context({ task: part }));
    expect(result.detail).toMatchObject({ risk: { level: "high", machine: "high" }, riskRaised: "its origin was scored high" });
  });

  it("leaves a card with no floor, or a floor under its own level, as it was", async () => {
    const { run } = setup();
    const plain = await run(context());
    expect(plain.detail).not.toHaveProperty("riskRaised");
    const low = await run(context({ task: { ...task, card: { riskFloor: "low" } } as unknown as TaskRow }));
    expect(low.detail).not.toHaveProperty("riskRaised");
  });

  it("opens a split gate with the way an approval would make the children, as the pipeline says it now", async () => {
    const base = setup({ plan: [planned()] });
    base.deps.size = { decide: async () => ({ est_loc: { score: 6, confidence: 0.95 }, est_files: { score: 1, confidence: 0.95 }, reviewable: { value: true, p: 0.95 } }) };
    const words = Array.from({ length: 25 }, (_, i) => `w${i}`).join(" ");
    const kid = (n: number) => ({ title: `Part ${n}`, goal: words, acceptance_criteria: ["ok"], covers: [`C${n}`], files_hint: [], est_loc: 400, depends_on: [], order: n });
    base.deps.split = { decompose: async () => ({ children: [kid(1), kid(2)] }), check: null, via: async () => "tickets" };
    const result = await planStage(base.deps)(context({ task: { ...task, criteria: ["a", "b"] } as unknown as TaskRow }));
    expect(result.detail).toMatchObject({ outcome: "split", split: { via: "tickets" } });
  });
});

describe("planStage's council", () => {
  const highTask = { ...task, record: { ...record, risk: "high" } } as unknown as TaskRow;
  const largeTask = { ...task, record: { ...record, size: "L" } } as unknown as TaskRow;
  const cfg = (council: Record<string, unknown> = {}) => ({ policies: { for: async () => ({ decisions: {}, graph: true, factory: { plan: { coverage_rounds: 3, plan_check_retries: 2, council: { enabled: true, rounds: 2, on_risk: "high", on_size: ["L", "XL"], ...council } } } }) } }) as Partial<PlanDeps>;
  const councilFlags = (result: StageResult) => (result.detail!.flagged as string[]).filter((f) => f.startsWith("council"));
  const councilCalls = (calls: Call[]) => calls.filter((c) => c.pack.startsWith("council_")).map((c) => [c.pack, c.runId]);

  it("is due for a high-risk or an L or XL card, when enabled and not on the fast lane", () => {
    const on = { enabled: true, rounds: 2 as const, on_risk: "high" as const, on_size: ["L", "XL"] as Array<"L" | "XL">, counts_as_pass: true };
    expect(councilDue("high", "S", on)).toBe(true);
    expect(councilDue("medium", "XL", on)).toBe(true);
    expect(councilDue("medium", "M", on)).toBe(false);
    expect(councilDue("high", "L", { ...on, enabled: false })).toBe(false);
    expect(councilDue("high", "L", on, true)).toBe(false);
  });

  it("runs nothing for a medium-risk card of size M, and puts no council on the gate", async () => {
    const { run, calls } = setup({}, cfg());
    const result = await run(context());
    expect(councilCalls(calls)).toEqual([]);
    expect(result.detail).not.toHaveProperty("council");
    expect((result.detail!.rounds as Record<string, number>).council).toBeUndefined();
  });

  it("ends in round 1 when both members are silent: passed, one round, both turns kept", async () => {
    const { run, calls, decided } = setup({}, cfg());
    const result = await run(context({ task: highTask }));
    expect(councilCalls(calls)).toEqual([["council_security", "r1-council-security-1"], ["council_second", "r1-council-second-1"]]);
    expect(calls.map((c) => c.pack).filter((p) => p === "plan")).toHaveLength(1);
    expect(decided.filter((d) => d.pack === "plan_check")).toHaveLength(1);
    expect(calls.find((c) => c.pack === "council_security")!.plan!.council).toMatchObject({ round: 1, transcript: [], criteria: ["no panic", "stays selected"] });
    expect(result.detail).toMatchObject({
      council: { passed: true, rounds: 1, transcript: [{ member: "security", round: 1, summary: "nothing to add", findings: [] }, { member: "second", round: 1, summary: "nothing to add", findings: [] }] },
      rounds: { council: 1 },
    });
    expect(councilFlags(result)).toEqual([]);
  });

  it("runs on the size alone: a medium-risk L card", async () => {
    const { run, calls } = setup({}, cfg());
    await run(context({ task: largeTask }));
    expect(councilCalls(calls)).toHaveLength(2);
  });

  it("sends findings to the planner as its review, checks the plan once, then asks every member in round 2: settled is passed", async () => {
    const { run, calls, decided } = setup({ council_security: [member("a gap", [{ title: "No auth on the export" }]), silent()] }, cfg());
    const result = await run(context({ task: highTask }));
    expect(calls.map((c) => c.runId)).toEqual(["r1-plan", "r1-tests-1", "r1-council-security-1", "r1-council-second-1", "r1-plan-2", "r1-council-security-2", "r1-council-second-2"]);
    expect(calls.find((c) => c.runId === "r1-plan-2")!.plan!.review).toEqual([expect.stringContaining("No auth on the export")]);
    expect(decided.filter((d) => d.pack === "plan_check")).toHaveLength(2);
    expect(calls.find((c) => c.runId === "r1-council-security-2")!.plan!.council).toMatchObject({ round: 2, transcript: [{ member: "security", round: 1 }, { member: "second", round: 1 }] });
    expect(result.detail).toMatchObject({ council: { passed: true, rounds: 2 }, rounds: { plan: 2, council: 2 } });
    expect(councilFlags(result)).toEqual([]);
    expect((result.detail!.council as { transcript: unknown[] }).transcript).toHaveLength(4);
  });

  it("reads the revised plan with the member that was silent in round 1, and a new finding there leaves passed false", async () => {
    const left = member("a new gap", [{ title: "Export leaks other tenants" }]);
    const { run, calls } = setup({ council_security: [member("a gap", [{ title: "No auth on the export" }]), silent()], council_second: [silent(), left] }, cfg());
    const result = await run(context({ task: highTask }));
    expect(calls.filter((c) => c.runId.endsWith("-2") && c.pack.startsWith("council_")).map((c) => c.runId)).toEqual(["r1-council-security-2", "r1-council-second-2"]);
    expect(result.detail).toMatchObject({ council: { passed: false, rounds: 2 } });
    expect(councilFlags(result)).toEqual(["council.second"]);
  });

  it("ends the stage as needs_input when the planner asks a question while revising for the council", async () => {
    const asking: StageResult = { outcome: "needs_input", needsInput: [{ question: "Which tenants?", recommended: null }], detail: { summary: "s" } };
    const { run } = setup({ council_security: [member("a gap", [{ title: "No auth" }])], plan: [planned(), asking] }, cfg());
    const result = await run(context({ task: highTask }));
    expect(result.outcome).toBe("needs_input");
    expect(result.needsInput).toEqual([{ question: "Which tenants?", recommended: null }]);
  });

  it("ends the stage rate limited when the usage limit hits the planner's revision", async () => {
    const limited: StageResult = { outcome: "fail", rateLimited: true, detail: { error: "usage limit" } };
    const { run } = setup({ council_security: [member("a gap", [{ title: "No auth" }])], plan: [planned(), limited] }, cfg());
    const result = await run(context({ task: highTask }));
    expect(result.outcome).toBe("fail");
    expect(result.rateLimited).toBe(true);
  });

  it("keeps the old plan when the revision plainly fails, says so in a council turn, and the council has not passed", async () => {
    const { run } = setup({ council_security: [member("a gap", [{ title: "No auth" }])], plan: [planned(), { outcome: "fail", detail: { error: "boom" } }] }, cfg());
    const result = await run(context({ task: highTask }));
    expect(result.outcome).toBe("pass");
    const council = result.detail!.council as { passed: boolean; transcript: Array<{ summary: string }> };
    expect(council.passed).toBe(false);
    expect(council.transcript.map((t) => t.summary)).toContain("the planner could not revise: boom");
    expect(councilFlags(result)).toEqual(["council.security"]);
  });

  it("counts findings that do not parse as a member that did not answer", async () => {
    const garbled: StageResult = { outcome: "pass", detail: { summary: "gaps", findings: [{ nonsense: true }] } };
    const { run } = setup({ council_second: [garbled] }, cfg({ rounds: 1 }));
    const result = await run(context({ task: highTask }));
    const council = result.detail!.council as { passed: boolean; transcript: Array<{ member: string; summary: string }> };
    expect(council.passed).toBe(false);
    expect(council.transcript.find((t) => t.member === "second")!.summary).toMatch(/^did not answer/);
  });

  it("flags findings left after the last round as council.<member>, and the council has not passed", async () => {
    const left = member("still open", [{ title: "No auth on the export" }]);
    const { run } = setup({ council_security: [member("a gap", [{ title: "No auth on the export" }]), left] }, cfg());
    const result = await run(context({ task: highTask }));
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ council: { passed: false, rounds: 2 } });
    expect(councilFlags(result)).toEqual(["council.security"]);
  });

  it("keeps a member's round-1 findings open when that member fails in round 2, so the flag is set", async () => {
    const { run } = setup({ council_security: [member("a gap", [{ title: "No auth on the export" }]), { outcome: "fail", detail: { error: "engine down" } }] }, cfg());
    const result = await run(context({ task: highTask }));
    expect(result.detail).toMatchObject({ council: { passed: false, rounds: 2 } });
    expect(councilFlags(result)).toEqual(["council.security"]);
  });

  it("with rounds 1 asks once, does not re-plan, and flags what was found", async () => {
    const { run, calls } = setup({ council_second: [member("a gap", [{ title: "Slice 2 cannot work" }])] }, cfg({ rounds: 1 }));
    const result = await run(context({ task: highTask }));
    expect(councilCalls(calls)).toHaveLength(2);
    expect(calls.filter((c) => c.pack === "plan")).toHaveLength(1);
    expect(result.detail).toMatchObject({ council: { passed: false, rounds: 1 }, rounds: { council: 1 } });
    expect(councilFlags(result)).toEqual(["council.second"]);
  });

  it("records a member that fails as a turn that did not answer, goes on, and the council has not passed", async () => {
    const { run } = setup({ council_second: [{ outcome: "fail", detail: { error: "engine down" } }] }, cfg());
    const result = await run(context({ task: highTask }));
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ council: { passed: false, rounds: 1, transcript: [{ member: "security", summary: "nothing to add" }, { member: "second", round: 1, summary: "did not answer: engine down", findings: [] }] } });
  });

  it("does not convene for a plan that plan_check still refuses after its retries: a person reads that plan", async () => {
    const { run, calls } = setup({ answers: { plan_check: [bad, bad, bad] } }, cfg());
    const result = await run(context({ task: highTask }));
    expect(councilCalls(calls)).toEqual([]);
    expect(result.detail).not.toHaveProperty("council");
  });

  it("skips the fast lane, and a council that is switched off", async () => {
    const fastHigh = { ...fastTask, record: { ...fastTask.record, risk: "high", size: "L" } } as unknown as TaskRow;
    const fast = setup({}, cfg());
    const fastResult = await fast.run(context({ task: fastHigh }));
    expect(councilCalls(fast.calls)).toEqual([]);
    expect(fastResult.detail).not.toHaveProperty("council");
    const off = setup({}, cfg({ enabled: false }));
    await off.run(context({ task: highTask }));
    expect(councilCalls(off.calls)).toEqual([]);
  });
});

describe("planStage's council-settled answers", () => {
  const settled = { question: "Round half up?", answer: "half to even", by: "council", evidence: ["src/round.rs:12"] };
  const withQa = (qa: unknown[]) => ({ ...task, record: { ...record, qa } }) as unknown as TaskRow;

  it("flags the gate triage.council when the question council settled an answer", async () => {
    const { run } = setup();
    const result = await run(context({ task: withQa([settled, { question: "Which file?", answer: "keys.rs", by: "person" }]) }));
    expect(result.detail?.flagged).toContain("triage.council");
  });

  it("does not flag it when only a person answered", async () => {
    const { run } = setup();
    const result = await run(context({ task: withQa([{ question: "Which file?", answer: "keys.rs", by: "person" }, { question: "Old?", answer: "yes" }]) }));
    expect(result.detail?.flagged).not.toContain("triage.council");
  });
});

const spec = { frames: [{ id: "1:2", name: "Checkout", viewport: { width: 1440, height: 900 }, states: [{ state: "default", nodeId: "1:2", suggestion: null }, { state: "error", nodeId: null, suggestion: null }] }], tokens: { color: [], type: [], spacing: [], radius: [] }, components: [], a11yNotes: [], missing: [], confidence: 0.8 };
function specced(answer: unknown = spec): StageResult {
  return { outcome: "pass", detail: { summary: "spec", answer }, usage: { turns: 4, costUsd: 0.2 } };
}
const ref = { refs: [{ fileKey: "AbCdEf0123456789", nodeIds: ["1:2"], page: null, from: "issue" as const }] };
const frontend = { ...task, record: { ...record, typeOfWork: "frontend" } } as unknown as TaskRow;
const backend = { ...task, record: { ...record, typeOfWork: "backend" } } as unknown as TaskRow;
const designOn = (over: Partial<NonNullable<PlanDeps["design"]>> = {}): Partial<PlanDeps> => ({ design: { context: async (t) => ({ off: false, cardOff: false, ref: t.description.includes("figma.com") ? ref : null }), ...over } });

describe("planStage's design spec", () => {
  it("runs design_spec before the planner on a frontend card and hands the spec to the planner and the frames to the test designer", async () => {
    const { run, calls } = setup({}, designOn());
    const result = await run(context({ task: frontend }));
    expect(calls.map((c) => [c.pack, c.runId])).toEqual([["design_spec", "r1-design"], ["plan", "r1-plan"], ["test_design", "r1-tests-1"]]);
    expect(calls[1]!.plan).toMatchObject({ designSpec: spec });
    expect(calls[2]!.plan?.frames).toEqual([{ id: "1:2", name: "Checkout", viewport: "1440x900", states: ["default", "error"] }]);
    expect(calls[2]!.plan).not.toHaveProperty("designSpec");
    expect(result.detail).toMatchObject({ design: { ref: null, spec } });
  });

  it("runs no spec on a backend card with no design reference, and one when its text links a Figma frame", async () => {
    const plain = setup({}, designOn());
    await plain.run(context({ task: backend }));
    expect(plain.calls.map((c) => c.pack)).not.toContain("design_spec");
    const linked = setup({}, designOn());
    await linked.run(context({ task: { ...backend, description: "see https://www.figma.com/design/AbCdEf0123456789/x?node-id=1-2" } as TaskRow }));
    expect(linked.calls[0]).toMatchObject({ pack: "design_spec" });
  });

  it("runs none when the repo or a person turned design off", async () => {
    for (const over of [{ context: async () => ({ off: true, cardOff: false, ref }) }, { context: async () => ({ off: false, cardOff: true, ref }) }]) {
      const { run, calls } = setup({}, designOn(over));
      await run(context({ task: frontend }));
      expect(calls.map((c) => c.pack)).not.toContain("design_spec");
    }
  });

  it("plans without a spec, with a note, when the spec writer fails or answers off the schema", async () => {
    for (const bad of [{ outcome: "fail", detail: { error: "boom" } } as StageResult, specced({ frames: "x" })]) {
      const { run, calls } = setup({ design_spec: [bad] }, designOn());
      const result = await run(context({ task: frontend }));
      expect(result.outcome).toBe("pass");
      expect(calls[1]!.plan).not.toHaveProperty("designSpec");
      expect(result.detail).toMatchObject({ design: { spec: null, note: expect.stringContaining("planned without a design spec") } });
    }
  });

  it("ends held, escalated with guard_blocked, when the spec writer's guard blocked a call, and runs no planner", async () => {
    const held = { outcome: "escalated", detail: { escalation: "guard_blocked", reason: "The stage guard blocked 1 tool call(s).", guard: { blocked: 1 }, options: [] } } as StageResult;
    const { run, calls } = setup({ design_spec: [held] }, designOn());
    const result = await run(context({ task: frontend }));
    expect(result).toMatchObject({ outcome: "escalated", detail: { escalation: "guard_blocked" } });
    expect(calls.map((c) => c.pack)).toEqual(["design_spec"]);
  });

  it("escalates design_budget, before the spec writer runs, when the design budget is spent", async () => {
    const spent = { tokens: 1_000_001, tokensCounted: true, minutes: 3, minutesLeft: 42, spent: "tokens" as const, limits: { max_tokens: 1_000_000, max_minutes: 45 } };
    const { run, calls } = setup({}, designOn({ budget: async () => spent }));
    const result = await run(context({ task: frontend }));
    expect(calls).toHaveLength(0);
    expect(result).toMatchObject({ outcome: "escalated", detail: { escalation: "design_budget" } });
  });

  it("drops a scenario's frame_ref the spec does not name, and flags it at the gate", async () => {
    const withFrames = { outcome: "pass", detail: { summary: "designed", cases: [{ id: "S1", title: "s1", criterion: null, criterion_ref: "C1", type: "happy", approach: "a", frame_ref: "1:2" }, { id: "S2", title: "s2", criterion: null, criterion_ref: "C2", type: "happy", approach: "a", frame_ref: "9:9" }] } } as StageResult;
    const { run } = setup({ test_design: [withFrames] }, designOn());
    const result = await run(context({ task: frontend }));
    const cases = (result.detail as { cases: Array<{ id: string; frame_ref?: string | null }> }).cases;
    expect(cases.map((c) => [c.id, c.frame_ref ?? null])).toEqual([["S1", "1:2"], ["S2", null]]);
    expect((result.detail as { flagged: string[] }).flagged).toContain("design.frame_ref: S2 cites 9:9, which the spec does not name");
  });
});

describe("a re-plan's test design keeps the approved scenarios", () => {
  const approvedGate = {
    id: "a", taskId: "t", kind: "awaiting_approval", decision: "approved", reason: null, response: null, createdAt: new Date(0), decidedAt: new Date(0),
    requested: { criteria: ["no panic", "stays selected"], cases: [{ id: "S1", title: "no panic", criterion: "no panic", criterion_ref: null, given: "an empty list", when: "it is opened", then: "nothing panics", approach: "a" }] },
  } as never;
  const replan = { raised_by: "implementing (a test change)", reason: "The implementer asks to change a locked test: S8 contradicts S15" };

  it("hands the first round the replan's reason and the approved scenarios, so the ones it does not touch keep their wording, ids and tests (DISC-53: a replan renumbered every scenario)", async () => {
    const { run, calls } = setup();
    await run(context({ approvals: [approvedGate], replan } as never));
    const first = calls.find((c) => c.pack === "test_design")!;
    expect(first.plan?.replan).toEqual(replan);
    expect(first.plan?.cases).toEqual([expect.objectContaining({ id: "S1", when: "it is opened", then: "nothing panics" })]);
  });

  const scenario = (id: string, ref: string, text: string) => ({ id, title: text, criterion: null, criterion_ref: ref, type: "happy", given: "g", when: `when ${text}`, then: `then ${text}`, approach: text, layer: "unit" });
  const round = (cases: object[], extra: object = {}): StageResult => ({ outcome: "pass", detail: { cases, ...extra } }) as never;
  const gateOf = (criteria: string[], cases: object[], over: object = {}) => ({ id: "a", taskId: "t", kind: "awaiting_approval", decision: "approved", reason: null, response: null, createdAt: new Date(0), decidedAt: new Date(0), requested: { criteria, cases }, ...over }) as never;

  it("keeps the approved scenarios a round does not repeat, so a partial answer loses none", async () => {
    const approved = gateOf(["no panic"], [scenario("S1", "C1", "a")]);
    const { run } = setup({ test_design: [round([scenario("S2", "C2", "b")])] });
    const detail = (await run(context({ approvals: [approved], replan } as never))).detail as { cases: { id: string }[]; coverageReport: { gaps: string[] } };
    expect(detail.cases.map((c) => c.id)).toEqual(["S1", "S2"]);
    expect(detail.coverageReport.gaps).toEqual([]);
  });

  it("starts from the newest approved plan that had a scenario for each criterion, not only the last one", async () => {
    const { run, calls } = setup({ test_design: [round([])] });
    await run(context({ approvals: [gateOf(["no panic", "stays selected"], [scenario("S1", "C1", "a"), scenario("S2", "C2", "b")]), gateOf(["no panic", "stays selected"], [scenario("S3", "C2", "b2")])], replan } as never));
    expect((calls.find((c) => c.pack === "test_design")!.plan!.cases as { id: string }[]).map((c) => c.id)).toEqual(["S3", "S1"]);
  });

  it("says on the gate when a scenario was dropped and when a criterion lost the ones it had", async () => {
    const { run } = setup({ test_design: [round([], { drops: [{ id: "S2", reason: "retired by the review" }] })] });
    const detail = (await run(context({ approvals: [gateOf(["no panic", "stays selected"], [scenario("S1", "C1", "a"), scenario("S2", "C2", "b")])], replan } as never))).detail as { flagged: string[]; coverageReport: { lost?: string[] } };
    expect(detail.coverageReport.lost).toEqual(["C2"]);
    expect(detail.flagged).toEqual(expect.arrayContaining([expect.stringContaining("scenario S2 dropped: retired by the review"), expect.stringMatching(/lost: C2 .*send the plan back/)]));
  });

  it("revises the plan a person sent back at its gate, with what they said", async () => {
    const back = gateOf(["no panic"], [], { decision: "sent_back", reason: "keep the steps, redo the scenarios", requested: { criteria: ["no panic", "stays selected"], cases: [], brief: "the brief", assumptions: [], slices: [{ title: "step one", touchpoints: [] }] } });
    const { run, calls } = setup();
    await run(context({ approvals: [back], replan } as never));
    const first = calls.find((c) => c.pack === "plan")!;
    expect(first.plan).toMatchObject({ brief: "the brief", slices: [{ title: "step one" }], review: [expect.stringContaining("keep the steps, redo the scenarios")], replan });
    // A first plan sent back is revised too, from the plan the person saw (FP-009).
    const plain = setup();
    await plain.run(context({ approvals: [back] } as never));
    expect(plain.calls.find((c) => c.pack === "plan")!.plan).toMatchObject({ brief: "the brief", slices: [{ title: "step one" }], review: [expect.stringContaining("keep the steps, redo the scenarios")] });
  });

  it("hands a first plan's test design neither", async () => {
    const { run, calls } = setup();
    await run(context());
    const first = calls.find((c) => c.pack === "test_design")!;
    expect(first.plan?.replan).toBeUndefined();
    expect(first.plan?.cases).toBeUndefined();
  });
});

describe("a narrow test change", () => {
  const steps = [
    { title: "guard j", est_loc: 12, touchpoints: ["board/src/keys.rs"], acceptance: ["no panic"] },
    { title: "keep selection", est_loc: 8, touchpoints: ["board/src/app.rs"], acceptance: ["stays selected"] },
  ];
  const scene = (id: string, ref: string, then: string) => ({ id, title: then, criterion: ref === "C1" ? "no panic" : "stays selected", criterion_ref: ref, type: "happy", given: "a list", when: `${id} runs`, then, approach: `Given a list, when ${id} runs, then ${then} (unit)`, data_needs: [], layer: "unit", version: 1 });
  const approvedCases = [scene("S1", "C1", "nothing panics"), scene("S2", "C1", "an empty list opens"), scene("S3", "C2", "the row stays selected")];
  const approvedPlan = planOf({ brief: "Guard", criteria: ["no panic", "stays selected"], assumptions: [], slices: steps, rollback: "revert", outOfScope: [], version: 1 });
  const gate = {
    id: "a", taskId: "t", kind: "awaiting_approval", decision: "approved", reason: null, response: { approver: "ana" }, createdAt: new Date(0), decidedAt: new Date(0),
    requested: {
      summary: "planned", brief: "Guard", criteria: ["no panic", "stays selected"], assumptions: [], slices: steps, rollback: "revert", plan: approvedPlan, planIssues: [],
      cases: approvedCases, risk: { level: "low", machine: "low", scores: {} }, approvalRule: { needed: 1 }, verdicts: { coverage: "proceed", plan: "proceed", risk: "proceed" },
      size: { verdict: "ok" }, decisions: { plan_check: "rec-1" }, flagged: [], rounds: { tests: 1, plan: 1 }, lane: "full", map: null,
      approvers: ["ana"], reason: "stale", autoAnswers: { x: 1 },
    },
  } as never;
  const only = {
    tests: ["board/src/keys.test.rs"],
    scenarios: [{ id: "S2", criterion_ref: "C1", type: "happy", given: "a list", when: "S2 runs", then: "an empty list opens", layer: "unit" }],
    reason: "S2 asserts an empty list opens; the ticket retires it",
    locked: "Everything else is locked.",
  };
  const replan = { raised_by: "implementing (a test change)", reason: "The implementer asks to change a locked test: S2 asserts a retired behaviour", only_tests: only };
  const answer = (replaces: Array<string | null>, ...cases: Array<ReturnType<typeof scene>>): StageResult => ({ outcome: "pass", detail: { summary: "designed", cases, replaces }, events: [{ at: "t", kind: "stage.note", payload: { from: "tests" } }], usage: { turns: 2, costUsd: 0.25 } });
  const changed = scene("S1", "C1", "an empty list says it is empty");

  it("asks the designer alone, with every approved scenario and the named ones, and keeps the plan, the steps and every id as approved", async () => {
    const { run, calls, decided } = setup({ test_design: [answer(["S2"], changed)] });
    const result = await run(context({ approvals: [gate], replan } as never));
    expect(calls.map((c) => c.pack)).toEqual(["test_design"]);
    expect(calls[0]!.plan?.cases).toEqual(approvedCases);
    expect(calls[0]!.plan?.replan?.only_tests).toEqual(only);
    expect(decided).toEqual([]);
    expect(result.outcome).toBe("pass");
    const detail = result.detail as Record<string, unknown> & { cases: Array<{ id: string; then: string }> };
    expect(detail.slices).toEqual(steps);
    expect(detail.plan).toEqual(approvedPlan);
    expect(detail.cases.map((c) => [c.id, c.then])).toEqual([["S1", "nothing panics"], ["S2", "an empty list says it is empty"], ["S3", "the row stays selected"]]);
    expect(detail.cases[0]).toEqual(approvedCases[0]);
    expect(detail.cases[2]).toEqual(approvedCases[2]);
  });

  it("puts what changed on the gate: the scenario before and after, the tests and the reason; and keeps the replan, so a clock never approves it", async () => {
    const { run } = setup({ test_design: [answer(["S2"], changed)] });
    const detail = (await run(context({ approvals: [gate], replan } as never))).detail as Record<string, unknown>;
    expect(detail.testChange).toEqual({ reason: only.reason, tests: only.tests, scenarios: [{ id: "S2", before: "given a list, when S2 runs, then an empty list opens", after: ["given a list, when S1 runs, then an empty list says it is empty"] }], unchanged: 2 });
    expect(detail.replan).toMatchObject({ reason: replan.reason });
    expect(detail.flagged).toEqual([]);
  });

  it("carries nothing of the approved gate that belongs to that gate: no approver names, no old reason, no decision records", async () => {
    const { run } = setup({ test_design: [answer(["S2"], changed)] });
    const detail = (await run(context({ approvals: [gate], replan } as never))).detail as Record<string, unknown>;
    for (const key of ["approvers", "reason", "autoAnswers"]) expect(detail, key).not.toHaveProperty(key);
    expect(detail.decisions).toEqual({});
    expect(detail.risk).toEqual({ level: "low", machine: "low", scores: {} });
    expect(detail.approvalRule).toEqual({ needed: 1 });
  });

  it("leaves the slice ledger valid: the steps are as approved, so a finished slice is still finished after the resume", async () => {
    const { run } = setup({ test_design: [answer(["S2"], changed)] });
    const detail = (await run(context({ approvals: [gate], replan } as never))).detail as { slices: Array<{ title: string; est_loc: number }> };
    const previous = { schema: 1 as const, slices: [{ id: 1, title: "guard j", status: "committed" as const, commit: "abc1234" }, { id: 2, title: "keep selection", status: "pending" as const, commit: null }] };
    const ledger = resumeLedger({ planned: detail.slices, previous, reachable: () => true })!;
    expect(ledger.slices.map((s) => [s.id, s.title, s.status, s.commit])).toEqual([[1, "guard j", "committed", "abc1234"], [2, "keep selection", "pending", null]]);
  });

  it("falls back to the full re-plan, saying why on the gate, when the answer is for a scenario that was not named", async () => {
    const { run, calls } = setup({ test_design: [answer(["S3"], scene("S3", "C2", "sneaky"))] });
    const result = await run(context({ approvals: [gate], replan } as never));
    expect(calls.map((c) => c.pack).slice(0, 3)).toEqual(["test_design", "plan", "test_design"]);
    // The full run's designer is not told the narrow ask.
    expect(calls[2]!.plan?.replan?.only_tests).toBeUndefined();
    expect((result.detail as { flagged: string[] }).flagged).toContainEqual(expect.stringMatching(/narrow test change refused.*S3/));
  });

  it("logs and flags a replan the machine refused the narrow path for, and plans in full without the refusal in the planner's evidence", async () => {
    const lines: string[] = [];
    const { run, calls } = setup({}, { log: (l) => lines.push(l) });
    const result = await run(context({ approvals: [gate], replan: { raised_by: "implementing (a test change)", reason: "r", narrow_refused: "the request names no scenario of the approved plan" } } as never));
    expect(lines).toContainEqual("plan stage: narrow test change refused for task t1: the request names no scenario of the approved plan");
    expect(calls.map((c) => c.pack)).toEqual(["plan", "test_design"]);
    expect(calls[0]!.plan?.replan).not.toHaveProperty("narrow_refused");
    expect((result.detail as { flagged: string[] }).flagged).toContainEqual("replan: the narrow test change refused (the request names no scenario of the approved plan); planned in full");
  });

  it("falls back to the full re-plan when the approved gate has no plan to merge into", async () => {
    const bare = { ...(gate as never as Record<string, unknown>), requested: { criteria: ["no panic"], cases: approvedCases } } as never;
    const { run, calls } = setup();
    await run(context({ approvals: [bare], replan } as never));
    expect(calls.map((c) => c.pack)).toEqual(["plan", "test_design"]);
  });

  it("ends the stage as the designer did when it asks a question, and does not plan in full", async () => {
    const asking: StageResult = { outcome: "needs_input", detail: { questions: [{ question: "which?", recommended: "a" }] } };
    const { run, calls } = setup({ test_design: [asking] });
    const result = await run(context({ approvals: [gate], replan } as never));
    expect(result.outcome).toBe("needs_input");
    expect(calls.map((c) => c.pack)).toEqual(["test_design"]);
  });
});

describe("planStage's review lines and notes (the pack text review)", () => {
  const highTask = { ...task, record: { ...record, risk: "high" } } as unknown as TaskRow;
  const council = { policies: { for: async () => ({ decisions: {}, graph: true, factory: { plan: { coverage_rounds: 3, plan_check_retries: 2, council: { enabled: true, rounds: 2, on_risk: "high", on_size: ["L", "XL"] } } } }) } } as Partial<PlanDeps>;
  const finding = (path: string, line: number): StageResult => ({ outcome: "pass", detail: { summary: "a gap", findings: [{ path, line, severity: "security", title: "No auth", body: "why", confidence: 0.9 }] } });
  const unsureFit = { ...good.plan_check, fits_record: { score: 2, confidence: 0.3 } };

  it("names the step of a council finding in the planner's review, and leaves out the place of a finding about the whole plan", async () => {
    const step = setup({ council_security: [finding("board/src/keys.rs", 2), silent()] }, council);
    await step.run(context({ task: highTask }));
    expect(step.calls.find((c) => c.runId === "r1-plan-2")!.plan!.review).toEqual(["council security, step 2 (board/src/keys.rs): No auth: why"]);
    const whole = setup({ council_security: [finding("plan", 1), silent()] }, council);
    await whole.run(context({ task: highTask }));
    expect(whole.calls.find((c) => c.runId === "r1-plan-2")!.plan!.review).toEqual(["council security: No auth: why"]);
  });

  it("hands the council round 2 the place of each finding of round 1", async () => {
    const { run, calls } = setup({ council_security: [finding("board/src/keys.rs", 2), silent()] }, council);
    await run(context({ task: highTask }));
    const round2 = calls.find((c) => c.runId === "r1-council-security-2")!.plan!.council!;
    expect(round2.transcript[0]!.findings[0]).toMatchObject({ path: "board/src/keys.rs", line: 2 });
  });

  it("gives a plan a person sent back as `person: <note>` with no instruction of the machine's", async () => {
    const steps = [{ title: "guard j", est_loc: 12, touchpoints: ["board/src/keys.rs"], acceptance: ["no panic"] }];
    const sentBack = { id: "a", taskId: "t1", kind: "awaiting_approval", requested: { brief: "Guard", criteria: ["no panic"], assumptions: [], slices: steps }, decision: "sent_back", reason: "keep the  rename\nout of it", response: null, createdAt: new Date(), decidedAt: new Date() } as never;
    const { run, calls } = setup();
    await run(context({ approvals: [sentBack], replan: { raised_by: "awaiting_approval", reason: "a person sent it back" } } as never));
    expect(calls[0]!.plan?.review).toEqual(["person: keep the rename out of it"]);
  });

  it("tells the planner which question the plan check was unsure of, not that the plan does not fit", async () => {
    const { run, calls } = setup({ answers: { plan_check: [unsureFit, good.plan_check] } });
    await run(context());
    expect(calls.filter((c) => c.pack === "plan")[1]!.plan?.review).toEqual(["the plan check was not sure whether the plan builds what the record's goal asks, no more and no less"]);
  });

  it("gives the fast lane's move to the full lane the same reason", async () => {
    const { run } = setup({ answers: { plan_check: [unsureFit, good.plan_check] } });
    const result = await run(context({ task: fastTask }));
    expect(result.detail).toMatchObject({ lane: "full", laneNote: "the plan check was not sure whether the plan builds what the record's goal asks, no more and no less; planned again in full" });
  });

  it("gives the high-risk recipe only to a high-risk plan, and names the level", async () => {
    const high = setup({ answers: { plan_check: [bad, good.plan_check] } });
    await high.run(context({ task: highTask }));
    expect(high.calls.filter((c) => c.pack === "plan")[1]!.plan?.review).toEqual(["the plan check found the plan not appropriate to its high risk: a high-risk plan keeps its steps small and, when it moves data or changes a shared contract, names a migration or a flag strategy"]);
    const medium = setup({ answers: { plan_check: [bad, good.plan_check] } });
    await medium.run(context());
    expect(medium.calls.filter((c) => c.pack === "plan")[1]!.plan?.review).toEqual(["the plan check found the plan not appropriate to its medium risk"]);
  });

  it("says what the machine saw in a thin criterion: the word that matched, and that nothing needs adding when there is no limit", async () => {
    const limited = planned({ criteria: ["no panic", "locks after five failures"], slices: [{ title: "guard j", est_loc: 12, touchpoints: ["board/src/keys.rs"], acceptance: ["no panic", "locks after five failures"] }] });
    const { run, calls } = setup({ plan: [limited], test_design: [scenes(["C1"], ["C2"]), scenes()] });
    const result = await run(context());
    expect(calls[2]!.plan?.coverage_notes).toEqual([expect.stringContaining("\"locks\", a word that often marks")]);
    // The designer was told and added nothing: the words guessed, so the loop ends and the gate is not flagged for it.
    expect(calls.filter((c) => c.pack === "test_design")).toHaveLength(2);
    expect(result.detail).toMatchObject({ rounds: { tests: 2 }, flagged: [], coverageReport: { thin: ["C2"], open: [] } });
  });

  it("gives the narrow test change the frames of the spec the gate was approved with", async () => {
    const steps = [{ title: "guard j", est_loc: 12, touchpoints: ["board/src/keys.rs"], acceptance: ["no panic"] }];
    const approvedCase = { id: "S1", title: "t", criterion: "no panic", criterion_ref: "C1", type: "happy", given: "a list", when: "S1 runs", then: "nothing panics", approach: "a", data_needs: [], layer: "e2e", frame_ref: "1:2", version: 1 };
    const gate = { id: "a", taskId: "t", kind: "awaiting_approval", decision: "approved", reason: null, response: {}, createdAt: new Date(0), decidedAt: new Date(0), requested: { brief: "Guard", criteria: ["no panic"], assumptions: [], slices: steps, rollback: "revert", plan: planOf({ brief: "Guard", criteria: ["no panic"], assumptions: [], slices: steps, rollback: "revert", outOfScope: [], version: 1 }), cases: [approvedCase], design: { ref: null, spec } } } as never;
    const only = { tests: ["a.test.rs"], scenarios: [{ id: "S1", criterion_ref: "C1", type: "happy", given: "a list", when: "S1 runs", then: "nothing panics", layer: "e2e" }], reason: "r", locked: "Everything else is locked." };
    const { run, calls } = setup({ test_design: [{ outcome: "pass", detail: { summary: "d", cases: [{ ...approvedCase, then: "nothing panics at all" }], replaces: ["S1"] } }] });
    await run(context({ approvals: [gate], replan: { raised_by: "implementing (a test change)", reason: "r", only_tests: only } } as never));
    expect(calls[0]!.plan?.frames).toEqual([{ id: "1:2", name: "Checkout", viewport: "1440x900", states: ["default", "error"] }]);
  });

  it("gives the decomposer the plan's steps when the split follows a plan, and none when the estimate alone ended the stage", async () => {
    const big = planned({ slices: [{ title: "everything", est_loc: 3000, touchpoints: ["a.ts"], acceptance: ["x"] }], steps: [{ description: "do everything", files: ["a.ts"], done_when: ["C1 holds C2 holds"], est_loc: 3000 }] });
    const sized = (loc: number) => ({ est_loc: { score: loc, confidence: 0.95 }, est_files: { score: 1, confidence: 0.95 }, reviewable: { value: true, p: 0.95 } });
    const words = Array.from({ length: 25 }, (_, i) => `w${i}`).join(" ");
    const part = (covers: string[], order: number, depends_on: number[] = []) => ({ title: "Part", goal: words, acceptance_criteria: ["it works"], covers, files_hint: [], est_loc: 400, depends_on, order });
    const seen: Array<import("@hardness/contracts").SplitContext> = [];
    const both = { ...task, criteria: ["csv downloads", "pdf downloads"] } as unknown as TaskRow;
    const yes = { covers: { value: true, p: 0.95 }, no_overlap: { value: true, p: 0.95 }, stand_alone: { value: true, p: 0.95 } };
    for (const [loc, plan] of [[2, big], [6, big]] as const) {
      const base = setup({ plan: [plan] });
      base.deps.size = { decide: async () => sized(loc) };
      base.deps.split = { decompose: async (c) => (seen.push(c), { children: [part(["C1"], 1), part(["C2"], 2, [1])] }), check: async () => yes };
      await planStage(base.deps)(context({ task: both }));
    }
    expect(seen[0]!.planSteps).toEqual([{ description: "do everything", files: ["a.ts"], est_loc: 3000 }]);
    expect(seen[1]!.planSteps).toBeUndefined();
  });
});

describe("plan_check sees the plan's migration and flags (PQ-003)", () => {
  it("hands plan_check the migration and the flags the planner wrote", async () => {
    const { run, decided } = setup({ plan: [planned({ migration: "backfill the new column, then switch reads", flags: ["guard_j"] })] });
    await run(context());
    expect(decided.find((d) => d.pack === "plan_check")!.plan).toMatchObject({ migration: "backfill the new column, then switch reads", flags: ["guard_j"] });
  });

  it("hands plan_check an empty migration and no flags when the planner gave none, so the state can say 'none given'", async () => {
    const { run, decided } = setup();
    await run(context());
    expect(decided.find((d) => d.pack === "plan_check")!.plan).toMatchObject({ migration: "", flags: [] });
  });
});
