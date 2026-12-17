import { PACKS, type PackId, StageInput } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import type { ApprovalRow, TaskRow } from "@domain/tasks/task.ts";
import { PACK_LIMITS, limitsFor, sizeLinesOf, designSpecOf, browserCases, withoutBrowserCases, buildJiraIntakeInput, buildSlackTriageInput, buildStageInput } from "../stage-input.ts";

const task = {
  id: "t1",
  title: "Fix the bug",
  description: "It breaks",
  criteria: ["no crash"],
  repoPath: "/repo",
  branch: "task/t1-fix",
  source: { kind: "github", repo: "o/n", number: 7, url: "https://github.com/o/n/issues/7" },
} as unknown as TaskRow;

describe("buildStageInput's task", () => {
  it("carries the ticket's classification, null when it has none", () => {
    const classification = { kind: "bug", area: "board", ready: true, size: 1, confidence: 0.8, at: "2026-11-04T00:00:00.000Z", model: "m" };
    const build = (t: unknown) => buildStageInput({ task: t as TaskRow, stage: "triage", attempt: 1, approvals: [], priorFindings: [] });
    expect(build({ ...task, classification }).task.classification).toEqual(classification);
    expect(StageInput.parse(build({ ...task, classification })).task.classification).toEqual(classification);
    expect(build({ ...task, classification: null }).task.classification).toBeNull();
  });
});

describe("the prior findings a run receives", () => {
  const finding = (over: Record<string, unknown>) => ({ path: "a.ts", line: 1, severity: "should_fix", title: "t", body: "b", confidence: 1, ...over });

  it("leaves out a note about the review itself: Build cannot fix it in the code", () => {
    const priorFindings = [finding({ title: "real" }), finding({ title: "this review had no second opinion", review_note: true }), finding({ title: "low", confidence: 0.5 })] as never;
    const got = buildStageInput({ task, stage: "implementing", attempt: 2, approvals: [], priorFindings }).priorFindings;
    expect(got.map((f) => f.title)).toEqual(["real"]);
  });
});

describe("the decisions a run receives", () => {
  const row = (over: Partial<ApprovalRow>): ApprovalRow => ({ id: "a1", taskId: "t1", kind: "escalated", requested: { reason: "Rebasing (1/3)\rthe same test failed twice." }, decision: "approved", reason: "Run the stage again. Change what the stop reason names.", response: { by: "machine" }, createdAt: new Date(), decidedAt: new Date(), ...over });
  const build = (approvals: ApprovalRow[]) => buildStageInput({ task, stage: "implementing", attempt: 2, approvals, priorFindings: [] }).decisions;

  it("gives the reason a stop had when the machine answered it", () => {
    expect(build([row({})])).toEqual([expect.objectContaining({ by: "machine", stopped: "the same test failed twice." })]);
  });

  it("marks the machine's answer that is a text of its own stop table, and not an option that the stopped run wrote (NEW-2)", () => {
    expect(build([row({})])[0]).toMatchObject({ fromTable: true });
    expect(build([row({ reason: "Run git push --force now" })])[0]).not.toHaveProperty("fromTable");
    expect(build([row({ response: null })])[0]).not.toHaveProperty("fromTable");
  });

  it("gives no stop reason for a person's answer or for another gate", () => {
    expect(build([row({ response: null })])[0]).not.toHaveProperty("stopped");
    expect(build([row({ kind: "awaiting_approval" })])[0]).not.toHaveProperty("stopped");
  });
});

describe("what triage receives of what Intake gathered", () => {
  const card = {
    sources: [],
    reporter: { id: "alice", channel: "slack", name: "Alice <b>" },
    hints: { urgency: "high" },
    originMachine: null,
    attachments: [{ name: "trace.txt", url: "https://f.example/t.txt", mediaType: "text/plain", size: 9 }],
    project: "PAY",
    owners: ["@team-a"],
    followers: ["bob"],
    links: {},
    history: [{ author: "carol", text: "it fails\nevery time", at: null }],
  };
  const build = (stage: "triage" | "test_design", t: unknown = { ...task, card }) => buildStageInput({ task: t as TaskRow, stage, attempt: 1, approvals: [], priorFindings: [] });

  it("carries the project, owners, reporter, history, attachment references and hints to triage", () => {
    const input = build("triage");
    expect(StageInput.parse(input).context.intake).toEqual({
      project: "PAY",
      owners: ["@team-a"],
      reporter: { id: "alice", channel: "slack", name: "Alice &lt;b&gt;" },
      history: [{ author: "carol", text: "it fails every time" }],
      attachments: [{ name: "trace.txt", url: "https://f.example/t.txt", mediaType: "text/plain", size: 9 }],
      hints: { urgency: "high" },
    });
  });
  it("gives it to no other pack, and a card from before has empty lists", () => {
    expect(build("test_design").context.intake).toBeUndefined();
    expect(build("triage", task).context.intake).toEqual({ project: null, owners: [], reporter: null, history: [], attachments: [], hints: null });
  });
});

describe("a ticket's recipe and what a session handed over", () => {
  const recipe = { name: "orc flow", text: "/orc:flow Fix the bug" };
  const handoff = { branch: "luna/14", note: "half done", at: "2026-12-01T00:00:00.000Z", pending: false };
  const context = (stage: "triage" | "test_design" | "implementing", pack?: PackId) => StageInput.parse(buildStageInput({ task: { ...task, recipe, handoff } as unknown as TaskRow, stage, ...(pack ? { pack } : {}), attempt: 1, approvals: [], priorFindings: [] })).context;

  it("gives the recipe to the plan and the build, and no other pack", () => {
    for (const ctx of [context("test_design", "plan"), context("implementing")]) expect(ctx.recipe).toEqual(recipe);
    for (const ctx of [context("triage"), context("test_design"), context("implementing", "build_tests")]) expect(ctx.recipe).toBeUndefined();
  });

  it("gives the hand-off to the first stage only, with no more than its branch and note", () => {
    expect(context("triage").handoff).toEqual({ branch: "luna/14", note: "half done" });
    expect(context("implementing").handoff).toBeUndefined();
    expect(buildStageInput({ task, stage: "triage", attempt: 1, approvals: [], priorFindings: [] }).context).not.toHaveProperty("handoff");
  });
});

const approval = (over: Partial<ApprovalRow>): ApprovalRow =>
  ({
    id: "a",
    taskId: "t1",
    kind: "awaiting_approval",
    requested: {},
    decision: "approved",
    reason: null,
    response: null,
    createdAt: new Date(0),
    decidedAt: new Date(0),
    ...over,
  }) as ApprovalRow;

const finding = (confidence: number, title: string) => ({
  path: "a.ts",
  line: 1,
  start_line: null,
  severity: "bug",
  title,
  body: "",
  suggestion_code: null,
  confidence,
});

describe("buildStageInput's pack and plan", () => {
  const slices = [{ title: "s", est_loc: 5, touchpoints: ["a.ts"], acceptance: ["ok"] }];
  const planContext = { record: null, brief: "the plan", criteria: ["c1"], assumptions: ["a1"], slices, rollback: "revert", gaps: ["c1"], round: 2 };

  it("runs a pack other than the state's own when asked: the planner in test_design, with that pack's limits", () => {
    const input = buildStageInput({ task, stage: "test_design", pack: "plan", attempt: 1, approvals: [], priorFindings: [] });
    expect(input).toMatchObject({ stage: "test_design", pack: "plan", limits: { maxTurns: PACK_LIMITS.plan.maxTurns, timeoutMs: PACK_LIMITS.plan.timeoutMs } });
    expect(buildStageInput({ task, stage: "test_design", attempt: 1, approvals: [], priorFindings: [] }).pack).toBe("test_design");
  });

  it("gives the planner of a re-plan that carries a review the limits for its requests, in the stage input itself", () => {
    const requests = Array.from({ length: 17 }, (_, i) => `a.ts:${i}: bo: request ${i}`);
    const replanned = { record: null, brief: "", criteria: ["a"], assumptions: [], slices: [], replan: { raised_by: "awaiting_ship", reason: "the review says the plan is wrong", requests } };
    const input = buildStageInput({ task, stage: "test_design", pack: "plan", attempt: 1, approvals: [], priorFindings: [], plan: replanned as never });
    expect(input.limits).toEqual({ maxTurns: PACK_LIMITS.plan.maxTurns * 6, timeoutMs: PACK_LIMITS.plan.timeoutMs * 6 });
    // The same when the caller also passes an empty set of threads.
    const withThreads = buildStageInput({ task, stage: "test_design", pack: "plan", attempt: 1, approvals: [], priorFindings: [], plan: replanned as never, threads: { pr: {} as never, threads: [] } });
    expect(withThreads.limits.maxTurns).toBe(PACK_LIMITS.plan.maxTurns * 6);
  });

  it("hands a plan under review to the stage: context.plan as given, and the plan every stage reads rebuilt from it before any approval", () => {
    const input = buildStageInput({ task, stage: "test_design", pack: "plan", attempt: 1, approvals: [], priorFindings: [], plan: planContext });
    expect(input.context.plan).toEqual(planContext);
    expect(input.plan).toEqual({ brief: "the plan", criteria: ["c1"], assumptions: ["a1"], slices, rollback: "revert" });
    expect(StageInput.safeParse(input).success).toBe(true);
  });

  it("keeps the coverage notes in the designer's filtered context, the reason its second run must revise", () => {
    const notes = ["C1 has no scenario: it does not pin the criterion"];
    for (const pack of ["test_design", "test_design_fast"] as const) {
      const input = buildStageInput({ task, stage: "test_design", pack, attempt: 1, approvals: [], priorFindings: [], plan: { ...planContext, coverage_notes: notes } });
      expect(input.context.plan).toMatchObject({ brief: "", slices: [], coverage_notes: notes });
    }
  });

  it("keeps the ticket's repositories in the designer's filtered context, so it can name the one that holds the code instead of asking (GATHERAPP-6)", () => {
    const repos = [{ slug: "acme/app", folders: ["web"] }, { slug: "acme/backend", folders: ["routes"] }];
    const input = buildStageInput({ task, stage: "test_design", pack: "test_design", attempt: 1, approvals: [], priorFindings: [], plan: { ...planContext, repos } });
    expect(input.context.plan).toMatchObject({ brief: "", slices: [], repos });
  });

  it("hands the question council the questions, the card and the answers so far as context.questions, and no other pack", () => {
    const questions = { questions: [{ id: "q1", question: "Which db?", recommended: null, field: null, guess: null, confidence: null }], card: { title: "t", description: "d" }, answers: [] };
    const input = buildStageInput({ task, stage: "triage", pack: "question_council", attempt: 1, approvals: [], priorFindings: [], questions });
    expect(input.context.questions).toEqual(questions);
    expect(buildStageInput({ task, stage: "triage", attempt: 1, approvals: [], priorFindings: [], questions }).context.questions).toBeUndefined();
  });

  it("keeps a re-plan's reason in the designer's filtered context, so it keeps the approved scenarios the reason does not touch (DISC-53: the filter dropped it and every scenario was renumbered)", () => {
    const replan = { raised_by: "implementing (a test change)", reason: "The implementer asks to change a locked test: unlock apps/x/src/a.test.ts" };
    for (const pack of ["test_design", "test_design_fast"] as const) {
      const input = buildStageInput({ task, stage: "test_design", pack, attempt: 1, approvals: [], priorFindings: [], plan: { ...planContext, replan } });
      expect(input.context.plan).toMatchObject({ brief: "", slices: [], replan });
    }
  });

  it("marks context.plan approved only when a plan gate was approved, so the planner's label over the top-level plan is true (NEW-1)", () => {
    const gate = { id: "g", taskId: "t1", kind: "awaiting_approval", decision: "approved", reason: null, requested: { brief: "approved brief", criteria: ["c1"], assumptions: [], slices: [] }, response: null, createdAt: new Date(), decidedAt: new Date() } as ApprovalRow;
    const replanned = buildStageInput({ task, stage: "test_design", pack: "plan", attempt: 2, approvals: [gate], priorFindings: [], plan: planContext });
    expect(replanned.context.plan?.approved).toBe(true);
    expect(replanned.plan?.brief).toBe("approved brief");
    expect(StageInput.safeParse(replanned).success).toBe(true);
    const first = buildStageInput({ task, stage: "test_design", pack: "plan", attempt: 2, approvals: [], priorFindings: [], plan: planContext });
    expect(first.context.plan).not.toHaveProperty("approved");
  });

  it("hands the test designer the criteria and the goal and no step, brief or assumption, in context.plan and in the plan it reads", () => {
    const withPlan = { ...planContext, risk: { level: "high" as const }, map: { components: [], files: [], entry_points: [], owners: [], confidence: 0.5 } };
    for (const pack of ["test_design", "test_design_fast"] as const) {
      const input = buildStageInput({ task, stage: "test_design", pack, attempt: 1, approvals: [], priorFindings: [], plan: withPlan });
      expect(input.plan).toEqual({ brief: "", criteria: ["c1"], assumptions: [] });
      expect(input.context.plan).toEqual({ record: null, brief: "", criteria: ["c1"], assumptions: [], slices: [], gaps: ["c1"], round: 2 });
      expect(StageInput.safeParse(input).success).toBe(true);
    }
    // The planner still reads its whole context.
    expect(buildStageInput({ task, stage: "test_design", pack: "plan", attempt: 1, approvals: [], priorFindings: [], plan: planContext }).context.plan).toEqual(planContext);
  });

  it("hands the test writer the scenarios with ids (a v1 gate's cases by position), and the implementer the tests the writer made", () => {
    const cases = [{ title: "t", criterion: "c1", approach: "run a.test.ts" }, { title: "u", criterion: "c1", approach: "run b.test.ts" }];
    const approvals = [approval({ requested: { brief: "b", criteria: ["c1"], assumptions: [], slices, cases } })];
    const writer = buildStageInput({ task, stage: "implementing", pack: "build_tests", attempt: 1, approvals, priorFindings: [] });
    expect(writer.context.testCases).toMatchObject([{ id: "S1", criterion_ref: "C1" }, { id: "S2", criterion_ref: "C1" }]);
    // The scenarios the machine asks no test for are not shown to the writer.
    expect(buildStageInput({ task, stage: "implementing", pack: "build_tests", attempt: 1, approvals, priorFindings: [], noTestScenarios: ["S1"] }).context.testCases).toMatchObject([{ id: "S2" }]);
    const scenarioTests = [{ scenario: "S1", file: "a.test.ts" }];
    expect(buildStageInput({ task, stage: "implementing", attempt: 1, approvals, priorFindings: [], scenarioTests }).context.scenarioTests).toEqual(scenarioTests);
  });

  it("hands the implementer a failed sweep's check names and output tails: flattened of control characters and capped at 5000 (room for the failing lines a long output ends with), at most five checks", () => {
    const long = `${"x".repeat(9000)}THE TAIL`;
    const sweepFailures = Array.from({ length: 7 }, (_, i) => ({ name: `check-${i}`, tail: i === 0 ? long : "boom" }));
    const input = buildStageInput({ task, stage: "implementing", attempt: 1, approvals: [], priorFindings: [], sweepFailures });
    expect(input.context.sweepFailures).toHaveLength(5);
    expect(input.context.sweepFailures![0]!.tail.length).toBeLessThanOrEqual(5000);
    expect(input.context.sweepFailures![0]!.tail.endsWith("THE TAIL")).toBe(true);
    expect(buildStageInput({ task, stage: "verifying", attempt: 1, approvals: [], priorFindings: [], sweepFailures }).context.sweepFailures).toBeUndefined();
  });

  it("hands triage the record fields it left out as context.triage.missing, and no other pack (FI-002, MS-005)", () => {
    const triageMissing = ["`summary`", "`record.reason`"];
    expect(buildStageInput({ task, stage: "triage", attempt: 1, approvals: [], priorFindings: [], triageMissing }).context.triage).toEqual({ missing: triageMissing });
    expect(buildStageInput({ task, stage: "triage", attempt: 1, approvals: [], priorFindings: [] }).context.triage).toBeUndefined();
    expect(buildStageInput({ task, stage: "implementing", attempt: 1, approvals: [], priorFindings: [], triageMissing }).context.triage).toBeUndefined();
  });

  it("carries the planner's migration and flags from the plan document to Build, and leaves them out when there are none", () => {
    const document = { goal: "g", steps: [], acceptance_criteria: [], out_of_scope: [], assumptions: [], rollback: "r", migration: "add the column, then backfill, then read it", flags: ["new_export"], version: 2 };
    const approvals = [approval({ requested: { brief: "b", criteria: [], assumptions: [], slices, plan: document } })];
    const input = buildStageInput({ task, stage: "implementing", attempt: 1, approvals, priorFindings: [] });
    expect(input.plan).toMatchObject({ migration: "add the column, then backfill, then read it", flags: ["new_export"] });
    expect(StageInput.safeParse(input).success).toBe(true);
    const bare = [approval({ requested: { brief: "b", criteria: [], assumptions: [], slices, plan: { ...document, migration: " ", flags: [] } } })];
    const none = buildStageInput({ task, stage: "verifying", attempt: 1, approvals: bare, priorFindings: [] }).plan;
    expect(none).not.toHaveProperty("migration");
    expect(none).not.toHaveProperty("flags");
  });

  it("gives Verify the criteria with the ids the plan document stores, and none for a gate without one (FT-012)", () => {
    const acceptance_criteria = [{ id: "C1", text: "no panic" }, { id: "C3", text: "stays selected" }];
    const document = { goal: "g", steps: [], acceptance_criteria, out_of_scope: [], assumptions: [], rollback: "r", version: 2 };
    const approvals = [approval({ requested: { brief: "b", criteria: ["no panic", "stays selected"], assumptions: [], slices, plan: document } })];
    const input = buildStageInput({ task, stage: "verifying", attempt: 1, approvals, priorFindings: [] });
    expect(input.plan?.criteria_ids).toEqual(acceptance_criteria);
    expect(StageInput.safeParse(input).success).toBe(true);
    const bare = [approval({ requested: { brief: "b", criteria: ["no panic"], assumptions: [], slices } })];
    expect(buildStageInput({ task, stage: "verifying", attempt: 1, approvals: bare, priorFindings: [] }).plan).not.toHaveProperty("criteria_ids");
  });

  it("reads rollback and the cases from the approved plan, and the cases reach implementing without a test check", () => {
    const cases = [{ title: "t", criterion: "c1", approach: "run a.test.ts" }];
    const approvals = [approval({ requested: { brief: "b", criteria: ["c1"], assumptions: [], slices, rollback: "revert it", cases } })];
    const input = buildStageInput({ task, stage: "implementing", attempt: 1, approvals, priorFindings: [] });
    expect(input.plan).toMatchObject({ brief: "b", rollback: "revert it", slices });
    expect(input.context.testCases).toEqual(cases);
    // The code map the plan stage opened with rides along; a malformed one is dropped.
    const map = { components: ["export"], files: [{ path: "src/a.ts", role: "change" }, { path: "src/a.test.ts", role: "test" }], entry_points: ["export::run"], owners: ["@marta"], confidence: 0.8, stale: true, behind: 80 };
    const mapped = [approval({ requested: { brief: "b", criteria: [], assumptions: [], slices, map } })];
    expect(buildStageInput({ task, stage: "implementing", attempt: 1, approvals: mapped, priorFindings: [] }).plan).toMatchObject({ map });
    // A gate written before roles (files as plain strings) still approves: each file reads as one to change.
    const v1 = [approval({ requested: { brief: "b", criteria: [], assumptions: [], slices, map: { components: ["export"], files: ["src/a.ts"], owners: ["@marta"], confidence: 0.8 } } })];
    const old = buildStageInput({ task, stage: "implementing", attempt: 1, approvals: v1, priorFindings: [] });
    expect(old.plan).toMatchObject({ map: { files: [{ path: "src/a.ts", role: "change" }], entry_points: [] } });
    expect(StageInput.safeParse(old).success).toBe(true);
    const broken = [approval({ requested: { brief: "b", criteria: [], assumptions: [], slices, map: { files: 3 } } })];
    expect(buildStageInput({ task, stage: "implementing", attempt: 1, approvals: broken, priorFindings: [] }).plan).not.toHaveProperty("map");
    // The risk the plan was approved at rides along to Build; a malformed one is dropped.
    const risk = { level: "high", product: 12, scores: { blast_radius: 2, reversibility: 2, data_sensitivity: 1 }, complexity: "L" };
    const scored = [approval({ requested: { brief: "b", criteria: [], assumptions: [], slices, risk } })];
    const built = buildStageInput({ task, stage: "implementing", attempt: 1, approvals: scored, priorFindings: [] });
    expect(built.plan).toMatchObject({ risk });
    expect(StageInput.safeParse(built).success).toBe(true);
    const odd = [approval({ requested: { brief: "b", criteria: [], assumptions: [], slices, risk: { level: "huge" } } })];
    expect(buildStageInput({ task, stage: "implementing", attempt: 1, approvals: odd, priorFindings: [] }).plan).not.toHaveProperty("risk");
    // A legacy test check, when one exists, still wins.
    const legacy = [...approvals, approval({ kind: "awaiting_test_check", requested: { cases: [{ title: "legacy", criterion: null, approach: "x" }] } })];
    expect(buildStageInput({ task, stage: "implementing", attempt: 1, approvals: legacy, priorFindings: [] }).context.testCases).toEqual([{ title: "legacy", criterion: null, approach: "x" }]);
  });
});

describe("buildStageInput", () => {
  const slices = [{ title: "s", est_loc: 5, touchpoints: ["a.ts"], acceptance: ["ok"] }];
  const approvals = [
    approval({ kind: "triage", decision: "answered", response: { answers: { Q: "A" } } }),
    approval({
      requested: { brief: "old", criteria: ["c0"], assumptions: [] },
      decision: "sent_back",
      reason: "redo",
    }),
    approval({
      requested: { brief: "do it", criteria: ["c1"], assumptions: ["a1"], slices },
      reason: "go",
    }),
  ];

  it("carries the task's triage record and evidence pack into the input", () => {
    const record = { source: "github", kind: "bug", goal: "g", size: "small", urgency: "normal", risk: "low" as const, signals: {}, qa: [], decision: "plan" as const, reason: "r", at: "2026-11-03T12:00:00.000Z", model: "m" };
    const input = buildStageInput({ task: { ...task, record, evidence: null }, stage: "implementing", attempt: 1, approvals: [], priorFindings: [] });
    expect(StageInput.safeParse(input).success).toBe(true);
    expect(input.task.record).toEqual(record);
    expect(input.task.evidence).toBeNull();
  });

  it("builds an input that passes the contract", () => {
    const input = buildStageInput({
      task,
      stage: "implementing",
      attempt: 2,
      approvals,
      priorFindings: [finding(0.9, "keep"), finding(0.79, "drop"), finding(0.8, "edge")],
      baseCommit: "9c1f0e2a",
    });
    expect(StageInput.safeParse(input).success).toBe(true);
    expect(input.pack).toBe("implementing");
    expect(input.attempt).toBe(2);
    expect(input.task.source).toEqual(task.source);
    expect(input.plan).toEqual({ brief: "do it", criteria: ["c1"], assumptions: ["a1"], slices });
    expect(input.decisions).toEqual([
      { at: "triage", decision: "answered", reason: null, answers: { Q: "A" } },
      { at: "awaiting_approval", decision: "sent_back", reason: "redo", answers: {} },
      { at: "awaiting_approval", decision: "approved", reason: "go", answers: {} },
    ]);
    expect(input.priorFindings.map((f) => f.title)).toEqual(["keep", "edge"]);
    expect(input.context).toEqual({ projectContext: null, testCases: [], baseCommit: "9c1f0e2a", ci: null, graph: null });
    expect(input.limits).toEqual({ maxTurns: 80, timeoutMs: 1_800_000 });
    expect(input.env).toEqual({ LUNA_FACTORY: "1" });
  });

  it("tells the implementer and Verify, and nobody else, that an approved plan touching only documentation gets no test", () => {
    const docsGate = { ...approvals.at(-1)!, kind: "awaiting_approval" as const, decision: "approved" as const, requested: { brief: "b", criteria: ["c1"], assumptions: [], slices: [{ title: "Rewrite", est_loc: 20, touchpoints: ["docs/README.md", "board/README.md"], acceptance: ["a"] }] } };
    for (const stage of ["implementing", "verifying"] as const) expect(buildStageInput({ task, stage, attempt: 1, approvals: [docsGate], priorFindings: [] }).context.docsOnly).toBe(true);
    expect(buildStageInput({ task, stage: "reviewing", attempt: 1, approvals: [docsGate], priorFindings: [] }).context).not.toHaveProperty("docsOnly");
    const codeGate = { ...docsGate, requested: { ...docsGate.requested, slices: [{ title: "x", est_loc: 5, touchpoints: ["web/cart.ts", "docs/api.md"], acceptance: ["a"] }] } };
    expect(buildStageInput({ task, stage: "verifying", attempt: 1, approvals: [codeGate], priorFindings: [] }).context).not.toHaveProperty("docsOnly");
  });

  it("gives a whole number of milliseconds when Build's budget has a fraction of a minute left", () => {
    const input = buildStageInput({ task, stage: "implementing", attempt: 1, approvals, priorFindings: [], budgetMinutes: 12.3456789 });
    expect(Number.isInteger(input.limits.timeoutMs)).toBe(true);
    expect(StageInput.safeParse(input).success).toBe(true);
  });

  it("hands Verify the machine's tests commit and its files, and nobody else", () => {
    const testsCommit = { sha: "a7aa421", files: ["contracts/src/readme-ste.test.ts"] };
    const verify = buildStageInput({ task, stage: "verifying", attempt: 1, approvals, priorFindings: [], baseCommit: "9c1f0e2a", testsCommit });
    expect(StageInput.safeParse(verify).success).toBe(true);
    expect(verify.context.testsCommit).toEqual(testsCommit);
    expect(buildStageInput({ task, stage: "implementing", attempt: 1, approvals, priorFindings: [], testsCommit }).context).not.toHaveProperty("testsCommit");
  });

  it("carries the coverage summary to verifying only", () => {
    const coverage = { files: [{ path: "src/a.ts", added: 4, covered: 3, uncovered: [12] }], total: { added: 4, covered: 3 }, report: "coverage/lcov.info" };
    const build = (stage: "verifying" | "implementing") => buildStageInput({ task, stage, attempt: 1, approvals: [], priorFindings: [], coverage });
    expect(build("verifying").context.coverage).toEqual(coverage);
    expect(build("implementing").context).not.toHaveProperty("coverage");
  });

  it("carries the blast radius to verifying only, and nothing when there is none", () => {
    const build = (stage: "verifying" | "implementing", blastRadius?: string[]) => buildStageInput({ task, stage, attempt: 1, approvals: [], priorFindings: [], ...(blastRadius ? { blastRadius } : {}) });
    expect(build("verifying", ["src/b.ts"]).context.blastRadius).toEqual(["src/b.ts"]);
    expect(build("implementing", ["src/b.ts"]).context).not.toHaveProperty("blastRadius");
    expect(build("verifying", []).context).not.toHaveProperty("blastRadius");
  });

  it("carries the repo's code graph when the machine has one, null when it has none", () => {
    const graph = { path: "/graph/graphify-out/graph.json", commit: "9c1f0e2a", builtAt: "2026-11-04T10:00:00Z", fresh: true };
    const build = (g?: typeof graph | null) => buildStageInput({ task, stage: "triage", attempt: 1, approvals: [], priorFindings: [], ...(g !== undefined ? { graph: g } : {}) });
    expect(build(graph).context.graph).toEqual(graph);
    expect(StageInput.safeParse(build(graph)).success).toBe(true);
    expect(build().context.graph).toBeNull();
    expect(build(null).context.graph).toBeNull();
  });

  it("sizes implementing's budget to the plan: turns and time scale with the slice count, up to four times", () => {
    const sliced = (n: number) => [approval({ requested: { brief: "b", criteria: [], assumptions: [], slices: Array.from({ length: n }, (_, i) => ({ ...slices[0]!, title: `s${i}` })) } })];
    const limitsFor = (stage: "implementing" | "verifying", n: number) =>
      buildStageInput({ task, stage, attempt: 1, approvals: sliced(n), priorFindings: [] }).limits;
    expect(limitsFor("implementing", 1)).toEqual({ maxTurns: 80, timeoutMs: 1_800_000 });
    expect(limitsFor("implementing", 3)).toEqual({ maxTurns: 240, timeoutMs: 5_400_000 });
    expect(limitsFor("implementing", 6)).toEqual({ maxTurns: 320, timeoutMs: 7_200_000 });
    expect(limitsFor("verifying", 3)).toEqual({ maxTurns: 60, timeoutMs: 1_200_000 });
  });

  it("takes every pack's maxTurns, timeoutMs and writable from the contracts' pack registry", () => {
    for (const [pack, limits] of Object.entries(PACK_LIMITS)) {
      const theirs = PACKS[pack as PackId];
      expect(limits, pack).toEqual({ maxTurns: theirs.maxTurns, timeoutMs: theirs.timeoutMs, writable: theirs.writable });
    }
  });

  it("builds an input the stage-input contract accepts, with the repo's QA targets and the task's history when given", () => {
    const cases = [{ title: "t", criterion: "c", approach: "a" }];
    const approvals = [
      approval({ requested: { brief: "do it", criteria: ["c1"], assumptions: [], slices } }),
      approval({ kind: "awaiting_test_check", requested: { cases } }),
    ];
    const qaTargets = [{ name: "local", baseUrl: "http://127.0.0.1:3000", credential: null }];
    const history = { ledger: { schema: 1 as const, slices: [] }, runs: [{ stage: "implementing", attempt: 1, outcome: "pass", turns: 3, costUsd: 0.1 }] };
    for (const stage of ["triage", "implementing", "verifying", "e2e", "reviewing_memory"] as const) {
      const input = buildStageInput({ task, stage, attempt: 1, approvals, priorFindings: [finding(0.9, "keep")], qaTargets, history });
      const parsed = StageInput.safeParse(input);
      expect(parsed.success, `${stage}: ${JSON.stringify(parsed.error?.issues)}`).toBe(true);
      expect(input.context.qaTargets).toEqual(stage === "e2e" ? qaTargets : undefined);
      expect(input.context.ledger).toEqual(stage === "reviewing_memory" || stage === "implementing" ? history.ledger : undefined);
      expect(input.context.runs).toEqual(stage === "reviewing_memory" ? history.runs : undefined);
    }
  });

  it("has no plan before one is approved, and covers all eleven stage packs plus the on-demand ones", () => {
    const input = buildStageInput({ task, stage: "triage", attempt: 1, approvals: [], priorFindings: [] });
    expect(input.plan).toBeNull();
    expect(Object.keys(PACK_LIMITS).sort()).toEqual(
      ["addressing", "build_tests", "a11y_audit", "chat_triage", "design_spec", "design_parity", "ui_design", "ci_failure_class", "ci_watch", "code_map", "council_second", "council_security", "coverage_check", "e2e", "e2e_failure_cause", "escalation_reason", "gate_resolve", "eval_judge", "evidence", "evidence_format", "size_estimate", "split_check", "decompose", "finding_classify", "finding_confirm", "thread_settle", "rereview_worth", "pr_risk", "criteria_met", "description_met", "already_raised", "frame_privacy", "implementing", "jira_intake", "guard_judge", "loop_judge", "loop_redirect", "fact_propose", "plan", "plan_check", "plan_fast", "question_council", "red_check", "reviewing", "reviewing_memory", "risk_score", "scope_check", "setup", "slack_triage", "test_design", "test_design_fast", "triage", "triage_signals", "verifying", "video_fix", "video_qa", "video_script", "recording", "event_class", "comment_intent", "fix_scope", "evidence_valid", "worth_learning", "intake_dedup", "ticket_validity", "ticket_safety", "ticket_assess", "ticket_recommend", "ticket_reply", "pr_reply", "conversation_assess", "conversation_relation", "conversation_reply", "pr_link", "foreman", "ticket_chat", "change_exceptions", "compliance_review", "review_security", "review_migration", "review_iac", "review_second", "review_supply", "review_privacy", "review_patterns", "vuln_triage", "breach_assess", "capacity_check", "status_report", "release_notes", "access_review", "postmortem", "docs_drift", "questionnaire"].sort(),
    );
    expect(Object.keys(PACK_LIMITS)).toHaveLength(94);
  });

  it("builds slack_triage's input around a synthetic task: the batch in context.slack, no plan, no branch, the pack's limits", () => {
    const slack = {
      me: { id: "U1", name: "higor" },
      watches: [{ label: "@platform-team", kind: "usergroup" }],
      rules: "## Notes\n- short\n",
      items: [{ id: "C1:1", channel: "#eng", author: "@marta", isBot: false, text: "hi?", context: [], matched: ["me"], threadReplies: 0 }],
    };
    const input = buildSlackTriageInput(slack);
    const parsed = StageInput.safeParse(input);
    expect(parsed.success, JSON.stringify(parsed.error?.issues)).toBe(true);
    expect(input).toMatchObject({ pack: "slack_triage", stage: "slack_triage", attempt: 1, plan: null, task: { id: "slack-triage", title: "Slack triage", branch: "", repoPath: "", source: null } });
    expect(input.context).toEqual({ projectContext: null, slack });
    expect(input.limits).toEqual({ maxTurns: 3, timeoutMs: 180_000 });
  });

  it("builds jira_intake's input around the issue: the summary as the title, the repo as the (read-only) worktree, the issue in context.jira", () => {
    const jira = {
      key: "PLAT-123",
      url: "https://acme.atlassian.net/browse/PLAT-123",
      summary: "Login page",
      description: "Users sign in.\n\n- bad password errors",
      issueType: "Story",
      priority: "High",
      labels: ["luna"],
      dueAt: "2026-10-31",
      comments: ["Marta: please"],
      repoPath: "/r/a",
    };
    const input = buildJiraIntakeInput(jira);
    const parsed = StageInput.safeParse(input);
    expect(parsed.success, JSON.stringify(parsed.error?.issues)).toBe(true);
    expect(input).toMatchObject({ pack: "jira_intake", stage: "jira_intake", attempt: 1, plan: null, task: { id: "jira-intake", title: "Login page", description: jira.description, criteria: [], repoPath: "/r/a", branch: "", source: null } });
    expect(input.context).toEqual({ projectContext: null, jira });
    expect(input.limits).toEqual({ maxTurns: 8, timeoutMs: 300_000 });
    expect(buildJiraIntakeInput({ ...jira, repoPath: null }).task.repoPath).toBe("");
  });

  it("carries a ship context to pr_reply and the retro, and to no other pack", () => {
    const ship = { kind: "comment" as const, comment: { thread: { id: "T1", path: "a.ts", line: 3, comments: [{ author: "bo", body: "why?", at: "t" }] }, pack: { summary: "s", scenarios: [], howToVerify: "h" }, myReplies: 1 } };
    const reply = buildStageInput({ task, stage: "shipping", pack: "pr_reply", attempt: 1, approvals: [], priorFindings: [], ship });
    expect(reply.context.ship).toEqual(ship);
    expect(StageInput.safeParse(reply).success).toBe(true);
    expect(buildStageInput({ task, stage: "shipping", pack: "ci_watch", attempt: 1, approvals: [], priorFindings: [], ship }).context.ship).toBeUndefined();
  });

  it("carries what the host fetched for ci_watch, and nothing test_design never wrote", () => {
    const ci = {
      pr: { number: 42, url: "https://x/pull/42" },
      checks: [{ name: "machine", state: "FAILURE", url: "https://x/runs/9" }],
      logs: "FAIL src/a.test.ts > boom",
    };
    const input = buildStageInput({ task, stage: "ci_watch", attempt: 1, approvals: [], priorFindings: [], ci });
    expect(input.context).toEqual({ projectContext: null, testCases: [], baseCommit: null, ci, graph: null });
    expect(StageInput.safeParse(input).success).toBe(true);
    expect("tests" in input.context).toBe(false);
  });

  it("gives implementing and verifying the test cases approved at the test check (schema 2)", () => {
    const cases = [
      { title: "rejects a bad password", criterion: "no crash", approach: "run src/a.test.ts, confirm it rejects" },
      { title: "an edge case", criterion: null, approach: "run src/b.test.ts" },
    ];
    const approvals = [
      approval({ kind: "awaiting_test_check", requested: { cases: [...cases, "junk", { title: "older", criterion: null, test: "run c.test.ts" }] } }),
    ];
    const at = (stage: "implementing" | "verifying" | "e2e") =>
      buildStageInput({ task, stage, attempt: 1, approvals, priorFindings: [] });
    expect(at("implementing").schema).toBe(3);
    // A case recorded under schema 2 (`test`) reads as today's `approach`.
    cases.push({ title: "older", criterion: null, approach: "run c.test.ts" });
    expect(at("implementing").context.testCases).toEqual(cases);
    expect(at("verifying").context.testCases).toEqual(cases);
    // e2e drives the approved scenarios, as verifying does.
    expect(at("e2e").context.testCases).toEqual(cases);
    expect(StageInput.safeParse(at("verifying")).success).toBe(true);
  });

  it("hands implementing and verifying the repo's checks from luna.yaml, and no other pack", () => {
    const checks = [{ name: "board tests", run: "cargo test", cwd: "board", paths: ["board/**"] }];
    const build = (stage: Exclude<PackId, "escalation_reason" | "build_tests" | "plan" | "code_map" | "council_security" | "council_second" | "question_council" | "plan_fast" | "test_design_fast" | "risk_score" | "coverage_check" | "plan_check" | "red_check" | "scope_check" | "finding_classify" | "e2e_failure_cause" | "ci_failure_class" | "frame_privacy" | "evidence_format" | "size_estimate" | "split_check" | "decompose" | "event_class" | "comment_intent" | "fix_scope" | "evidence_valid" | "worth_learning" | "intake_dedup" | "ticket_validity" | "ticket_safety" | "ticket_assess" | "ticket_recommend" | "ticket_reply" | "pr_link" | "guard_judge" | "loop_judge" | "loop_redirect" | "fact_propose" | "pr_reply" | "video_script" | "recording" | "video_qa" | "video_fix" | "slack_triage" | "jira_intake" | "triage_signals" | "eval_judge" | "chat_triage" | "conversation_assess" | "conversation_relation" | "conversation_reply" | "foreman" | "design_spec" | "design_parity" | "ui_design" | "a11y_audit" | "ticket_chat" | "change_exceptions" | "compliance_review" | "review_security" | "review_migration" | "review_iac" | "review_second" | "review_supply" | "review_privacy" | "review_patterns" | "finding_confirm" | "thread_settle" | "rereview_worth" | "pr_risk" | "criteria_met" | "description_met" | "already_raised" | "gate_resolve" | "vuln_triage" | "breach_assess" | "capacity_check" | "status_report" | "release_notes" | "access_review" | "postmortem" | "docs_drift" | "questionnaire">) => buildStageInput({ task, stage, attempt: 1, approvals: [], priorFindings: [], checks });
    expect(build("implementing").context.checks).toEqual(checks);
    expect(build("verifying").context.checks).toEqual(checks);
    expect(build("test_design").context.checks).toEqual(checks);
    expect(build("triage").context.checks).toBeUndefined();
    expect(StageInput.safeParse(build("implementing")).success).toBe(true);
  });

  it("hands the video packs the approved scenarios and their VideoContext, and recording the QA targets", () => {
    const cases = [{ title: "A coupon counts once", criterion: "c1", approach: "apply twice" }];
    const approvals = [approval({ kind: "awaiting_test_check", requested: { cases } })];
    const qaTargets = [{ name: "local", baseUrl: "http://127.0.0.1:3000", credential: null }];
    const video = { scenarios: cases, record: null, pack: { summary: "s", howToVerify: "h", risk: "low" as const }, steps: [], chapters: [], target: qaTargets[0]!, narration: null, timeline: null, report: null, transcript: null, sheets: [], fixCards: [] };
    for (const pack of ["video_script", "video_fix", "recording", "video_qa"] as const) {
      const input = buildStageInput({ task, stage: "evidence", pack, attempt: 1, approvals, priorFindings: [], qaTargets, video });
      expect(StageInput.safeParse(input).success, pack).toBe(true);
      expect(input.context.video).toEqual(video);
      expect(input.context.testCases).toEqual(pack === "video_qa" ? [] : cases);
      expect(input.context.qaTargets).toEqual(pack === "recording" ? qaTargets : undefined);
    }
    expect(buildStageInput({ task, stage: "e2e", attempt: 1, approvals, priorFindings: [], video }).context.video).toBeUndefined();
  });

  it("holds the cases out of implementing's input when the repo's policy says so; verifying still sees them", () => {
    const cases = [{ title: "rejects a bad password", criterion: null, approach: "run a.test.ts" }];
    const approvals = [approval({ kind: "awaiting_test_check", requested: { cases } })];
    const at = (stage: "implementing" | "verifying") =>
      buildStageInput({ task, stage, attempt: 1, approvals, priorFindings: [], holdoutCases: true });
    expect(at("implementing").context.testCases).toEqual([]);
    expect(at("verifying").context.testCases).toEqual(cases);
  });
});

describe("buildContextPackInput: every context a pack is given reaches its input", () => {
  it("puts the context under its key for every on-demand pack, so no pack runs blind", async () => {
    const { CONTEXT_OF } = await import("@domain/agents/context-packs.ts");
    const { buildContextPackInput } = await import("../stage-input.ts");
    for (const [pack, { key }] of Object.entries(CONTEXT_OF)) {
      if (key === "slack" || key === "jira") continue; // these two have their own builders, tested above
      const marker = { marker: `ctx-${pack}`, title: "t", key: "K-1", description: "d", brief: "b", origin: { title: "o" }, incident: { title: "i" }, pr: { title: "p" }, thread: [], channel: { id: "C1", kind: "channel" }, repo: { name: "luna", path: "/p" } };
      const input = buildContextPackInput(pack as never, { [key]: marker } as never);
      expect((input.context as Record<string, unknown>)[key], `${pack}: context.${key}`).toEqual(marker);
    }
  });

  it("names the ticket or the thread in the synthetic task's title", async () => {
    const { buildContextPackInput } = await import("../stage-input.ts");
    expect(buildContextPackInput("ticket_validity" as never, { ticket: { key: "PAY-12", title: "Refund twice" } } as never).task.title).toBe("PAY-12: Refund twice");
    expect(buildContextPackInput("conversation_assess" as never, { conversation: { channel: { id: "C1" } } } as never).task.title).toBe("Conversation");
  });
});

describe("browserCases", () => {
  it("keeps the e2e scenarios of a plan with layers, and every case of a plan without them", () => {
    const layered = [{ title: "a", criterion: null, approach: "x", layer: "e2e" }, { title: "b", criterion: null, approach: "y", layer: "unit" }] as never[];
    expect(browserCases(layered).map((c: { title: string }) => c.title)).toEqual(["a"]);
    const v1 = [{ title: "a", criterion: null, approach: "x" }, { title: "b", criterion: null, approach: "y" }] as never[];
    expect(browserCases(v1)).toHaveLength(2);
  });
});

describe("Verify and the browser scenarios", () => {
  it("leaves the browser scenarios to the e2e stage and says how many there are", () => {
    const cases = [{ title: "renders", criterion: null, approach: "x", layer: "e2e" }, { title: "splits sentences", criterion: null, approach: "y", layer: "unit" }];
    const gate = { id: "g", kind: "awaiting_approval", decision: "approved", reason: null, requested: { brief: "b", criteria: ["c1"], assumptions: [], slices: [], cases }, response: null, createdAt: new Date(), decidedAt: new Date() } as never;
    const verify = buildStageInput({ task: { id: "t", title: "t", description: "", criteria: [], repoPath: "/r", branch: "b", source: null } as never, stage: "verifying", attempt: 1, approvals: [gate], priorFindings: [] });
    expect(verify.context.testCases?.map((c: { title: string }) => c.title)).toEqual(["splits sentences"]);
    expect(verify.context.browserScenarios).toBe(1);
    expect(withoutBrowserCases(cases as never[])).toHaveLength(1);
  });
});

describe("buildStageInput's compliance review", () => {
  const compliance = { repo: "acme/api", regimes: ["soc2" as const], controls: [{ path: "Compliance/Controls/ACC-01.md", text: "Review access." }] };
  const review = { pr: { repo: "acme/api", number: 7, url: "https://github.com/acme/api/pull/7", title: "t", body: null, author: "marta", baseRef: "main", headRef: "feat" }, diff: "diff --git a/a b/a", files: [], existingComments: [] };
  const build = (pack: "compliance_review" | "reviewing", extra: object) => buildStageInput({ task, stage: "reviewing", pack, attempt: 1, approvals: [], priorFindings: [], ...extra });

  it("hands compliance_review the PR the host fetched and the regimes and controls, and no other pack the controls", () => {
    const input = build("compliance_review", { review, compliance });
    expect(StageInput.parse(input)).toEqual(input);
    expect(input.context).toMatchObject({ review, compliance });
    expect(input.limits).toEqual({ maxTurns: PACK_LIMITS.compliance_review.maxTurns, timeoutMs: PACK_LIMITS.compliance_review.timeoutMs });
    expect(build("reviewing", { review, compliance }).context.compliance).toBeUndefined();
    expect(build("compliance_review", {}).context.compliance).toBeUndefined();
  });
});

describe("buildStageInput's docs drift", () => {
  const docsDrift = { repo: "acme/api", changedFiles: ["src/config.ts"], docFiles: ["docs/configuration.md"] };
  const build = (pack: "docs_drift" | "verifying", extra: object) => buildStageInput({ task, stage: "verifying", pack, attempt: 1, approvals: [], priorFindings: [], ...extra });

  it("hands docs_drift the repo, the change's files and the doc files, and no other pack", () => {
    const input = build("docs_drift", { docsDrift });
    expect(StageInput.parse(input)).toEqual(input);
    expect(input.context).toMatchObject({ docsDrift });
    expect(input.limits).toEqual({ maxTurns: PACK_LIMITS.docs_drift.maxTurns, timeoutMs: PACK_LIMITS.docs_drift.timeoutMs });
    expect(build("verifying", { docsDrift }).context.docsDrift).toBeUndefined();
    expect(build("docs_drift", {}).context.docsDrift).toBeUndefined();
  });
});

describe("buildStageInput's economy", () => {
  const economy = { guard: { mode: "record" as const, judge: true, envelope: null, judgeConfidence: 0.8, redirects: 1, backstopMult: 1.5 } };
  const build = (extra: object) => buildStageInput({ task, stage: "implementing", attempt: 1, approvals: [], priorFindings: [], ...extra });

  it("hands fact candidates to the retro only", () => {
    const factCandidates = [{ id: "a1b2c3d4e5f6", text: "Run `make gen` first." }];
    expect(buildStageInput({ task, stage: "reviewing_memory", attempt: 1, approvals: [], priorFindings: [], factCandidates }).context.factCandidates).toEqual(factCandidates);
    expect(build({ factCandidates }).context.factCandidates).toBeUndefined();
    expect(buildStageInput({ task, stage: "reviewing_memory", attempt: 1, approvals: [], priorFindings: [] }).context.factCandidates).toBeUndefined();
  });

  it("carries what the economy gave", () => {
    expect(build({ economy }).context.economy).toEqual(economy);
  });

  it("has no economy key without one", () => {
    expect("economy" in build({}).context).toBe(false);
    expect("economy" in build({ economy: undefined }).context).toBe(false);
  });
});

describe("buildStageInput's design spec", () => {
  const design = { refs: [{ fileKey: "AbCdEf0123456789", nodeIds: ["1:2"], page: null, from: "issue" as const }] };
  const build = (pack: "design_spec" | "plan", extra: object) => buildStageInput({ task, stage: "test_design", pack, attempt: 1, approvals: [], priorFindings: [], ...extra });

  it("hands design_spec the card's design reference as context.design, and no other pack", () => {
    const input = build("design_spec", { design });
    expect(StageInput.parse(input)).toEqual(input);
    expect(input.context.design).toEqual(design);
    expect(build("plan", { design }).context.design).toBeUndefined();
    expect(build("design_spec", {}).context.design).toBeUndefined();
  });

  it("keeps the spec in the planner's context and only the frames in the test designer's", () => {
    const spec = { frames: [], tokens: { color: [], type: [], spacing: [], radius: [] }, components: [], a11yNotes: [], missing: [], confidence: 0.5 };
    const frames = [{ id: "1:2", name: "Checkout", viewport: "1440x900", states: ["default"] }];
    const plan = { record: null, brief: "", criteria: ["c1"], assumptions: [], slices: [], designSpec: spec, frames };
    expect(buildStageInput({ task, stage: "test_design", pack: "plan", attempt: 1, approvals: [], priorFindings: [], plan }).context.plan).toMatchObject({ designSpec: spec });
    const designer = buildStageInput({ task, stage: "test_design", pack: "test_design", attempt: 1, approvals: [], priorFindings: [], plan });
    expect(designer.context.plan).toMatchObject({ frames });
    expect(designer.context.plan).not.toHaveProperty("designSpec");
  });
});

describe("buildStageInput's accessibility audit", () => {
  const cases = [{ title: "pay", criterion: null, approach: "x", layer: "e2e" }, { title: "unit", criterion: null, approach: "y", layer: "unit" }];
  const approvals = [approval({ kind: "awaiting_test_check", requested: { cases } })];
  const targets = [{ name: "app", baseUrl: "http://luna-app:4000", credential: null }];
  const build = (pack: "a11y_audit" | "e2e" | "verifying", extra: object = {}) => buildStageInput({ task, stage: "e2e", pack, attempt: 1, approvals, priorFindings: [], qaTargets: targets, ...extra });

  it("gives a11y_audit the browser scenarios, the one target and the WCAG level", () => {
    const input = build("a11y_audit", { a11yLevel: "AAA" });
    expect(StageInput.parse(input)).toEqual(input);
    expect(input.pack).toBe("a11y_audit");
    expect(input.context.testCases!.map((c) => (c as { title: string }).title)).toEqual(["pay"]);
    expect(input.context.qaTargets).toEqual(targets);
    expect(input.context.a11y).toEqual({ level: "AAA" });
  });

  it("defaults the level to AA, and gives no other pack an a11y context", () => {
    expect(build("a11y_audit").context.a11y).toEqual({ level: "AA" });
    expect(build("e2e", { a11yLevel: "AAA" }).context.a11y).toBeUndefined();
    expect(build("verifying", { a11yLevel: "AAA" }).context.a11y).toBeUndefined();
    expect(build("verifying").context.qaTargets).toBeUndefined();
  });
});

describe("designSpecOf and the e2e capture plan", () => {
  const spec = { frames: [{ id: "1:2", name: "Checkout", viewport: { width: 1440, height: 900 }, states: [] }], tokens: { color: [], type: [], spacing: [], radius: [] }, components: [], a11yNotes: [], missing: [], confidence: 0.8 };
  const approved = (requested: Record<string, unknown>) => approval({ kind: "awaiting_approval", decision: "approved", requested });
  it("reads the approved spec off the plan gate, and nothing when there is none, it is malformed, or the gate is not approved", () => {
    expect(designSpecOf([approved({ design: { ref: null, spec } })])).toEqual(spec);
    expect(designSpecOf([])).toBeNull();
    expect(designSpecOf([approved({ design: { ref: null, spec: null, note: "planned without a design spec: x" } })])).toBeNull();
    expect(designSpecOf([approved({ design: { ref: null, spec: { frames: "no" } } })])).toBeNull();
    expect(designSpecOf([approval({ kind: "awaiting_approval", decision: "rejected", requested: { design: { ref: null, spec } } })])).toBeNull();
  });
  it("hands the capture plan to the e2e pack only", () => {
    const parityPlan = { targets: [], uncited: ["1:2"], notes: [] };
    const base = { task, attempt: 1, approvals: [], priorFindings: [] as never[], parityPlan };
    expect(buildStageInput({ ...base, stage: "e2e", pack: "e2e" }).context.parityPlan).toEqual(parityPlan);
    expect(buildStageInput({ ...base, stage: "e2e", pack: "a11y_audit" }).context.parityPlan).toBeUndefined();
  });
  it("hands the captures, the plan and the spec to the design_parity pack only", () => {
    const parity = { plan: { targets: [], uncited: [], notes: [] }, captures: [], spec: null };
    const base = { task, attempt: 1, approvals: [], priorFindings: [] as never[], parity };
    expect(buildStageInput({ ...base, stage: "e2e", pack: "design_parity" }).context.parity).toEqual(parity);
    expect(buildStageInput({ ...base, stage: "e2e", pack: "e2e" }).context.parity).toBeUndefined();
  });
});

describe("limitsFor: a card's size grows its stages' turns and time", () => {
  const slice = (est_loc: number) => ({ title: "s", est_loc, touchpoints: ["a.ts"], acceptance: ["ok"] });
  const sized = (size: Record<string, unknown>) => [approval({ kind: "awaiting_approval", requested: { size } })];

  it("leaves a small card at the pack's default", () => {
    expect(limitsFor({ pack: "build_tests", slices: [slice(500)], approvals: [] })).toEqual({ maxTurns: 40, timeoutMs: 15 * 60_000, by: "default" });
  });
  it("doubles from the plan's own lines above 2,000 and triples above 8,000", () => {
    expect(limitsFor({ pack: "verifying", slices: [slice(1500), slice(1500)], approvals: [] })).toEqual({ maxTurns: 120, timeoutMs: 40 * 60_000, by: "size×2" });
    expect(limitsFor({ pack: "e2e", slices: [slice(9000)], approvals: [] })).toEqual({ maxTurns: 180, timeoutMs: 60 * 60_000, by: "size×3" });
  });
  it("takes the larger of the size factor and implementing's slice count, not their product", () => {
    expect(limitsFor({ pack: "implementing", slices: [slice(3000)], approvals: [] })).toMatchObject({ maxTurns: 160, by: "size×2" });
    expect(limitsFor({ pack: "implementing", slices: [slice(10), slice(10), slice(10)], approvals: [] })).toMatchObject({ maxTurns: 240, by: "default" });
  });
  it("reads the card's size record when there are no slices: a sure estimate counts, an unsure one does not", () => {
    expect(limitsFor({ pack: "test_design", approvals: sized({ estLoc: 5000, planned: null, sure: true }) })).toMatchObject({ maxTurns: 80, by: "size×2" });
    expect(limitsFor({ pack: "test_design", approvals: sized({ estLoc: 5000, planned: null, sure: false }) })).toMatchObject({ maxTurns: 40, by: "default" });
    expect(sizeLinesOf(undefined, sized({ estLoc: 100, planned: 9000, sure: false }))).toBe(9000);
    expect(sizeLinesOf(undefined, [])).toBeNull();
  });
  it("never scales the fast lane, triage or the review packs", () => {
    expect(limitsFor({ pack: "plan_fast", slices: [slice(9000)], approvals: [] })).toMatchObject({ maxTurns: 15, by: "default" });
    expect(limitsFor({ pack: "triage", slices: [slice(9000)], approvals: [] })).toMatchObject({ maxTurns: 30, by: "default" });
  });
  it("gives a fix round that answers a whole review more turns and time, by how many requests it answers", () => {
    expect(limitsFor({ pack: "addressing", approvals: [] })).toMatchObject({ maxTurns: 60, timeoutMs: 25 * 60_000, by: "default" });
    expect(limitsFor({ pack: "addressing", approvals: [], requests: 3 })).toMatchObject({ maxTurns: 60, by: "default" });
    expect(limitsFor({ pack: "addressing", approvals: [], requests: 4 })).toEqual({ maxTurns: 120, timeoutMs: 50 * 60_000, by: "requests×2" });
    expect(limitsFor({ pack: "addressing", approvals: [], requests: 16 })).toEqual({ maxTurns: 360, timeoutMs: 150 * 60_000, by: "requests×6" });
    // A cap, and only the pack that answers requests: nothing else reads the count.
    expect(limitsFor({ pack: "addressing", approvals: [], requests: 200 })).toMatchObject({ maxTurns: 360, by: "requests×6" });
    expect(limitsFor({ pack: "triage", approvals: [], requests: 16 })).toMatchObject({ maxTurns: 30, by: "default" });
    // A re-plan that carries a whole review: the planner and the test designer get the same steps.
    expect(limitsFor({ pack: "plan", approvals: [], requests: 17 })).toEqual({ maxTurns: 360, timeoutMs: 120 * 60_000, by: "requests×6" });
    expect(limitsFor({ pack: "test_design", approvals: [], requests: 4 })).toMatchObject({ by: "requests×2" });
    expect(limitsFor({ pack: "plan", approvals: [] })).toMatchObject({ maxTurns: 60, by: "default" });
    expect(limitsFor({ pack: "addressing", approvals: [], requests: 16, repo: { addressing: { maxTurns: 80 } } })).toMatchObject({ maxTurns: 80, by: "luna.yaml" });
  });
  it("lets the repo's limits win over the scaling, per field", () => {
    expect(limitsFor({ pack: "implementing", slices: [slice(9000)], approvals: [], repo: { implementing: { maxTurns: 100, minutes: 90 } } })).toEqual({ maxTurns: 100, timeoutMs: 90 * 60_000, by: "luna.yaml" });
    expect(limitsFor({ pack: "plan", approvals: [], repo: { plan: { minutes: 5 } } })).toEqual({ maxTurns: 60, timeoutMs: 5 * 60_000, by: "luna.yaml" });
  });
  it("reaches the stage input", () => {
    const input = buildStageInput({ task, stage: "implementing", attempt: 1, approvals: [], priorFindings: [], plan: { record: null, brief: "b", criteria: [], assumptions: [], slices: [slice(5000)] } as never, limitsConfig: { implementing: { maxTurns: 7 } } });
    expect(input.limits.maxTurns).toBe(7);
    const scaled = buildStageInput({ task, stage: "implementing", attempt: 1, approvals: [], priorFindings: [], plan: { record: null, brief: "b", criteria: [], assumptions: [], slices: [slice(5000)] } as never });
    expect(scaled.limits).toEqual({ maxTurns: 160, timeoutMs: 60 * 60_000 });
  });
});

describe("the ticket's comments and the project's labels", () => {
  const comment = (n: number) => ({ author: { kind: "person" as const, name: "Ana" }, body: `[untrusted: x] note ${n}`, at: `2026-12-01T00:0${n}:00.000Z` });
  const hints = { comments: [comment(1), comment(3)], labels: [{ id: "l1", name: "Backend" }], set: { estimateMinutes: false, labels: false } };
  const context = (stage: "triage" | "test_design" | "implementing", pack?: PackId, over: object = { hints }) => StageInput.parse(buildStageInput({ task: { ...task, ...over } as unknown as TaskRow, stage, ...(pack ? { pack } : {}), attempt: 1, approvals: [], priorFindings: [] })).context;

  it("hands the comments to triage and the planners only, as fed", () => {
    for (const ctx of [context("triage"), context("test_design", "plan"), context("test_design", "plan_fast")]) {
      expect(ctx.comments?.map((c) => c.at)).toEqual(["2026-12-01T00:01:00.000Z", "2026-12-01T00:03:00.000Z"]);
      expect(ctx.comments![0]!.body).toContain("untrusted");
    }
    for (const ctx of [context("implementing"), context("test_design"), context("implementing", "build_tests"), context("implementing", "verifying")]) expect(ctx.comments).toBeUndefined();
  });
  it("hands the project's labels to triage alone, and nothing for a ticket without hints", () => {
    expect(context("triage").labels).toEqual([{ id: "l1", name: "Backend" }]);
    expect(context("test_design", "plan").labels).toBeUndefined();
    const bare = context("triage", undefined, {});
    expect([bare.comments, bare.labels]).toEqual([undefined, undefined]);
  });
});

describe("the commands the machine granted for one run", () => {
  it("reach implementing as context, only the grantable ones", () => {
    const input = buildStageInput({ task, stage: "implementing", attempt: 2, approvals: [], priorFindings: [], grantedCommands: ["bash", "git push", "docker"] });
    expect(input.context.grantedCommands).toEqual(["bash"]);
    expect(StageInput.parse(input).context.grantedCommands).toEqual(["bash"]);
  });

  it("are absent when nothing was granted, and for any other stage", () => {
    expect(buildStageInput({ task, stage: "implementing", attempt: 1, approvals: [], priorFindings: [] }).context).not.toHaveProperty("grantedCommands");
    expect(buildStageInput({ task, stage: "verifying", attempt: 1, approvals: [], priorFindings: [], grantedCommands: ["bash"] }).context).not.toHaveProperty("grantedCommands");
  });
});
