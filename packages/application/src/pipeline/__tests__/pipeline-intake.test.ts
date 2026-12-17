import { TestPipeline } from "@hardness/testing/pipeline";
import { existsSync, mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { PREVIEW_ON, previewOn } from "@hardness/testing/policies";

import { type TaskState, TriageRecord } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { StubStages } from "../stages/stubs.ts";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { DecisionTruth } from "@application/agents/decision-truth.ts";
import { NO_RETRIES } from "@hardness/domain/tasks";
import type { StageResult, StageRunner } from "@application/shared/ports.ts";
import { currentTask } from "../task-scope.ts";
import { withTriageSignals } from "@application/planning/stages/triage-signals.ts";
import { PgTaskStore } from "@hardness/testing/adapters/persistence";
import { freshTestDatabase } from "@hardness/testing/database";
import { ApprovalEntity } from "@hardness/testing/adapters/persistence";
import { ProjectSettings } from "@application/projects/project-settings.ts";
import { ApproverRequiredError, Pipeline, PlanApprovedError, RejectNotAllowedError, RecordNotEditableError, SameApproverError, SourceImmutableError } from "../pipeline.ts";
import { approvedPlan, buildStageInput } from "@hardness/domain/pipeline";
import { fail } from "./pipeline-fixture.ts";

let db: DataSource;
const stubs = new StubStages();
let pipeline: Pipeline;

beforeAll(async () => {
  db = await freshTestDatabase();
});

afterAll(async () => {
  await db.destroy();
});

beforeEach(async () => {
  // The last test's loops may still be writing events (a queued task claimed as the test ended);
  // truncating under them deadlocks. Wind them down first.
  await pipeline?.shutdown();
  await db.query("truncate tasks cascade");
  stubs.reset();
  pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
});

/** A ticket in Intake (draft), ready for `pipeline.start()` to run triage. */
const newTask = () => pipeline.createTask({ title: "Login page", criteria: ["Bad password shows an error"] });

const stagesRun = async (id: string): Promise<TaskState[]> =>
  (await pipeline.stageRuns(id)).map((run) => run.stage);

describe("a card out of scope for its repository moves to another repository of its Jira project", () => {
  const dirs = () => {
    const root = mkdtempSync(join(tmpdir(), "reroute-"));
    const api = join(root, "gatherapi");
    const app = join(root, "gatherapp");
    const web = join(root, "gatherweb");
    for (const dir of [api, app, web]) mkdirSync(dir);
    return { api, app, web };
  };
  const outOfScope = () => stubs.plan("triage", { outcome: "pass", detail: { outcome: "archive", archiveReason: "out_of_scope" } });

  it("moves it to the one other repository and runs triage there, instead of archiving it (GR-1545)", async () => {
    const { api, app } = dirs();
    pipeline.setReroute({ candidates: async () => [{ slug: "orchid/gatherapi", path: api }, { slug: "orchid/gatherapp", path: app }] });
    outOfScope();
    const task = await pipeline.createTask({ title: "Flags panel", criteria: ["a flag can be added"], repoPath: api });
    await pipeline.start(task.id);
    const moved = await pipeline.decide(task.id, "approved", "re-route the ticket to the frontend repo");
    expect(moved.state).not.toBe("archived");
    expect((await pipeline.get(task.id)).repoPath).toBe(app);
    expect((await pipeline.events(task.id)).find((e) => e.kind === "card.rerouted")?.payload).toMatchObject({ from: api, to: app });
    expect((await stagesRun(task.id)).slice(0, 2)).toEqual(["triage", "triage"]);
  });

  it("archives it as before when its Jira project has no other repository", async () => {
    const { api } = dirs();
    pipeline.setReroute({ candidates: async () => [] });
    outOfScope();
    const task = await pipeline.createTask({ title: "Flags panel", criteria: ["a flag can be added"], repoPath: api });
    await pipeline.start(task.id);
    expect(await pipeline.decide(task.id, "approved")).toMatchObject({ state: "archived", archiveReason: "not_for_agent" });
  });

  it("asks which repository when there are several and the answer names none, and archives nothing", async () => {
    const { api, app, web } = dirs();
    pipeline.setReroute({ candidates: async () => [{ slug: "orchid/gatherapi", path: api }, { slug: "orchid/gatherapp", path: app }, { slug: "orchid/gatherweb", path: web }] });
    outOfScope();
    const task = await pipeline.createTask({ title: "Flags panel", criteria: ["a flag can be added"], repoPath: api });
    await pipeline.start(task.id);
    await expect(pipeline.decide(task.id, "approved", "the frontend repo")).rejects.toMatchObject({ name: "RerouteChoiceError", choices: ["orchid/gatherapp", "orchid/gatherweb"] });
    expect((await pipeline.get(task.id)).state).toBe("awaiting_approval");
    expect((await pipeline.decide(task.id, "approved", "move it to gatherweb")).state).not.toBe("archived");
    expect((await pipeline.get(task.id)).repoPath).toBe(web);
  });

  it("moves a card of a board that spans several repositories to the one triage names, before its plan (GATHERAPP-6)", async () => {
    const { api, app } = dirs();
    pipeline.setReroute({ candidates: async () => [{ slug: "orchid/gatherapi", path: api }, { slug: "orchid/gatherapp", path: app }] });
    stubs.plan("triage", { outcome: "pass", detail: { outcome: "plan", repos: ["orchid/gatherapi"] } });
    const task = await pipeline.createTask({ title: "Billing CSV export", criteria: ["the export matches QuickBooks"], repoPath: app });
    await pipeline.start(task.id);
    expect((await pipeline.get(task.id)).repoPath).toBe(api);
    expect((await pipeline.events(task.id)).find((e) => e.kind === "card.rerouted")?.payload).toMatchObject({ from: app, to: api });
    expect((await stagesRun(task.id)).slice(0, 2)).toEqual(["triage", "test_design"]);
  });

  it("moves it the same way when triage left a checkout behind: the stage has ended, so the move does not wait on an abort (GATHERAPP-6 crashed)", async () => {
    const { api, app } = dirs();
    pipeline.setReroute({ candidates: async () => [{ slug: "orchid/gatherapi", path: api }, { slug: "orchid/gatherapp", path: app }] });
    stubs.plan("triage", { outcome: "pass", detail: { outcome: "plan", repos: ["orchid/gatherapi"] } });
    const task = await pipeline.createTask({ title: "Billing CSV export", criteria: ["the export matches QuickBooks"], repoPath: app });
    await new PgTaskStore(db).updateTask(task.id, { worktreePath: join(app, ".wt", "triage") });
    await pipeline.start(task.id);
    const moved = await pipeline.get(task.id);
    expect(moved).toMatchObject({ repoPath: api, worktreePath: null });
    expect(moved.state).not.toBe("escalated");
  });

  const both = (api: string, app: string) => async () => [{ slug: "orchid/gatherapi", path: api }, { slug: "orchid/gatherapp", path: app }];
  const triageBoth = () => stubs.plan("triage", { outcome: "pass", detail: { outcome: "plan", repos: ["orchid/gatherapi", "orchid/gatherapp"] } });
  const rehome = (home: string): StageResult => ({ outcome: "pass", detail: { summary: "the plan is for the backend", home, rehome: true } });

  it("moves a card whose plan is entirely for the board's other repository, and plans it again there before any gate (GATHERAPP-6)", async () => {
    const { api, app } = dirs();
    pipeline.setReroute({ candidates: both(api, app) });
    triageBoth();
    stubs.plan("test_design", rehome("orchid/gatherapi"), { outcome: "pass", detail: { summary: "planned in the backend" } });
    const task = await pipeline.createTask({ title: "Billing CSV export", criteria: ["the export matches QuickBooks"], repoPath: app });
    await pipeline.start(task.id);
    const moved = await pipeline.get(task.id);
    expect(moved).toMatchObject({ repoPath: api, state: "awaiting_approval" });
    expect((await pipeline.events(task.id)).find((e) => e.kind === "card.rerouted")?.payload).toMatchObject({ from: app, to: api });
    expect((await stagesRun(task.id)).slice(0, 3)).toEqual(["triage", "test_design", "test_design"]);
  });

  it("asks the person when the plan's repository cannot be reached, or the plan moves the card a second time", async () => {
    const { api, app } = dirs();
    pipeline.setReroute({ candidates: async () => [{ slug: "orchid/gatherapi", path: null }, { slug: "orchid/gatherapp", path: app }] });
    triageBoth();
    stubs.plan("test_design", rehome("orchid/gatherapi"));
    const task = await pipeline.createTask({ title: "Billing CSV export", criteria: ["the export matches QuickBooks"], repoPath: app });
    await pipeline.start(task.id);
    expect(await pipeline.get(task.id)).toMatchObject({ repoPath: app, state: "awaiting_answers" });

    pipeline.setReroute({ candidates: both(api, app) });
    triageBoth();
    stubs.plan("test_design", rehome("orchid/gatherapi"), rehome("orchid/gatherapp"));
    const second = await pipeline.createTask({ title: "Billing CSV export", criteria: ["the export matches QuickBooks"], repoPath: app });
    await pipeline.start(second.id);
    expect(await pipeline.get(second.id)).toMatchObject({ repoPath: api, state: "awaiting_answers" });
  });

  it("moves the card when the person's answer to a which-repository question points to the board's other repository (GATHERAPP-6)", async () => {
    const { api, app } = dirs();
    pipeline.setReroute({ candidates: both(api, app) });
    triageBoth();
    const question = "Is the target backend repository the one to design and test in?";
    stubs.plan("test_design", { outcome: "needs_input", detail: { answer: { kind: "questions", summary: "/work is the frontend", questions: [{ question }] } } }, { outcome: "pass", detail: { summary: "planned in the backend" } });
    const task = await pipeline.createTask({ title: "Billing CSV export", criteria: ["the export matches QuickBooks"], repoPath: app });
    await pipeline.start(task.id);
    expect((await pipeline.get(task.id)).state).toBe("awaiting_answers");
    await pipeline.answer(task.id, { [question]: "Re-run this ticket against the backend repository. Keep C1–C21 as written." });
    expect(await pipeline.get(task.id)).toMatchObject({ repoPath: api });
    expect((await pipeline.events(task.id)).find((e) => e.kind === "card.rerouted")?.payload).toMatchObject({ from: app, to: api, why: "the answer names orchid/gatherapi" });
  });

  it("keeps the card where it is when triage names several of its board's repositories: the plan splits them", async () => {
    const { api, app } = dirs();
    pipeline.setReroute({ candidates: async () => [{ slug: "orchid/gatherapi", path: api }, { slug: "orchid/gatherapp", path: app }] });
    stubs.plan("triage", { outcome: "pass", detail: { outcome: "plan", repos: ["orchid/gatherapi", "orchid/gatherapp"] } });
    const task = await pipeline.createTask({ title: "Release forms source", criteria: ["each row shows its source"], repoPath: app });
    await pipeline.start(task.id);
    expect((await pipeline.get(task.id)).repoPath).toBe(app);
    expect((await pipeline.events(task.id)).some((e) => e.kind === "card.rerouted")).toBe(false);
  });
});

describe("creating and starting", () => {
  it("creates a task in Intake with an empty retry budget", async () => {
    const task = await pipeline.createTask({ title: "Login page", criteria: ["Bad password shows an error"] });
    expect(task).toMatchObject({ state: "draft", retries: NO_RETRIES, resumeTo: null });
    expect((await pipeline.events(task.id)).map((e) => e.kind)).toEqual(["task.created"]);
  });

  it("records a repository image's events as rows on the card", async () => {
    const task = await pipeline.createTask({ title: "Image", criteria: ["x"] });
    await pipeline.recordImageEvent(task.id, { kind: "image.build_failed", taskId: task.id, repoPath: "/r", base: "debian:12", reason: "step 3 failed" });
    const rows = await pipeline.events(task.id);
    expect(rows.at(-1)).toMatchObject({ kind: "image.build_failed", payload: { base: "debian:12", reason: "step 3 failed" } });
    expect(rows.at(-1)!.payload).not.toHaveProperty("taskId");
  });

  it("keeps the tracker source and starts with no artifacts", async () => {
    const source = { kind: "github", repo: "owner/name", number: 42, url: "https://github.com/owner/name/issues/42" } as const;
    const task = await pipeline.createTask({ title: "Login page", source });
    expect(task.source).toEqual(source);
    expect(await pipeline.artifacts(task.id)).toEqual([]);

    await expect(pipeline.update(task.id, { source: null })).rejects.toThrow(SourceImmutableError);
    expect((await pipeline.update(task.id, { source: { ...source } })).source).toEqual(source);
  });

  it("keeps the source's labels, and a client sending the source back with or without them is no change", async () => {
    const source = { kind: "github", repo: "owner/name", number: 43, url: "https://github.com/owner/name/issues/43" } as const;
    const task = await pipeline.createTask({ title: "Login page", source: { ...source, labels: ["security"] } });
    expect((await pipeline.update(task.id, { source })).source).toMatchObject({ labels: ["security"] });
  });

  it("runs triage and the plan stage on start and waits for you to approve the plan", async () => {
    const task = await newTask();
    const started = await pipeline.start(task.id);

    expect(started.state).toBe("awaiting_approval");
    expect(await pipeline.stageRuns(task.id)).toMatchObject([
      { stage: "triage", attempt: 1, status: "passed", outcome: "pass" },
      { stage: "test_design", attempt: 1, status: "passed", outcome: "pass" },
    ]);
    expect(await pipeline.approvals(task.id)).toMatchObject([
      { kind: "awaiting_approval", decision: null },
    ]);
  });
});

describe("triage's record", () => {
  it("keeps the TriageRecord the triage runner assembled, on the task", async () => {
    const record = { goal: "Stop the panic", reason: "one function" };
    const classification = { kind: "bug", ready: true, size: 1, sizeBucket: "S" as const, typeOfWork: "backend" as const, priority: "P1" as const, riskPrelim: "low" as const, subScores: { who: 2, what: 2, impact: 2, time: 1, demand: 1 }, confidence: 0.9, at: "2026-11-05T00:00:00.000Z", model: "m" };
    stubs.plan("triage", { outcome: "pass", detail: { outcome: "plan", summary: "A panic on j.", record, criteria: ["c1"] } });
    const saving = (stage: TaskState) =>
      stage === "triage" ? withTriageSignals(stubs.runnerFor(stage), { classify: null, save: (id, patch) => new PgTaskStore(db).updateTask(id, patch) }) : stubs.runnerFor(stage);
    const p = new TestPipeline(db, saving, { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login page", classification });
    await p.start(task.id);
    expect(TriageRecord.parse((await p.get(task.id)).record)).toMatchObject({ ...record, summary: "A panic on j.", kind: "bug", typeOfWork: "backend", size: "S", riskPrelim: "low", source: "manual", decision: "fast_lane", signals: {}, qa: [], decisionBy: "machine", version: 1, goalRef: "none" });
  });
});

describe("triage's criteria (FI-001)", () => {
  const refined = ["A bad password shows `Wrong password` under the field", "Five failed tries lock the account for 15 minutes"];

  it("replace the ticket's when triage sends the card to the plan stage, which reads them as task.criteria", async () => {
    stubs.plan("triage", { outcome: "pass", detail: { outcome: "plan", criteria: refined } });
    const seen: string[][] = [];
    const runner = (stage: TaskState): StageRunner =>
      stage === "test_design" ? async (context) => (seen.push([...context.task.criteria]), stubs.runnerFor(stage)(context)) : stubs.runnerFor(stage);
    pipeline = new TestPipeline(db, runner, { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await newTask();
    expect((await pipeline.start(task.id)).state).toBe("awaiting_approval");
    expect((await pipeline.get(task.id)).criteria).toEqual(refined);
    expect(seen).toEqual([refined]);
  });

  it("leave the ticket's alone on an empty list and on a reply", async () => {
    stubs.plan("triage", { outcome: "pass", detail: { outcome: "plan", criteria: [] } });
    const empty = await newTask();
    await pipeline.start(empty.id);
    expect((await pipeline.get(empty.id)).criteria).toEqual(["Bad password shows an error"]);

    stubs.plan("triage", { outcome: "pass", detail: { outcome: "conversation", reply: "It already does that.", criteria: refined } });
    const reply = await newTask();
    expect((await pipeline.start(reply.id)).state).toBe("awaiting_approval");
    expect((await pipeline.get(reply.id)).criteria).toEqual(["Bad password shows an error"]);
  });
});

describe("the plan gate", () => {
  const slices = [{ title: "guard j", est_loc: 12, touchpoints: ["board/src/keys.rs"], acceptance: ["no panic"] }];
  const cases = [{ title: "j on empty", criterion: "no panic", approach: "cargo test keys::empty" }];
  const planned: StageResult = {
    outcome: "pass",
    detail: {
      brief: "Guard the empty list", criteria: ["no panic"], assumptions: ["machine only"], slices, rollback: "revert the commit", cases,
      risk: { level: "low", scores: { blast_radius: 0, reversibility: 0, data_sensitivity: 0 } },
      verdicts: { coverage: "proceed", plan: "proceed", risk: "proceed" }, rounds: { tests: 1, plan: 1 }, flagged: [],
    },
  };

  it("shows the plan, the scenarios, the risk and the verdicts at one gate; approving it builds with the slices and the scenarios", async () => {
    stubs.plan("test_design", planned);
    const seen: Array<{ plan: unknown; testCases: unknown }> = [];
    const runner = (stage: TaskState): StageRunner =>
      stage === "implementing"
        ? async (context) => {
            const input = buildStageInput({ task: context.task, stage: "implementing", attempt: 1, approvals: context.approvals, priorFindings: [] });
            seen.push({ plan: input.plan, testCases: input.context.testCases });
            return { outcome: "fail" };
          }
        : stubs.runnerFor(stage);
    pipeline = new TestPipeline(db, runner, { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await newTask();
    expect((await pipeline.start(task.id)).state).toBe("awaiting_approval");
    expect(await stagesRun(task.id)).toEqual(["triage", "test_design"]);
    const [gate] = await pipeline.approvals(task.id);
    expect(gate).toMatchObject({ kind: "awaiting_approval", decision: null, requested: planned.detail });
    expect(gate!.requested).not.toHaveProperty("outcome");

    await pipeline.decide(task.id, "approved");
    expect(seen[0]).toMatchObject({ plan: { brief: "Guard the empty list", slices, rollback: "revert the commit" }, testCases: cases });
  });

  it("replaces the scenarios on the gate, which is what implementing then reads", async () => {
    stubs.plan("test_design", planned);
    const task = await newTask();
    await pipeline.start(task.id);
    const edited = [{ title: "edited", criterion: "no panic", approach: "run it" }];
    await pipeline.editCases(task.id, edited);
    const [gate] = await pipeline.approvals(task.id);
    expect(gate!.requested).toMatchObject({ brief: "Guard the empty list", cases: edited });
    await pipeline.decide(task.id, "approved");
    expect(approvedPlan(await pipeline.approvals(task.id))).toMatchObject({ rollback: "revert the commit" });
    expect(buildStageInput({ task: await pipeline.get(task.id), stage: "implementing", attempt: 1, approvals: await pipeline.approvals(task.id), priorFindings: [] }).context.testCases).toEqual(edited);
  });

  it("refuses to edit scenarios at a gate that has none: a triage outcome", async () => {
    stubs.plan("triage", { outcome: "pass", detail: { outcome: "archive", archiveReason: "duplicate" } });
    const task = await newTask();
    await pipeline.start(task.id);
    await expect(pipeline.editCases(task.id, cases)).rejects.toThrow(/no test cases/i);
  });
});

describe("the plan gate's three decisions", () => {
  const atGate = async () => {
    stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["c1"], risk: { level: "low", scores: {} } } });
    const task = await newTask();
    await pipeline.start(task.id);
    return task.id;
  };

  it("takes changes_requested as today's sent_back: the card goes back, the comment is its reason, the row says sent_back", async () => {
    const id = await atGate();
    await pipeline.decide(id, "changes_requested", "split the migration");
    // The card went back to triage and came round to a new plan gate.
    expect((await pipeline.approvals(id)).length).toBe(2);
    expect((await pipeline.approvals(id))[0]).toMatchObject({ decision: "sent_back", reason: "split the migration" });
    expect((await pipeline.events(id)).find((e) => e.kind === "transition" && e.payload.event === "sent_back")).toBeDefined();
  });

  it("still takes sent_back", async () => {
    const id = await atGate();
    await pipeline.decide(id, "sent_back", "no");
    expect((await pipeline.approvals(id))[0]).toMatchObject({ decision: "sent_back", reason: "no" });
  });

  it("rejects: the card is archived with reason rejected, and the comment is kept", async () => {
    const id = await atGate();
    const done = await pipeline.decide(id, "rejected", "we will not build this");
    expect(done).toMatchObject({ state: "archived", archiveReason: "rejected" });
    expect((await pipeline.approvals(id))[0]).toMatchObject({ decision: "rejected", reason: "we will not build this" });
    expect((await pipeline.events(id)).find((e) => e.kind === "transition" && e.payload.archiveReason === "rejected")).toBeDefined();
  });

  it("refuses to reject anywhere but the plan gate", async () => {
    stubs.plan("triage", { outcome: "needs_input", detail: { questions: [{ question: "q", recommended: "r" }] } });
    const asking = await newTask();
    await pipeline.start(asking.id);
    await expect(pipeline.decide(asking.id, "rejected")).rejects.toBeInstanceOf(RejectNotAllowedError);
    expect((await pipeline.get(asking.id)).state).toBe("awaiting_answers");
    stubs.reset();
    stubs.plan("triage", { outcome: "pass", detail: { outcome: "archive", archiveReason: "duplicate" } });
    const triaged = await newTask();
    await pipeline.start(triaged.id);
    await expect(pipeline.decide(triaged.id, "rejected")).rejects.toBeInstanceOf(RejectNotAllowedError);
  });
});

describe("the triage record: a correction and its ground truth", () => {
  const signals = { kind: { answer: "bug", confidence: 0.95 }, size: { answer: "S", confidence: 0.9 }, who: { answer: 1, confidence: 0.9 }, what: { answer: 1, confidence: 0.9 }, impact: { answer: 1, confidence: 0.9 }, time: { answer: 0, confidence: 0.9 }, demand: { answer: 0, confidence: 0.9 }, risk_prelim: { answer: "medium", confidence: 0.95 }, archive: { answer: false, confidence: 0.95 } };
  const classification = { kind: "bug", ready: true, size: 1, sizeBucket: "S" as const, typeOfWork: "backend" as const, priority: "P2" as const, riskPrelim: "medium" as const, subScores: { who: 2, what: 2, impact: 2, time: 1, demand: 1 }, confidence: 0.9, at: "2026-11-05T00:00:00.000Z", model: "m", recordId: "rt", signals };
  const setup = async (outcome = "plan") => {
    const learned: Array<{ pack: string; recordId: string; label: unknown; source: string }> = [];
    const truth = new DecisionTruth({ setTruth: async (pack, recordId, t) => (learned.push({ pack, recordId, label: t.label, source: t.source }), true), read: async () => null }, { told: async () => {} });
    stubs.plan("triage", { outcome: "pass", detail: { outcome, summary: "A bug.", reply: "Use pnpm dev.", archiveReason: "stale", record: { goal: "Fix it", reason: "r" } } });
    const saving = (stage: TaskState) => (stage === "triage" ? withTriageSignals(stubs.runnerFor(stage), { classify: null, save: (id, patch) => new PgTaskStore(db).updateTask(id, patch) }) : stubs.runnerFor(stage));
    const p = new TestPipeline(db, saving, { inline: true, policies: previewOn, hasConfig: () => true, truth });
    const task = await p.createTask({ title: "Login page", classification });
    await p.start(task.id);
    return { p, id: task.id, learned };
  };

  it("writes no ground truth for what the question council settled, and marks the record's answer as the council's", async () => {
    const learned: unknown[] = [];
    const truth = new DecisionTruth({ setTruth: async (...a) => (learned.push(a), true), read: async () => null }, { told: async () => {} });
    stubs.plan("triage", { outcome: "pass", detail: { outcome: "plan", summary: "A bug.", record: { goal: "Fix it", reason: "r" } } });
    const open = { ...classification, signals: { ...signals, kind: { answer: "bug", confidence: 0.5 } } } as never;
    const council = async (_c: unknown, q: { questions: Array<{ id: string }> }): Promise<StageResult> => ({ outcome: "pass", detail: { answers: q.questions.map((x) => ({ id: x.id, answer: "bug", confidence: 0.95, evidence: ["src/a.ts:1"] })) } });
    const saving = (stage: TaskState) =>
      stage === "triage" ? withTriageSignals(stubs.runnerFor(stage), { classify: async (issue) => (issue.answers?.length ? classification : open), council, save: (id, patch) => new PgTaskStore(db).updateTask(id, patch) }) : stubs.runnerFor(stage);
    const p = new TestPipeline(db, saving, { inline: true, policies: previewOn, hasConfig: () => true, truth });
    const task = await p.createTask({ title: "Login page", classification });
    await p.start(task.id);
    const row = await p.get(task.id);
    expect(row.state).toBe("awaiting_approval");
    expect(row.record?.qa).toEqual([{ question: expect.stringContaining("What kind of work is this"), answer: "bug", by: "council", field: "kind", evidence: ["src/a.ts:1"] }]);
    expect(learned).toEqual([]);
  });

  it("keeps a priority edit where a calibration can find it, with the machine's level, the person's and the sub-scores; and not for a repository that keeps no truth", async () => {
    const written: Array<Record<string, unknown>> = [];
    for (const keeps of [true, false]) {
      const learned: unknown[] = [];
      const truth = new DecisionTruth({ setTruth: async () => true, read: async () => null }, { told: async () => {} });
      stubs.plan("triage", { outcome: "pass", detail: { outcome: "plan", summary: "A bug.", reply: "r", archiveReason: "stale", record: { goal: "Fix it", reason: "r" } } });
      const saving = (stage: TaskState) => (stage === "triage" ? withTriageSignals(stubs.runnerFor(stage), { classify: null, save: (id, patch) => new PgTaskStore(db).updateTask(id, patch) }) : stubs.runnerFor(stage));
      const p = new TestPipeline(db, saving, { inline: true, policies: previewOn, hasConfig: () => true, truth, truthKept: async () => keeps, priorityTruth: async (e) => void written.push(e as never) });
      void learned;
      const task = await p.createTask({ title: "Login page", classification });
      await p.start(task.id);
      await p.editRecord(task.id, { priority: "P0" });
    }
    expect(written).toHaveLength(1);
    expect(written[0]).toMatchObject({ machine: "triage", recordId: "rt", machineLevel: "P2", personLevel: "P0", subScores: { who: 2, what: 2, impact: 2, time: 1, demand: 1 } });
  });

  it("takes a correction at a gate: the version rises, the fields are the person's, and each is ground truth on the reading that said otherwise", async () => {
    const { p, id, learned } = await setup();
    const edited = await p.editRecord(id, { kind: "feature", size: "M", priority: "P0" });
    expect(edited.record).toMatchObject({ kind: "feature", size: "M", urgency: "P0", urgencyDetail: { priority: "P0" }, version: 2, decisionBy: "person", editedFields: ["kind", "size", "priority"] });
    expect(learned).toEqual([{ pack: "triage_signals", recordId: "rt", label: { kind: { choice: "feature" }, size: { choice: "M" } }, source: "record_edit" }]);
    expect((await p.events(id)).filter((e) => e.kind === "record.edited").map((e) => e.payload)).toEqual([{ fields: ["kind", "size", "priority"], version: 2 }]);
    // The same value again is no edit.
    await p.editRecord(id, { kind: "feature" });
    expect((await p.get(id)).record?.version).toBe(2);
  });

  it("keeps the machine's grade as the floor: a lower risk is stored and shown, a higher one applies at once", async () => {
    const { p, id, learned } = await setup();
    expect((await p.get(id)).record).toMatchObject({ riskPrelim: "medium", riskMachine: "medium", risk: "medium" });
    const lowered = await p.editRecord(id, { riskPrelim: "low" });
    expect(lowered.record).toMatchObject({ riskPrelim: "low", riskMachine: "medium", risk: "medium", editedFields: ["riskPrelim"] });
    expect(learned.at(-1)).toMatchObject({ pack: "triage_signals", label: { risk_prelim: { choice: "low" } }, source: "record_edit" });
    const raised = await p.editRecord(id, { riskPrelim: "high" });
    expect(raised.record).toMatchObject({ riskPrelim: "high", riskMachine: "medium", risk: "high" });
    // and back down: the floor is still the machine's, not the person's last value
    expect((await p.editRecord(id, { riskPrelim: "low" })).record).toMatchObject({ riskPrelim: "low", risk: "medium" });
  });

  it("a risk raised to High by a correction at the plan gate holds the plan for two names and drops the first approval", async () => {
    const { p, id } = await setup();
    const store = new PgTaskStore(db);
    const gate = (await p.approvals(id)).find((a) => a.decision === null)!;
    await store.withTaskLock(id, async (_t, tx) => tx.updateApprovalRequested(gate, { ...gate.requested, risk: { level: "low", scores: {} }, approvers: ["ana"] }));
    await p.editRecord(id, { riskPrelim: "high" });
    const open = (await p.approvals(id)).find((a) => a.decision === null)!;
    expect(open.requested).toMatchObject({ risk: { level: "high" }, approvers: [] });
    await expect(p.decide(id, "approved")).rejects.toBeInstanceOf(ApproverRequiredError);
    expect((await p.decide(id, "approved", undefined, undefined, { approver: "bo" })).state).toBe("awaiting_approval");
    expect((await p.decide(id, "approved", undefined, undefined, { approver: "cy" })).state).not.toBe("awaiting_approval");
  });

  it("a correction to High at the plan gate recomputes the approval rule and the owners: the first approval for the lower level is void, High needs two different names", async () => {
    const { p, id } = await setup();
    const store = new PgTaskStore(db);
    const gate = (await p.approvals(id)).find((a) => a.decision === null)!;
    await store.withTaskLock(id, async (_t, tx) => tx.updateApprovalRequested(gate, { ...gate.requested, risk: { level: "low", machine: "low", scores: {} }, approvalRule: { needed: 1, outside: "none" }, approvers: ["ana"] }));
    await p.editRecord(id, { riskPrelim: "high" });
    const open = (await p.approvals(id)).find((a) => a.decision === null)!;
    expect(open.requested).toMatchObject({ risk: { level: "high" }, approvalRule: { needed: 2 }, approvers: [] });
    expect(open.requested.ruleOwners).toBeDefined();
    // ana's first approval, given for the lower level, is void: she counts once now, and the same name cannot close a High gate.
    expect((await p.decide(id, "approved", undefined, undefined, { approver: "ana" })).state).toBe("awaiting_approval");
    await expect(p.decide(id, "approved", undefined, undefined, { approver: "ana" })).rejects.toBeInstanceOf(SameApproverError);
    expect((await p.decide(id, "approved", undefined, undefined, { approver: "bo" })).state).not.toBe("awaiting_approval");
  });

  it("reads the card's own record risk at the decision too: a gate written before the correction still needs two names", async () => {
    const { p, id } = await setup();
    const store = new PgTaskStore(db);
    const gate = (await p.approvals(id)).find((a) => a.decision === null)!;
    await store.withTaskLock(id, async (_t, tx) => tx.updateApprovalRequested(gate, { ...gate.requested, risk: { level: "low", scores: {} } }));
    const task = await p.get(id);
    await store.updateTask(id, { record: { ...task.record!, risk: "high" } });
    await expect(p.decide(id, "approved")).rejects.toBeInstanceOf(ApproverRequiredError);
  });

  it("corrects only at triage's questions and at the plan gate", async () => {
    const { p, id } = await setup();
    const record = (await p.get(id)).record;
    for (const state of ["escalated", "reviewing_memory", "awaiting_ship", "awaiting_test_check"] as const) {
      await new PgTaskStore(db).updateTask(id, { state });
      await expect(p.editRecord(id, { kind: "chore" }), state).rejects.toBeInstanceOf(RecordNotEditableError);
    }
    await new PgTaskStore(db).updateTask(id, { state: "awaiting_answers", record });
    expect((await p.editRecord(id, { kind: "chore" })).record?.kind).toBe("chore");
  });

  it("refuses a correction when there is no record or the card is not at a gate", async () => {
    const { p } = await setup();
    const bare = await p.createTask({ title: "No record yet" });
    await expect(p.editRecord(bare.id, { kind: "bug" })).rejects.toBeInstanceOf(RecordNotEditableError);
    const running = await p.createTask({ title: "Running", classification });
    await new PgTaskStore(db).updateTask(running.id, { state: "implementing", record: { source: "manual", kind: "bug", goal: "g", size: "S", urgency: "P2", risk: "low", signals: {}, qa: [], decision: "plan", reason: "r", at: "2026-11-05T00:00:00.000Z", model: "m" } });
    await expect(p.editRecord(running.id, { kind: "bug" })).rejects.toBeInstanceOf(RecordNotEditableError);
  });

  it("confirms the signals at proceed when the plan is approved with no edit, and lets a correction stand for its own question", async () => {
    const { p, id, learned } = await setup();
    await p.decide(id, "approved", undefined, undefined, { approver: "ana" });
    const confirmed = learned.find((l) => l.source === "plan_approved" && l.pack === "triage_signals")!;
    expect(confirmed.label).toMatchObject({ kind: { choice: "bug" }, size: { choice: "S" }, risk_prelim: { choice: "medium" }, archive: { value: false }, who: { score: 1 }, time: { score: 0 } });
    const second = await setup();
    await second.p.editRecord(second.id, { kind: "chore" });
    await second.p.decide(second.id, "approved", undefined, undefined, { approver: "ana" });
    const withEdit = second.learned.filter((l) => l.source === "plan_approved").at(-1)!;
    expect(withEdit.label).toMatchObject({ kind: { choice: "chore" }, size: { choice: "S" } });
  });

  it("leaves out a field the council settled: a person who approved the plan did not read it as theirs", async () => {
    const { p, id, learned } = await setup();
    const task = await p.get(id);
    await new PgTaskStore(db).updateTask(id, { record: { ...task.record!, qa: [{ question: "What kind of change is this?", answer: "bug", by: "council", field: "kind", evidence: ["src/app.ts:12"] }] } });
    await p.decide(id, "approved", undefined, undefined, { approver: "ana" });
    const confirmed = learned.find((l) => l.source === "plan_approved" && l.pack === "triage_signals")!;
    expect(confirmed.label).not.toHaveProperty("kind");
    expect(confirmed.label).toMatchObject({ size: { choice: "S" }, risk_prelim: { choice: "medium" } });
  });

  it("writes the outcome's truth when a reply or an archive gate is approved or sent back", async () => {
    const reply = await setup("conversation");
    await reply.p.decide(reply.id, "approved");
    expect(reply.learned.at(-1)).toMatchObject({ pack: "triage_signals", source: "triage_outcome_approved", label: { kind: { choice: "question" } } });
    const archive = await setup("archive");
    await archive.p.decide(archive.id, "sent_back", "no");
    expect(archive.learned.at(-1)).toMatchObject({ pack: "triage_signals", source: "triage_sent_back", label: { archive: { value: false } } });
  });
});

describe("ground truth", () => {
  const atGate = async (p: Pipeline) => {
    stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["c1"], cases: [{ title: "t", criterion: "c1", approach: "x" }] } });
    const task = await p.createTask({ title: "Login" });
    await p.start(task.id);
    return task.id;
  };

  it("hands the approved plan gate to the writer once it is closed, with who approved, and not on a send-back", async () => {
    const seen: Array<[string, string, unknown]> = [];
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, groundTruth: async (task, approval) => { seen.push([task.id, approval.decision ?? "open", approval.response]); return "/x.json"; } });
    const id = await atGate(p);
    await p.decide(id, "sent_back", "again");
    expect(seen).toEqual([]);
    await p.decide(id, "approved", undefined, undefined, { approver: "ana" });
    expect(seen).toEqual([[id, "approved", { approver: "ana" }]]);
    expect((await p.events(id)).filter((e) => e.kind === "ground_truth.written").map((e) => e.payload)).toEqual([{ path: "/x.json" }]);
  });

  it("writes no ground truth for a card whose repository keeps none (learning.truth: false)", async () => {
    let calls = 0;
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, groundTruth: async () => { calls += 1; return "/x.json"; }, truthKept: async () => false });
    const id = await atGate(p);
    expect((await p.decide(id, "approved")).state).toBe("awaiting_ship");
    expect(calls).toBe(0);
    expect((await p.events(id)).filter((e) => e.kind.startsWith("ground_truth"))).toEqual([]);
  });

  it("runs the stage inside the card's scope, so a decision call it makes carries the card's id", async () => {
    const seen: Array<string | undefined> = [];
    const p = new TestPipeline(db, (stage) => async (input) => (seen.push(currentTask()), stubs.runnerFor(stage)(input)), { inline: true, policies: previewOn, hasConfig: () => true });
    const task = await p.createTask({ title: "Login page", criteria: ["Bad password shows an error"] });
    await p.start(task.id);
    expect(seen.length).toBeGreaterThan(0);
    expect(new Set(seen)).toEqual(new Set([task.id]));
    expect(currentTask()).toBeUndefined();
  });

  it("logs a writer that fails and approves anyway", async () => {
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, groundTruth: async () => { throw new Error("disk full"); } });
    const id = await atGate(p);
    expect((await p.decide(id, "approved")).state).toBe("awaiting_ship");
    expect((await p.events(id)).filter((e) => e.kind === "ground_truth.failed").map((e) => e.payload)).toEqual([{ error: "disk full" }]);
  });

  it("writes nothing for a reply or an archive gate, and nothing without a writer", async () => {
    let calls = 0;
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, groundTruth: async () => { calls += 1; return "/x.json"; } });
    stubs.plan("triage", { outcome: "pass", detail: { outcome: "archive", archiveReason: "duplicate" } });
    const task = await p.createTask({ title: "dup" });
    await p.start(task.id);
    await p.decide(task.id, "approved");
    expect(calls).toBe(0);
    const bare = await atGate(pipeline);
    expect((await pipeline.decide(bare, "approved")).state).toBe("awaiting_ship");
  });

  it("keeps the scenario edit as a revision on the gate, so the proposal can be told from the approval", async () => {
    const id = await atGate(pipeline);
    const edited = [{ title: "edited", criterion: "c1", approach: "y" }];
    await pipeline.editCases(id, edited);
    const [gate] = await pipeline.approvals(id);
    expect(gate!.requested).toMatchObject({ cases: edited, revisions: [{ before: { cases: [{ title: "t" }] }, after: { cases: edited } }] });
  });
});

describe("triage outcomes", () => {
  const record = { kind: "question", goal: "answer how to run the board", size: "tiny", urgency: "normal", risk: "none", reason: "asks how, changes nothing" };

  it("waits at one gate for an archive, and approving it archives with the reason, skipping the plan stage", async () => {
    stubs.plan("triage", { outcome: "pass", detail: { outcome: "archive", archiveReason: "duplicate", record, brief: "same as #7" } });
    const task = await newTask();
    expect((await pipeline.start(task.id)).state).toBe("awaiting_approval");
    expect(await stagesRun(task.id)).toEqual(["triage"]);

    const archived = await pipeline.decide(task.id, "approved");
    expect(archived).toMatchObject({ state: "archived", archiveReason: "duplicate" });
    expect(await stagesRun(task.id)).toEqual(["triage"]);
    expect((await pipeline.approvals(task.id))[0]).toMatchObject({ kind: "awaiting_approval", decision: "approved" });
  });

  it("maps a reason the task does not keep onto the ones it does", async () => {
    stubs.plan("triage", { outcome: "pass", detail: { outcome: "archive", archiveReason: "stale", record } });
    const task = await newTask();
    await pipeline.start(task.id);
    expect(await pipeline.decide(task.id, "approved")).toMatchObject({ state: "archived", archiveReason: "rejected" });
  });

  it("records the reply on approving a conversation, then ends it closed", async () => {
    stubs.plan("triage", { outcome: "pass", detail: { outcome: "conversation", reply: "Use `pnpm dev`.", record } });
    const task = await newTask();
    expect((await pipeline.start(task.id)).state).toBe("awaiting_approval");

    const closed = await pipeline.decide(task.id, "approved");
    expect(closed).toMatchObject({ state: "closed", archiveReason: null });
    const events = await pipeline.events(task.id);
    const reply = events.find((e) => e.kind === "task.reply");
    expect(reply?.payload).toEqual({ body: "Use `pnpm dev`.", by: "person" });
    // The reply is posted only by the request that closed the gate: after the close, never before it.
    expect(events.findIndex((e) => e.kind === "task.reply")).toBeGreaterThan(events.findIndex((e) => e.kind === "transition" && e.payload.to === "closed"));
    expect(events.some((e) => e.kind === "transition" && e.payload.to === "archived")).toBe(false);
    // A second tap finds the gate shut and posts nothing more.
    await expect(pipeline.decide(task.id, "approved")).rejects.toThrow();
    expect((await pipeline.events(task.id)).filter((e) => e.kind === "task.reply")).toHaveLength(1);
  });

  it("re-runs triage when an outcome gate is sent back, and the plan stage when the plan is", async () => {
    stubs.plan("triage", { outcome: "pass", detail: { outcome: "archive", archiveReason: "duplicate", record } });
    const task = await newTask();
    await pipeline.start(task.id);
    const again = await pipeline.decide(task.id, "sent_back", "it is not a duplicate");
    // The second triage run is the stub default: a plan outcome, so the plan stage runs and one approval waits.
    expect(again.state).toBe("awaiting_approval");
    expect(await stagesRun(task.id)).toEqual(["triage", "triage", "test_design"]);

    const resent = await pipeline.decide(task.id, "sent_back", "redo the scenarios");
    expect(resent.state).toBe("awaiting_approval");
    expect(await stagesRun(task.id)).toEqual(["triage", "triage", "test_design", "test_design"]);
  });
});

describe("the setup gate", () => {
  /** The real rule: a luna.yaml on disk. The other suites stub it as present. */
  const onDisk = (repoPath: string) => existsSync(join(repoPath, "luna.yaml"));
  const repoDir = () => {
    const dir = mkdtempSync(join(tmpdir(), "setup-repo-"));
    return dir;
  };

  it("runs setup before triage for a repo with no luna.yaml, and writes the approved file", async () => {
    const dir = repoDir();
    const written: Array<[string, string]> = [];
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: onDisk, writeConfig: async (repoPath, text) => void written.push([repoPath, text]) });
    stubs.plan("setup", { outcome: "pass", detail: { config: "checks: []\n", proof: [], summary: "nothing to run" } });
    const task = await p.createTask({ title: "Login page", repoPath: dir });
    const started = await p.start(task.id);
    expect(started.state).toBe("awaiting_setup");
    expect(await p.approvals(task.id)).toMatchObject([{ kind: "awaiting_setup", decision: null, requested: { config: "checks: []\n" } }]);

    const approved = await p.decide(task.id, "approved");
    expect(written).toEqual([[dir, "checks: []\n"]]);
    expect(approved.state).toBe("awaiting_approval");
    expect(await stagesRun(task.id)).toEqual(["setup", "triage", "test_design"]);
    expect((await p.events(task.id)).map((e) => e.kind)).toContain("config.written");
  });

  it("sends a repo with no settings through setup, saves the approved settings in the machine (no file), and skips setup after", async () => {
    const dir = repoDir();
    const settings = new ProjectSettings({ warn: () => {} });
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, settings });
    stubs.plan("setup", { outcome: "pass", detail: { config: "checks:\n  - { name: unit, run: make test }\n", proof: [], summary: "one check" } });
    const task = await p.createTask({ title: "Login page", repoPath: dir });
    expect((await p.start(task.id)).state).toBe("awaiting_setup");
    await p.decide(task.id, "approved");
    expect((await settings.forCheckout(dir)).row).toMatchObject({ rev: 1, source: "setup", values: { checks: [{ name: "unit", run: "make test" }] } });
    expect(existsSync(join(dir, "luna.yaml"))).toBe(false);
    const next = await p.createTask({ title: "Second", repoPath: dir });
    await p.start(next.id);
    expect(await stagesRun(next.id)).not.toContain("setup");
  });

  it("skips setup for a repo that already has a luna.yaml", async () => {
    const dir = repoDir();
    writeFileSync(join(dir, "luna.yaml"), "{}\n");
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: onDisk });
    const task = await p.createTask({ title: "Login page", repoPath: dir });
    expect((await p.start(task.id)).state).toBe("awaiting_approval");
    expect(await stagesRun(task.id)).toEqual(["triage", "test_design"]);
  });

  it("sends the proposal back with a note that re-runs setup, and closes a setup-only task once approved", async () => {
    const dir = repoDir();
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: onDisk, writeConfig: async () => {} });
    stubs.plan("setup", { outcome: "pass", detail: { config: "a: 1\n" } }, { outcome: "pass", detail: { config: "b: 2\n" } });
    const task = await p.setupRepo(dir);
    expect(task).toMatchObject({ route: "setup", state: "awaiting_setup", title: `Set up ${dir.split("/").pop()}` });

    await p.decide(task.id, "sent_back", "add the lint check");
    expect(await stagesRun(task.id)).toEqual(["setup", "setup"]);
    const closed = await p.decide(task.id, "approved");
    expect(closed.state).toBe("closed");
    const approvals = await p.approvals(task.id);
    expect(approvals.map((a) => [a.kind, a.decision, a.reason])).toEqual([
      ["awaiting_setup", "sent_back", "add the lint check"],
      ["awaiting_setup", "approved", null],
    ]);
  });

  it("escalates when setup fails, continuing at setup", async () => {
    const dir = repoDir();
    stubs.plan("setup", fail);
    const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: onDisk });
    const task = await p.createTask({ title: "Login page", repoPath: dir });
    expect(await p.start(task.id)).toMatchObject({ state: "escalated", resumeTo: "setup", reason: "setup failed" });
  });
});

describe("acceptance criteria", () => {
  it("adopts triage's refined criteria when you approve the plan", async () => {
    const criteria = ["Bad password shows an error", "Five failures lock the account"];
    stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria } });
    const task = await newTask();
    await pipeline.start(task.id);

    const approved = await pipeline.decide(task.id, "approved");
    expect(approved.criteria).toEqual(criteria);
  });

  it("keeps the ticket's criteria when triage proposes none", async () => {
    stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: [] } });
    const task = await newTask();
    await pipeline.start(task.id);

    const approved = await pipeline.decide(task.id, "approved");
    expect(approved.criteria).toEqual(["Bad password shows an error"]);
  });
});

describe("editing the plan before approving", () => {
  it("merges edited fields into the open plan approval, keeping what you didn't touch", async () => {
    const slices = [{ title: "s", est_loc: 5, touchpoints: ["a.ts"], acceptance: ["ok"] }];
    stubs.plan("test_design", {
      outcome: "pass",
      detail: { brief: "old brief", criteria: ["c1"], assumptions: ["a1"], slices },
    });
    const task = await newTask();
    await pipeline.start(task.id);

    await pipeline.editPlan(task.id, { brief: "new brief", criteria: ["c1", "c2"] });

    const approval = (await pipeline.approvals(task.id)).find((a) => a.kind === "awaiting_approval" && a.decision === null);
    expect(approval?.requested).toMatchObject({ brief: "new brief", criteria: ["c1", "c2"], assumptions: ["a1"], slices });
  });

  it("keeps the v2.2 Plan in step with an edit: the version rises, the goal, criteria (their ids kept) and assumptions follow, nothing else moves", async () => {
    const plan = { goal: "old brief", steps: [{ id: "P1", title: "s", est_loc: 5, touchpoints: ["a.ts"], acceptance: ["ok"] }], acceptance_criteria: [{ id: "C1", text: "c1" }, { id: "C2", text: "c2" }], out_of_scope: ["x"], assumptions: ["a1"], rollback: "revert", version: 2 };
    stubs.plan("test_design", { outcome: "pass", detail: { brief: "old brief", criteria: ["c1", "c2"], assumptions: ["a1"], plan } });
    const task = await newTask();
    await pipeline.start(task.id);

    await pipeline.editPlan(task.id, { brief: "new brief", criteria: ["c2", "c3"] });
    let approval = (await pipeline.approvals(task.id)).find((a) => a.kind === "awaiting_approval" && a.decision === null);
    expect(approval?.requested.plan).toEqual({ ...plan, goal: "new brief", acceptance_criteria: [{ id: "C2", text: "c2" }, { id: "C3", text: "c3" }], version: 3, next_criterion: 3 });
    // An edit that changes nothing is no revision.
    await pipeline.editPlan(task.id, { brief: "new brief" });
    approval = (await pipeline.approvals(task.id)).find((a) => a.kind === "awaiting_approval" && a.decision === null);
    expect((approval?.requested.plan as { version: number }).version).toBe(3);
  });

  describe("steps, rollback, risk and code map at the gate", () => {
    const slices = [{ title: "s", est_loc: 5, touchpoints: ["a.ts"], acceptance: ["ok"] }];
    const plan = { goal: "g", steps: [{ id: "P1", title: "s", est_loc: 5, touchpoints: ["a.ts"], acceptance: ["ok"] }], acceptance_criteria: [{ id: "C1", text: "c1" }], out_of_scope: [], assumptions: [], rollback: "revert", version: 2 };
    const map = { components: ["c"], files: [{ path: "a.ts", role: "change" }], entry_points: [], owners: ["@ana"], confidence: 0.8 };
    const atGate = async (level: "low" | "medium" | "high" = "medium") => {
      stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["c1"], assumptions: [], slices, rollback: "revert", plan, map, cases: [{ id: "S1", title: "t", criterion: "c1", criterion_ref: "C1", approach: "x" }], risk: { level, product: 6, scores: {} } } });
      const task = await newTask();
      // The v2.2 plan is built from, so Build's entry contract wants the Triage record the real triage run saves.
      await new PgTaskStore(db).updateTask(task.id, { record: { goal: "g" } as never });
      await pipeline.start(task.id);
      return task.id;
    };
    const gate = async (id: string) => (await pipeline.approvals(id)).find((a) => a.decision === null)!;

    it("edits the steps (the slices Build reads follow, the Plan's steps and version too) and the rollback, keeping revisions", async () => {
      const id = await atGate();
      await pipeline.editPlan(id, { steps: [{ description: "Cap a coupon", files: ["a.ts", "b.ts"], done_when: ["c1 holds"], est_loc: 30 }], rollback: "git revert, then run the down migration" });
      const { requested } = await gate(id);
      expect(requested.slices).toEqual([{ title: "Cap a coupon", est_loc: 30, touchpoints: ["a.ts", "b.ts"], acceptance: ["c1 holds"] }]);
      expect(requested.rollback).toBe("git revert, then run the down migration");
      expect(requested.plan).toMatchObject({ version: 3, rollback: "git revert, then run the down migration", steps: [{ id: "P1", description: "Cap a coupon", files: ["a.ts", "b.ts"], done_when: ["c1 holds"] }] });
      expect(requested.revisions).toEqual([expect.objectContaining({ before: { slices, rollback: "revert" }, after: expect.objectContaining({ slices: [expect.objectContaining({ title: "Cap a coupon" })], rollback: "git revert, then run the down migration" }) })]);
    });

    it("raises the plan to high when edited steps touch the control plane, as the plan stage does, and holds it for two names", async () => {
      const id = await atGate("low");
      await pipeline.editPlan(id, { steps: [{ description: "Deploy it", files: ["src/a.ts", ".github/workflows/deploy.yml"], done_when: ["it ships"], est_loc: 10 }] });
      const { requested } = await gate(id);
      expect(requested.risk).toMatchObject({ level: "high", machine: "high" });
      expect(requested.approvalRule).toMatchObject({ needed: 2 });
      await expect(pipeline.decide(id, "approved")).rejects.toBeInstanceOf(ApproverRequiredError);
      expect((await pipeline.decide(id, "approved", undefined, undefined, { approver: "ana" })).state).toBe("awaiting_approval");
      // A lockfile or CODEOWNERS is the same; plain files leave a low plan low.
      const other = await atGate("low");
      await pipeline.editPlan(other, { steps: [{ description: "Bump", files: ["pnpm-lock.yaml"], done_when: ["x"], est_loc: 1 }] });
      expect((await gate(other)).requested.risk).toMatchObject({ level: "high" });
      const plain = await atGate("low");
      await pipeline.editPlan(plain, { steps: [{ description: "Edit", files: ["src/b.ts"], done_when: ["x"], est_loc: 1 }] });
      expect((await gate(plain)).requested.risk).toMatchObject({ level: "low" });
    });

    it("applies a raised risk at once: the level the approvers rule reads rises, the machine's own is kept, the reason is ground truth", async () => {
      const id = await atGate("medium");
      await pipeline.editPlan(id, { risk: { level: "high", reason: "touches billing" } });
      const { requested } = await gate(id);
      expect(requested.risk).toMatchObject({ level: "high", machine: "medium" });
      expect(requested.overrides).toMatchObject({ risk: { level: "high", reason: "touches billing", applied: true } });
      expect(requested.approvalRule).toMatchObject({ needed: 2 });
      // High now: one name no longer approves.
      expect((await pipeline.decide(id, "approved", undefined, undefined, { approver: "ana" })).state).toBe("awaiting_approval");
    });

    it("keeps a lowered risk with its reason and shows it, while the approvers rule keeps reading the machine's level", async () => {
      const id = await atGate("high");
      await pipeline.editPlan(id, { risk: { level: "low", reason: "behind a flag" } });
      const { requested } = await gate(id);
      expect(requested.risk).toMatchObject({ level: "high", machine: "high" });
      expect(requested.overrides).toMatchObject({ risk: { level: "low", reason: "behind a flag", applied: false } });
      expect(requested.approvalRule).toMatchObject({ needed: 2 });
      await expect(pipeline.decide(id, "approved")).rejects.toBeInstanceOf(ApproverRequiredError);
    });

    it("keeps Ship's reading of the risk at the higher of the machine's and the edit", async () => {
      const id = await atGate("medium");
      await pipeline.editPlan(id, { risk: { level: "low", reason: "small" } });
      expect((await gate(id)).requested.risk).toMatchObject({ level: "medium" });
      await pipeline.editPlan(id, { risk: { level: "high", reason: "on second thought" } });
      expect((await gate(id)).requested.risk).toMatchObject({ level: "high" });
      await pipeline.editPlan(id, { risk: { level: "low", reason: "undone" } });
      expect((await gate(id)).requested.risk).toMatchObject({ level: "medium", machine: "medium" });
    });

    it("corrects the code map with a reason, recomputes who may approve from CODEOWNERS for the new files, and forgets the approvers so far", async () => {
      const p = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, owners: async (_r, paths) => ({ owners: paths.includes("b.ts") ? [{ path: "b.ts", owners: ["@bo"] }] : [{ path: "a.ts", owners: ["@ana"] }], codeowners: true }) });
      stubs.reset();
      stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["c1"], assumptions: [], slices, rollback: "revert", plan, map, risk: { level: "high", product: 6, scores: {} } } });
      const task = await p.createTask({ title: "Login page", criteria: ["c1"], repoPath: "/r/a" });
      await p.start(task.id);
      await p.decide(task.id, "approved", undefined, undefined, { approver: "ana" });
      await p.editPlan(task.id, { map: { files: [{ path: "b.ts", role: "change" }], owners: ["@somebody-the-person-typed"], reason: "ownership moved" } });
      const { requested } = (await p.approvals(task.id)).find((a) => a.decision === null)!;
      expect(requested.map).toMatchObject({ components: ["c"], files: [{ path: "b.ts", role: "change" }], confidence: 0.8 });
      expect(requested.overrides).toMatchObject({ map: { reason: "ownership moved" } });
      expect(requested.approvers).toEqual([]);
      expect(requested.approvalRule).toMatchObject({ needed: 2, outside: "required", text: expect.stringMatching(/bo/) });
      expect(requested.approvalRule).toMatchObject({ text: expect.not.stringContaining("somebody") });
      expect(requested.ruleOwners).toMatchObject({ state: "ok", owners: ["@bo"] });
    });

    it("refuses steps, risk, map and rollback once the plan is approved (at the legacy test check), and still takes brief, criteria and assumptions", async () => {
      const id = await atGate("high");
      await pipeline.decide(id, "approved", undefined, undefined, { approver: "ana" });
      await pipeline.decide(id, "approved", undefined, undefined, { approver: "bo" });
      await db.query("delete from approvals where kind <> 'awaiting_approval'");
      await new PgTaskStore(db).updateTask(id, { state: "awaiting_test_check" });
      await db.manager.save(ApprovalEntity, db.manager.create(ApprovalEntity, { taskId: id, kind: "awaiting_test_check", requested: { cases: [] } }));
      const approved = (await pipeline.approvals(id)).find((a) => a.kind === "awaiting_approval")!;
      for (const patch of [{ steps: [{ description: "x", files: ["a.ts"], done_when: [], est_loc: 1 }] }, { risk: { level: "low" as const, reason: "r" } }, { map: { files: [], reason: "r" } }, { rollback: "none" }]) {
        await expect(pipeline.editPlan(id, patch), JSON.stringify(Object.keys(patch))).rejects.toBeInstanceOf(PlanApprovedError);
      }
      const unchanged = (await pipeline.approvals(id)).find((a) => a.id === approved.id)!;
      expect(unchanged.requested).toEqual(approved.requested);
      await pipeline.editPlan(id, { brief: "wider", criteria: ["c9"], assumptions: ["a"] });
      expect((await pipeline.approvals(id)).find((a) => a.id === approved.id)!.requested).toMatchObject({ brief: "wider", criteria: ["c9"] });
    });

    it("changes nothing and records nothing for an edit that matches what the gate has", async () => {
      const id = await atGate("medium");
      await pipeline.editPlan(id, { rollback: "revert" });
      expect((await gate(id)).requested.revisions).toBeUndefined();
      expect((await gate(id)).requested.plan).toMatchObject({ version: 2 });
    });
  });

  it("never hands a retired criterion id to a new criterion: C3 dropped, the next new one is C4, and an old scenario tied to C3 stays tied to nothing", async () => {
    const plan = { goal: "g", steps: [], acceptance_criteria: [{ id: "C1", text: "a" }, { id: "C2", text: "b" }, { id: "C3", text: "c" }], out_of_scope: [], assumptions: [], rollback: "r", version: 2, next_criterion: 3 };
    stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["a", "b", "c"], assumptions: [], plan, cases: [{ id: "S1", title: "t", criterion: "c", criterion_ref: "C3", approach: "x" }] } });
    const task = await newTask();
    await pipeline.start(task.id);
    await pipeline.editPlan(task.id, { criteria: ["a", "b"] });
    await pipeline.editPlan(task.id, { criteria: ["a", "b", "d"] });
    const gate = (await pipeline.approvals(task.id)).find((a) => a.decision === null)!;
    expect((gate.requested.plan as { acceptance_criteria: unknown }).acceptance_criteria).toEqual([{ id: "C1", text: "a" }, { id: "C2", text: "b" }, { id: "C4", text: "d" }]);
    expect(gate.requested.plan).toMatchObject({ next_criterion: 4 });
  });

  describe("a criteria edit recomputes coverage by id on the revised gate", () => {
    const plan = { goal: "g", steps: [], acceptance_criteria: [{ id: "C1", text: "a" }, { id: "C2", text: "b" }], out_of_scope: [], assumptions: [], rollback: "r", version: 2, next_criterion: 2 };
    const cases = [{ id: "S1", title: "t1", criterion: "a", criterion_ref: "C1", type: "happy", approach: "x" }, { id: "S2", title: "t2", criterion: "b", criterion_ref: "C2", type: "happy", approach: "x" }];
    const report = { score: 1, bar: 0.85, gaps: [], thin: [], untestable: [], open: [], per: [] };
    const atGate = async (extra: Record<string, unknown> = {}) => {
      stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["a", "b"], assumptions: [], plan, cases, coverageReport: report, flagged: ["plan outside map"], ...extra } });
      const task = await newTask();
      await pipeline.start(task.id);
      return task.id;
    };
    const gate = async (id: string) => (await pipeline.approvals(id)).find((a) => a.decision === null)!.requested;

    it("lists the new criterion that no scenario names and the scenario now tied to a criterion that is gone, and flags the gate", async () => {
      const id = await atGate();
      await pipeline.editPlan(id, { criteria: ["a", "c"] });
      const requested = await gate(id);
      expect(requested.coverageReport).toMatchObject({ score: 0.5, bar: 0.85, gaps: ["C3"], thin: [], per: [{ id: "C1", scenarios: ["S1"] }, { id: "C3", scenarios: [] }] });
      expect((requested.coverageReport as { open: string[] }).open).toEqual([expect.stringMatching(/C3 has no scenario: c/), expect.stringMatching(/S2 is tied to C2, which is no longer a criterion/)]);
      expect(requested.flagged).toEqual(["plan outside map", "coverage"]);
    });

    it("clears the coverage flag when the edit leaves every criterion covered and no scenario orphaned, keeping the other flags", async () => {
      const id = await atGate({ flagged: ["plan outside map", "coverage"] });
      await pipeline.editPlan(id, { criteria: ["b", "a"] });
      const requested = await gate(id);
      expect(requested.coverageReport).toMatchObject({ score: 1, gaps: [], open: [] });
      expect(requested.flagged).toEqual(["plan outside map"]);
    });

    it("matches a scenario with no ref by its criterion's text, and leaves a gate with no scenarios as it was", async () => {
      const id = await atGate({ cases: [{ title: "t1", criterion: "a", approach: "x" }, { title: "t2", criterion: "b", approach: "x" }], plan: undefined });
      await pipeline.editPlan(id, { criteria: ["a", "b2"] });
      expect((await gate(id)).coverageReport).toMatchObject({ gaps: ["C2"], score: 0.5 });
      stubs.reset();
      stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["a"], assumptions: [], cases: [] } });
      const bare = await newTask();
      await pipeline.start(bare.id);
      await pipeline.editPlan(bare.id, { criteria: ["a", "z"] });
      expect(await gate(bare.id)).not.toHaveProperty("coverageReport");
    });

    it("does not touch coverage for an edit that leaves the criteria alone", async () => {
      const id = await atGate();
      await pipeline.editPlan(id, { brief: "other" });
      expect((await gate(id)).coverageReport).toEqual(report);
    });
  });

  describe("approving a plan gate that still has criteria no scenario names", () => {
    const plan = { goal: "g", steps: [], acceptance_criteria: [{ id: "C1", text: "a" }, { id: "C2", text: "b" }], out_of_scope: [], assumptions: [], rollback: "r", version: 1, next_criterion: 2 };
    const cases = [{ id: "S1", title: "t1", criterion: "a", criterion_ref: "C1", type: "happy", approach: "x" }];
    const report = { score: 0.5, bar: 0.85, gaps: ["C2"], thin: [], untestable: [] as string[], open: ["C2 has no scenario: b"], per: [] };
    const atGate = async (coverageReport: Record<string, unknown> = report) => {
      stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["a", "b"], assumptions: [], plan, cases, coverageReport, flagged: ["coverage"] } });
      const task = await newTask();
      await pipeline.start(task.id);
      return task.id;
    };
    const gate = async (id: string) => (await pipeline.approvals(id)).find((a) => a.kind === "awaiting_approval")!;

    it("refuses the approval and keeps the gate open, because Build would refuse the plan seconds later", async () => {
      const id = await atGate();
      await expect(pipeline.decide(id, "approved")).rejects.toMatchObject({ name: "CoverageGapsError", message: expect.stringContaining("C2") });
      expect((await pipeline.get(id)).state).toBe("awaiting_approval");
      expect((await gate(id)).decision).toBeNull();
    });

    it("takes the criteria the person marks untestable into the report, shows them and approves", async () => {
      const id = await atGate();
      await pipeline.decide(id, "approved", undefined, { untestable: ["C2"] });
      // The stub's plan has no files or map, so Build still refuses it for those; what matters is that no criterion is named missing.
      const entry = (await pipeline.events(id)).find((e) => e.kind === "build.entry_contract");
      expect(JSON.stringify(entry?.payload.missing)).not.toMatch(/criterion/);
      const approved = await gate(id);
      expect(approved.decision).toBe("approved");
      expect(approved.requested.coverageReport).toMatchObject({ gaps: ["C2"], untestable: ["C2"], open: [] });
      expect(approved.requested.flagged).toEqual(expect.arrayContaining([expect.stringMatching(/C2 \(b\)/)]));
    });

    it("refuses when the person names only some of the open criteria, and ignores a name that is not a gap", async () => {
      const id = await atGate({ ...report, gaps: ["C1", "C2"], open: ["C1 has no scenario: a", "C2 has no scenario: b"] });
      await expect(pipeline.decide(id, "approved", undefined, { untestable: ["C2", "C9"] })).rejects.toMatchObject({ name: "CoverageGapsError", message: expect.stringContaining("C1") });
      expect((await gate(id)).requested.coverageReport).toMatchObject({ untestable: [] });
    });

    it("approves a gate whose gaps the machine already excused, and one with no coverage report", async () => {
      await pipeline.decide(await atGate({ ...report, untestable: ["C2"], open: [] }), "approved");
      stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["c1"], assumptions: [] } });
      const bare = await newTask();
      await pipeline.start(bare.id);
      await pipeline.decide(bare.id, "approved");
      expect((await pipeline.get(bare.id)).state).not.toBe("awaiting_approval");
    });
  });

  it("edits a gate written before the v2.2 Plan (no `plan` key) as it always did", async () => {
    stubs.plan("test_design", { outcome: "pass", detail: { brief: "old", criteria: ["c1"], assumptions: [] } });
    const task = await newTask();
    await pipeline.start(task.id);
    await pipeline.editPlan(task.id, { brief: "new" });
    const approval = (await pipeline.approvals(task.id)).find((a) => a.kind === "awaiting_approval" && a.decision === null);
    expect(approval?.requested).toMatchObject({ brief: "new" });
    expect(approval?.requested).not.toHaveProperty("plan");
  });

  it("is what gets adopted once you approve", async () => {
    stubs.plan("test_design", { outcome: "pass", detail: { brief: "b", criteria: ["c1"], assumptions: [], cases: [{ id: "S1", title: "t", criterion: "c1", criterion_ref: "C1", type: "happy", approach: "x" }] } });
    const task = await newTask();
    await pipeline.start(task.id);

    await pipeline.editPlan(task.id, { criteria: ["edited criterion"] });
    const approved = await pipeline.decide(task.id, "approved");
    expect(approved.criteria).toEqual(["edited criterion"]);
  });

  it("rejects editing when there is no open plan to edit", async () => {
    const task = await newTask();
    await expect(pipeline.editPlan(task.id, { brief: "x" })).rejects.toThrow(/no plan/i);
  });

  it("rejects editing an answers gate", async () => {
    stubs.plan("triage", { outcome: "needs_input", detail: { questions: [{ question: "q", recommended: "r" }] } });
    const task = await newTask();
    await pipeline.start(task.id);
    await expect(pipeline.editPlan(task.id, { brief: "x" })).rejects.toThrow(/no plan/i);
  });

  it("keeps a revision of what changed and logs the edited fields, instead of overwriting silently", async () => {
    stubs.plan("test_design", { outcome: "pass", detail: { brief: "old", criteria: ["c1"], assumptions: ["a1"] } });
    const task = await newTask();
    await pipeline.start(task.id);

    await pipeline.editPlan(task.id, { brief: "new", criteria: ["c1"], assumptions: ["a2"] });

    const approval = (await pipeline.approvals(task.id)).find((a) => a.kind === "awaiting_approval");
    expect(approval?.requested).toMatchObject({
      brief: "new",
      assumptions: ["a2"],
      revisions: [{ at: expect.stringMatching(/^\d{4}-\d{2}-\d{2}T/), before: { brief: "old", assumptions: ["a1"] }, after: { brief: "new", assumptions: ["a2"] } }],
    });
    const edited = (await pipeline.events(task.id)).filter((e) => e.kind === "plan.edited");
    expect(edited.map((e) => e.payload)).toEqual([{ fields: ["brief", "assumptions"], gate: "awaiting_approval" }]);
  });
});

describe("editing the test cases", () => {
  const designed = [{ title: "old", criterion: "c1", approach: "a" }];

  it("rejects editing cases at a gate that carries none, and before any gate is open", async () => {
    stubs.plan("triage", { outcome: "needs_input", detail: { questions: [{ question: "q", recommended: "r" }] } });
    const task = await newTask();
    await expect(pipeline.editCases(task.id, designed)).rejects.toThrow(/no test cases/i);
    await pipeline.start(task.id);
    expect((await pipeline.get(task.id)).state).toBe("awaiting_answers");
    await expect(pipeline.editCases(task.id, designed)).rejects.toThrow(/no test cases/i);
  });
});

describe("gates", () => {
  it("asks triage's questions and re-runs triage with your answers", async () => {
    stubs.plan("triage", {
      outcome: "needs_input",
      detail: { questions: ["Email or username?"] },
    });
    const task = await newTask();

    const asking = await pipeline.start(task.id);
    expect(asking.state).toBe("awaiting_answers");
    const [question] = await pipeline.approvals(task.id);
    expect(question?.requested).toEqual({ questions: ["Email or username?"] });

    const answered = await pipeline.answer(task.id, { "Email or username?": "Email" });
    expect(answered.state).toBe("awaiting_approval");
    expect((await pipeline.approvals(task.id))[0]).toMatchObject({
      decision: "answered",
      response: { answers: { "Email or username?": "Email" } },
    });
    expect(await stagesRun(task.id)).toEqual(["triage", "triage", "test_design"]);
  });

  it("re-runs triage when you send the plan back, keeping your reason", async () => {
    const task = await newTask();
    await pipeline.start(task.id);
    const sentBack = await pipeline.decide(task.id, "sent_back", "Split it into two tickets");

    expect(sentBack.state).toBe("awaiting_approval");
    expect((await pipeline.approvals(task.id))[0]).toMatchObject({
      decision: "sent_back",
      reason: "Split it into two tickets",
    });
  });
});

describe("timer-approved plans", () => {
  const policies = (minutes: number | null) => ({ for: async () => ({ ...PREVIEW_ON, autoApprovePlanMinutes: minutes }) });
  const confident = (over: Record<string, unknown> = {}): StageResult => ({
    outcome: "pass",
    detail: { brief: "b", risk: { level: "low", scores: {} }, verdicts: { coverage: "proceed", plan: "proceed", risk: "proceed" }, ...over },
  });

  it("approves a confident, low-risk plan by itself once the policy's minutes have passed", async () => {
    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, hasConfig: () => true, policies: policies(10) });
    stubs.plan("test_design", confident());
    const task = await pipeline.createTask({ title: "t", repoPath: "/r/a" });
    await pipeline.start(task.id);
    await pipeline.tick();
    expect((await pipeline.get(task.id)).state).toBe("awaiting_approval");

    await db.query("update approvals set created_at = now() - interval '11 minutes'");
    await pipeline.tick();
    // The stubs carry it through to the shipping gate.
    expect((await pipeline.get(task.id)).state).toBe("awaiting_ship");
    expect((await pipeline.approvals(task.id))[0]).toMatchObject({
      decision: "approved",
      reason: "auto-approved after 10 min: low risk and every check proceeded",
    });
    expect((await pipeline.events(task.id)).map((e) => e.kind)).toContain("plan.auto_approved");
  });

  it("never approves a re-planned gate or a gate with any flag, however confident its verdicts", async () => {
    for (const over of [{ replan: { raised_by: "verifying", reason: "wrong" } }, { flagged: ["plan outside map"] }, { flagged: ["map stale"], replan: undefined }, { flagged: ["triage.council"] }]) {
      stubs.reset();
      pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, hasConfig: () => true, policies: policies(10) });
      stubs.plan("test_design", confident(over));
      const task = await pipeline.createTask({ title: "t", repoPath: "/r/a" });
      await pipeline.start(task.id);
      await db.query("update approvals set created_at = now() - interval '11 minutes'");
      await pipeline.tick();
      expect((await pipeline.get(task.id)).state, JSON.stringify(over)).toBe("awaiting_approval");
      expect((await pipeline.events(task.id)).map((e) => e.kind)).not.toContain("plan.auto_approved");
    }
  });

  it("never approves an untrusted card's plan, however low its risk or good its council", async () => {
    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, hasConfig: () => true, policies: policies(10) });
    stubs.plan("test_design", confident());
    const source = { kind: "github", repo: "o/r", number: 9, url: "https://github.com/o/r/issues/9", authorAssociation: "NONE" } as const;
    const task = await pipeline.createTask({ title: "t", repoPath: "/r/a", source });
    await pipeline.start(task.id);
    await db.query("update approvals set created_at = now() - interval '11 minutes'");
    await pipeline.tick();
    expect((await pipeline.get(task.id)).state).toBe("awaiting_approval");
    expect((await pipeline.events(task.id)).map((e) => e.kind)).not.toContain("plan.auto_approved");
  });

  it("never approves a reply or an archive gate, whatever else it carries", async () => {
    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, hasConfig: () => true, policies: policies(10) });
    stubs.plan("triage", { outcome: "pass", detail: { outcome: "conversation", reply: "Use pnpm dev.", record: { goal: "g", reason: "r" }, risk: { level: "low", scores: {} }, verdicts: { coverage: "proceed", plan: "proceed", risk: "proceed" } } });
    const task = await pipeline.createTask({ title: "t", repoPath: "/r/a" });
    await pipeline.start(task.id);
    await db.query("update approvals set created_at = now() - interval '11 minutes'");
    await pipeline.tick();
    expect((await pipeline.get(task.id)).state).toBe("awaiting_approval");
    expect((await pipeline.events(task.id)).map((e) => e.kind)).not.toContain("plan.auto_approved");
    expect((await pipeline.events(task.id)).map((e) => e.kind)).not.toContain("task.reply");
  });

  it("never approves a Luna Notch task's plan: the notch's own AutoApproval decides (RFC 0004)", async () => {
    pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, hasConfig: () => true, policies: policies(10) });
    stubs.plan("test_design", confident(), confident());
    const source = { kind: "notch", ref: "LUNA-14", id: "8f1c0d7e-0000-0000-0000-000000000000" } as const;
    const notch = await pipeline.createTask({ title: "n", repoPath: "/r/a", source });
    const tui = await pipeline.createTask({ title: "t", repoPath: "/r/a" });
    await pipeline.start(notch.id);
    await pipeline.start(tui.id);
    await db.query("update approvals set created_at = now() - interval '11 minutes'");
    await pipeline.tick();
    expect((await pipeline.get(notch.id)).state).toBe("awaiting_approval");
    expect((await pipeline.events(notch.id)).map((e) => e.kind)).not.toContain("plan.auto_approved");
    expect((await pipeline.get(tui.id)).state).toBe("awaiting_ship");
  });

  describe("a passed plan council", () => {
    const council = (passed: boolean) => ({ passed, rounds: 1, transcript: [{ member: "security", round: 1, summary: "nothing to add", findings: [] }] });
    const high = (over: Record<string, unknown> = {}) => confident({ risk: { level: "high", scores: {} }, council: council(true), ...over });
    const councilPolicy = (countsAsPass = true, approversHigh = 1) => ({
      for: async () => ({ ...PREVIEW_ON, autoApprovePlanMinutes: 10, factory: { ...PREVIEW_ON.factory, plan: { ...PREVIEW_ON.factory.plan, approvers: { ...PREVIEW_ON.factory.plan.approvers, high: approversHigh }, council: { ...PREVIEW_ON.factory.plan.council, counts_as_pass: countsAsPass } } } }),
    });
    const stateAfterWaiting = async (result: StageResult, countsAsPass = true, approversHigh = 1) => {
      await db.query("truncate tasks cascade");
      stubs.reset();
      pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, hasConfig: () => true, policies: councilPolicy(countsAsPass, approversHigh) });
      stubs.plan("test_design", result);
      const task = await pipeline.createTask({ title: "t", repoPath: "/r/a" });
      await pipeline.start(task.id);
      await db.query("update approvals set created_at = now() - interval '11 minutes'");
      await pipeline.tick();
      return { task, state: (await pipeline.get(task.id)).state };
    };

    it("approves a high-risk plan the council passed, and says why", async () => {
      const { task, state } = await stateAfterWaiting(high());
      expect(state).toBe("awaiting_ship");
      expect((await pipeline.approvals(task.id))[0]).toMatchObject({ decision: "approved", reason: "auto-approved after 10 min: the council passed and every check proceeded" });
    });

    it("approves a medium-risk plan the council passed", async () => {
      expect((await stateAfterWaiting(high({ risk: { level: "medium", scores: {} } }))).state).toBe("awaiting_ship");
    });

    it("keeps a high-risk plan waiting when the council did not pass, left no council, or counts_as_pass is off", async () => {
      expect((await stateAfterWaiting(high({ council: council(false) }))).state).toBe("awaiting_approval");
      expect((await stateAfterWaiting(high({ council: undefined }))).state).toBe("awaiting_approval");
      expect((await stateAfterWaiting(high(), false)).state).toBe("awaiting_approval");
    });

    it("leaves a high-risk plan to people when the repo asks for two approvers, and logs nothing", async () => {
      const { task, state } = await stateAfterWaiting(high(), true, 2);
      expect(state).toBe("awaiting_approval");
      expect((await pipeline.events(task.id)).map((e) => e.kind)).not.toContain("plan.auto_approved");
    });

    it("approves the same plan when the repo asks for one approver", async () => {
      expect((await stateAfterWaiting(high(), true, 1)).state).toBe("awaiting_ship");
    });

    it("keeps a plan the council passed waiting when it carries a flag", async () => {
      expect((await stateAfterWaiting(high({ flagged: ["plan outside map"] }))).state).toBe("awaiting_approval");
    });
  });

  it("keeps waiting when a check did not proceed, risk is not low, the plan stage asked questions, or the policy is off", async () => {
    const cases: Array<[number | null, StageResult]> = [
      [10, confident({ verdicts: { coverage: "proceed", plan: "flag", risk: "proceed" } })],
      [10, confident({ verdicts: { coverage: "proceed", plan: "proceed", risk: "skipped" } })],
      [10, confident({ risk: { level: "medium", scores: {} } })],
      [10, confident({ risk: undefined })],
      [10, { outcome: "needs_input", needsInput: [{ question: "q", recommended: "r" }], detail: { risk: { level: "low", scores: {} } } }],
      [null, confident()],
    ];
    for (const [minutes, result] of cases) {
      await db.query("truncate tasks cascade");
      pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, hasConfig: () => true, policies: policies(minutes) });
      stubs.plan("test_design", result);
      const task = await pipeline.createTask({ title: "t", repoPath: "/r/a" });
      const started = await pipeline.start(task.id);
      await db.query("update approvals set created_at = now() - interval '11 minutes'");
      await pipeline.tick();
      expect((await pipeline.get(task.id)).state).toBe(started.state);
    }
  });
});
