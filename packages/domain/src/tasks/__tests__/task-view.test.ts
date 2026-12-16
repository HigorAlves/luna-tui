import type { TaskReports } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { type CardInput, cardFactsOf, criteriaStatusOf, enginesViewOf, planViewOf, questionsViewOf, testsViewOf } from "../task-view.ts";
import type { ApprovalRow, StageRunRow } from "../task.ts";

const at = (minute: number) => new Date(Date.UTC(2026, 11, 1, 9, minute));
const gate = (kind: ApprovalRow["kind"], requested: Record<string, unknown>, over: Partial<ApprovalRow> = {}): ApprovalRow => ({ id: `g-${kind}-${Math.random()}`, taskId: "t", kind, requested, decision: null, reason: null, response: null, createdAt: at(0), decidedAt: null, ...over });
const run = (stage: StageRunRow["stage"], over: Partial<StageRunRow> = {}): StageRunRow =>
  ({ id: `r-${Math.random()}`, taskId: "t", stage, attempt: 1, status: "passed", outcome: "pass", costUsd: null, turns: null, cases: null, engine: null, modelId: null, effort: null, startedAt: at(0), endedAt: at(5), ...over }) as StageRunRow;

const planRequested = {
  brief: "Harden the hook state",
  criteria: ["A Stop with background tasks shows as waiting", "SessionEnd releases the hook"],
  assumptions: ["the hook server restarts cleanly"],
  slices: [{ title: "Old title", est_loc: 40, touchpoints: ["a.swift"], acceptance: ["compiles"] }],
  plan: { goal: "g", steps: [{ title: "t", description: "Teach HookServer about Stop", est_loc: 60, touchpoints: ["HookServer.swift"], acceptance: ["x"], files: ["HookServer.swift"], done_when: ["Stop is waiting"] }], version: 2 },
  rollback: "revert the commit",
  risk: { level: "medium", scores: { blast_radius: 2, reversibility: 1.5 }, product: 3 },
  lane: "plan",
  flagged: ["triage.council"],
  approvers: ["ana"],
  council: { passed: true, rounds: 1, transcript: [] },
  cases: [
    { title: "Stop waits", criterion: "A Stop with background tasks shows as waiting", approach: "x", id: "S1", type: "happy", layer: "unit" },
    { title: "SessionEnd releases", criterion: "SessionEnd releases the hook", approach: "y", id: "S2", type: "edge", layer: "integration" },
    { title: "Orphan case", criterion: null, approach: "z" },
  ],
};

describe("a task's plan", () => {
  it("is null with no plan gate, and ignores the gates that carry an outcome instead", () => {
    expect(planViewOf([])).toBeNull();
    expect(planViewOf([gate("awaiting_approval", { outcome: "conversation", reply: "hi" })])).toBeNull();
  });

  it("reads the latest plan gate: brief, steps, risk, lane, version, flags, approvers, council and state", () => {
    const view = planViewOf([gate("awaiting_approval", { brief: "first try" }, { decision: "sent_back", decidedAt: at(3) }), gate("awaiting_approval", planRequested, { decision: "approved", decidedAt: at(9) })]);
    expect(view).toEqual({
      brief: "Harden the hook state",
      assumptions: ["the hook server restarts cleanly"],
      steps: [{ description: "Teach HookServer about Stop", files: ["HookServer.swift"], done_when: ["Stop is waiting"], est_loc: 60 }],
      rollback: "revert the commit",
      risk: { level: "medium", scores: { blast_radius: 2, reversibility: 1.5, } },
      lane: "plan",
      version: 2,
      flags: ["triage.council"],
      approvers: ["ana"],
      council: { passed: true, rounds: 1 },
      state: "approved",
      commentsSeen: 0,
      commentsSince: 0,
    });
  });

  it("counts the people's comments the plan was written with and the ones since, information only", () => {
    const comment = (minute: number, author = "person") => ({ author, at: at(minute).toISOString() });
    const gates = [gate("awaiting_approval", planRequested, { createdAt: at(10) })];
    const view = planViewOf(gates, [comment(1), comment(2, "machine"), comment(3), comment(11), comment(12), comment(13, "session")] as never);
    expect([view?.commentsSeen, view?.commentsSince]).toEqual([2, 2]);
    expect(planViewOf(gates, Array.from({ length: 20 }, (_, i) => comment(i % 9)) as never)).toMatchObject({ commentsSeen: 12, commentsSince: 0 });
  });

  it("reads the slices of a gate from before the plan document, and calls an open gate waiting and a sent back one sent_back", () => {
    const { plan: _plan, ...old } = planRequested;
    expect(planViewOf([gate("awaiting_approval", old)])).toMatchObject({ steps: [{ description: "Old title", files: ["a.swift"], done_when: ["compiles"], est_loc: 40 }], version: 1, state: "waiting" });
    expect(planViewOf([gate("awaiting_approval", old, { decision: "sent_back" })])?.state).toBe("sent_back");
  });
});

describe("a task's tests", () => {
  const verifying = run("verifying", { cases: [{ title: "Stop waits", ok: true }, { title: "SessionEnd releases", ok: false }] });
  const approvals = [gate("awaiting_approval", planRequested, { decision: "approved" })];

  it("match the approved cases with the latest verifying verdicts by title, and leave the rest pending", () => {
    const tests = testsViewOf(approvals, [run("verifying", { cases: [{ title: "Stop waits", ok: false }] }), verifying], null);
    expect(tests.cases.map((c) => [c.id, c.verdict, c.ranIn])).toEqual([["S1", "pass", "Verify"], ["S2", "fail", "Verify"], ["S3", "pending", null]]);
    expect(tests.cases[1]).toMatchObject({ title: "SessionEnd releases", criterion: "SessionEnd releases the hook", type: "edge", layer: "integration", artifacts: [] });
    expect(tests.cases[2]).toMatchObject({ criterion: null, type: "happy", layer: null });
    expect(tests.totals).toEqual({ passed: 1, failed: 1, pending: 1 });
    expect(tests.coverage).toBeNull();
    expect(tests.mutation).toBeNull();
  });

  it("are pending once a newer build has started: the verdicts were given to code that has changed since", () => {
    for (const since of [[run("implementing", { status: "running" })], [run("implementing"), run("verifying", { status: "running", cases: null })]]) {
      const tests = testsViewOf(approvals, [verifying, ...since], null);
      expect(tests.cases.map((c) => [c.verdict, c.ranIn])).toEqual([["pending", null], ["pending", null], ["pending", null]]);
      expect(tests.totals).toEqual({ passed: 0, failed: 0, pending: 3 });
    }
  });

  it("are the verdicts of a Verify run that came after the newest build", () => {
    const tests = testsViewOf(approvals, [run("implementing"), run("verifying", { cases: [{ title: "Stop waits", ok: false }] }), run("implementing"), verifying], null);
    expect(tests.totals).toEqual({ passed: 1, failed: 1, pending: 1 });
  });

  it("carry the coverage, the mutation score and each case's artifacts from the Verify report", () => {
    const reports = {
      build: null,
      verify: {
        coverageDelta: { files: [{ path: "HookServer.swift", added: 10, covered: 8, uncovered: [3, 4] }], total: { added: 10, covered: 8 }, report: "lcov.info" },
        mutation: { score: 0.7, min: 0.6 },
        e2e: { verdict: "pass", scenarios: [], artifacts: [], rows: [{ scenario: "S1", title: "Stop waits", result: "pass", seen: "x", artifacts: ["stop.png"] }] },
      },
    } as unknown as TaskReports;
    const tests = testsViewOf(approvals, [verifying], reports);
    expect(tests.coverage).toEqual({ added: 10, covered: 8, files: [{ path: "HookServer.swift", added: 10, covered: 8 }] });
    expect(tests.mutation).toEqual({ score: 0.7, min: 0.6 });
    expect(tests.cases[0]!.artifacts).toEqual(["stop.png"]);
  });

  it("are empty, not null, for a task with no cases", () => {
    expect(testsViewOf([], [], null)).toEqual({ cases: [], totals: { passed: 0, failed: 0, pending: 0 }, coverage: null, mutation: null });
  });
});

describe("a task's criteria", () => {
  it("list the plan's first, then the ticket's own that the plan dropped, with their cases and where they passed", () => {
    const approvals = [gate("awaiting_approval", planRequested)];
    const tests = testsViewOf(approvals, [run("verifying", { cases: [{ title: "Stop waits", ok: true }, { title: "SessionEnd releases", ok: false }] })], null);
    expect(criteriaStatusOf({ criteria: ["SessionEnd releases the hook", "Docs mention it"] }, approvals, tests)).toEqual([
      { text: "A Stop with background tasks shows as waiting", planned: true, cases: 1, verdict: "pass", passedIn: "Verify" },
      { text: "SessionEnd releases the hook", planned: true, cases: 1, verdict: "fail", passedIn: null },
      { text: "Docs mention it", planned: false, cases: 0, verdict: "pending", passedIn: null },
    ]);
  });

  it("are the ticket's own, none of them planned, while there is no plan", () => {
    expect(criteriaStatusOf({ criteria: ["a"] }, [], testsViewOf([], [], null))).toEqual([{ text: "a", planned: false, cases: 0, verdict: "pending", passedIn: null }]);
  });
});

describe("a task's questions", () => {
  it("come from the awaiting_answers gates with the answers sent back, open while the gate is", () => {
    const answered = gate("awaiting_answers", { questions: [{ question: "Should a Stop count as Finished?", recommended: "no" }] }, { decision: "answered", response: { answers: { "Should a Stop count as Finished?": "No, show it as waiting" } }, createdAt: at(1), decidedAt: at(80) });
    const open = gate("awaiting_answers", { questions: [{ question: "Which hook?", recommended: null, options: ["Stop", "SessionEnd"] }] }, { createdAt: at(90) });
    const [first, second] = questionsViewOf([answered, open], null);
    expect(first).toMatchObject({ text: "Should a Stop count as Finished?", answer: "No, show it as waiting", answeredBy: "you", at: at(1).toISOString(), open: false });
    expect(second).toMatchObject({ text: "Which hook?", options: ["Stop", "SessionEnd"], answer: null, answeredBy: null, open: true });
    expect(first!.id).not.toBe(second!.id);
  });

  it("add what the triage record kept, the council's answers named, without repeating a question the gate asked", () => {
    const record = { at: at(2).toISOString(), qa: [{ question: "Is Windows in scope?", answer: "No", by: "council" as const }, { question: "Which hook?", answer: "SessionEnd" }] };
    const open = gate("awaiting_answers", { questions: [{ question: "Which hook?", recommended: null }] });
    const questions = questionsViewOf([open], record);
    expect(questions).toHaveLength(2);
    expect(questions.find((q) => q.text === "Is Windows in scope?")).toMatchObject({ answer: "No", answeredBy: "council", open: false });
    expect(questions.find((q) => q.text === "Which hook?")).toMatchObject({ answer: "SessionEnd", answeredBy: "you", open: true });
  });
});

describe("a task's engines", () => {
  it("name, per pack that ran or was set, the choice, the default, what it ran on and what the runs added up to", () => {
    const runs = [
      run("triage", { engine: "claude:haiku", modelId: "m1", effort: "low", costUsd: "0.10", turns: 3 }),
      run("implementing", { engine: "claude:opus", modelId: "m2", effort: "high", costUsd: "1.25", turns: 10 }),
      run("implementing", { engine: "claude:opus", modelId: "m2", effort: "high", costUsd: "0.25", turns: 5 }),
    ];
    const rows = enginesViewOf(runs, { implementing: "claude:sonnet" }, { triage: "claude:haiku" });
    const build = rows.find((row) => row.pack === "implementing")!;
    expect(build).toMatchObject({ stage: "Build", chosen: "claude:sonnet", ranOn: "claude:opus", modelId: "m2", effort: "high", runs: 2, costUsd: 1.5, turns: 15 });
    expect(rows.find((row) => row.pack === "triage")).toMatchObject({ stage: "Triage", chosen: null, default: "claude:haiku", runs: 1 });
  });

  it("show a pack the task only has an override for, with no runs", () => {
    expect(enginesViewOf([], { verifying: "claude:opus" }, {})).toMatchObject([{ pack: "verifying", stage: "Verify", chosen: "claude:opus", ranOn: null, modelId: null, effort: null, runs: 0, costUsd: 0, turns: 0 }]);
  });
});

describe("a card's Build phase", () => {
  const gate = { id: "g", kind: "awaiting_approval" as const, createdAt: at(0), requested: { brief: "b", plan: { steps: [{ description: "Parse" }, { description: "Render" }] } } };
  const card = (building: boolean): CardInput => ({ taskId: "t", criteria: [], approvals: [gate], verdicts: null, built: true, slices: [{ kind: "stage.slice.committed", slice: "1", title: "Parse", at: at(1) }], pack: null, checks: null, rated: new Set(), activity: null, running: null, building, shipping: false, shipWait: null });

  it("counts the steps while the card is in Build", () => {
    expect(cardFactsOf(card(true)).buildPhase).toEqual({ n: 1, of: 2, name: "Parse" });
  });

  it("is null once the card left Build: a count from a plan approved again after the build reads as work left undone", () => {
    expect(cardFactsOf(card(false)).buildPhase).toBeNull();
  });
});

describe("what a card's Ship watch waits for", () => {
  const card = (over: Partial<CardInput>): CardInput => ({ taskId: "t", criteria: [], approvals: [], verdicts: null, built: false, slices: [], pack: null, checks: null, rated: new Set(), activity: null, running: null, building: false, shipping: true, shipWait: null, ...over });

  it("is the watch's newest word since it started: ready for a person to merge, or what it waits for", () => {
    expect(cardFactsOf(card({ running: at(1), shipWait: { ready: true, why: "ready; auto-merge is off, so a person merges it", at: at(2) } })).shipWait).toEqual({ ready: true, why: "ready; auto-merge is off, so a person merges it", at: at(2).toISOString() });
    expect(cardFactsOf(card({ running: at(1), shipWait: { ready: false, why: "CI is pending", at: at(2) } })).shipWait).toMatchObject({ ready: false, why: "CI is pending" });
  });

  it("is null for a word an earlier watch said, outside Ship, or with no watch running", () => {
    expect(cardFactsOf(card({ running: at(5), shipWait: { ready: true, why: "r", at: at(2) } })).shipWait).toBeNull();
    expect(cardFactsOf(card({ running: at(1), shipping: false, shipWait: { ready: true, why: "r", at: at(2) } })).shipWait).toBeNull();
    expect(cardFactsOf(card({ running: null, shipWait: { ready: true, why: "r", at: at(2) } })).shipWait).toBeNull();
  });
});

describe("when a card's running stage started", () => {
  const card = (running: Date | null): CardInput => ({ taskId: "t", criteria: [], approvals: [], verdicts: null, built: false, slices: [], pack: null, checks: null, rated: new Set(), activity: null, running, building: false, shipping: false, shipWait: null });

  it("is the running stage run's start, and null when no stage runs", () => {
    expect(cardFactsOf(card(at(3))).runningSince).toBe(at(3).toISOString());
    expect(cardFactsOf(card(null)).runningSince).toBeNull();
  });
});

describe("a card's activity", () => {
  const card = (over: Partial<CardInput>): CardInput => ({ taskId: "t", criteria: [], approvals: [], verdicts: null, built: false, slices: [], pack: null, checks: null, rated: new Set(), activity: null, running: null, building: false, shipping: false, shipWait: null, ...over });

  it("is the newest line the running stage said since it started", () => {
    expect(cardFactsOf(card({ running: at(1), activity: { label: "Merging main: lint on the merged tree (1 of 3)", at: at(4) } })).activity).toEqual({ label: "Merging main: lint on the merged tree (1 of 3)", at: at(4).toISOString() });
  });

  it("is null when the line is older than the running stage's start: an earlier run said it", () => {
    expect(cardFactsOf(card({ running: at(5), activity: { label: "Rebasing onto main", at: at(4) } })).activity).toBeNull();
  });

  it("is null when no stage runs, whatever the last line said", () => {
    expect(cardFactsOf(card({ running: null, activity: { label: "Rebasing onto main", at: at(4) } })).activity).toBeNull();
  });

  it("is null when the newest line cleared it", () => {
    expect(cardFactsOf(card({ running: at(1), activity: { label: null, at: at(4) } })).activity).toBeNull();
    expect(cardFactsOf(card({ running: at(1), activity: null })).activity).toBeNull();
  });
});
