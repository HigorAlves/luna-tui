// The detail's typed reads of what the machine already keeps (`plan`, `tests`, `criteriaStatus`, `questions`, `engines`), over a real database and the stub stages.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { Pipeline } from "@hardness/application/pipeline";
import { StubStages } from "@hardness/application/pipeline";
import { freshTestDatabase } from "@hardness/testing/database";
import { previewOn } from "@hardness/testing/policies";
import { createApp } from "../../../app.ts";
import { Bus } from "../../../bus.ts";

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
  await db.query("truncate tasks cascade");
  stubs.reset();
  pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
});

// biome-ignore lint/suspicious/noExplicitAny: a test reads the fields it checks
const detail = async (id: string): Promise<Record<string, any>> => (await (await createApp({ db, pipeline, bus: new Bus() }).request(`/tasks/${id}`)).json()) as Record<string, any>;

describe("a task with nothing planned", () => {
  it("has no plan, no tests, no questions and no engines, and its own criteria unplanned", async () => {
    const task = await pipeline.createTask({ title: "Login", criteria: ["c1"] });
    expect(await detail(task.id)).toMatchObject({
      plan: null,
      tests: { cases: [], totals: { passed: 0, failed: 0, pending: 0 }, coverage: null, mutation: null },
      criteriaStatus: [{ text: "c1", planned: false, cases: 0, verdict: "pending", passedIn: null }],
      questions: [],
      engines: [],
      pr: null,
    });
  });
});

describe("a task at its plan gate", () => {
  it("shows the plan as waiting, with its test cases pending and the engines that ran", async () => {
    const task = await pipeline.createTask({ title: "Login", criteria: ["c1"] });
    await pipeline.start(task.id);
    const d = await detail(task.id);
    expect(d.plan).toMatchObject({ brief: "stub plan", state: "waiting", steps: [], rollback: "revert the commit", risk: { level: "low" }, version: expect.any(Number), flags: [], approvers: [], council: null });
    expect(d.tests.cases).toEqual([expect.objectContaining({ id: "S1", title: "stub case", verdict: "pending", ranIn: null })]);
    expect(d.tests.totals).toEqual({ passed: 0, failed: 0, pending: 1 });
    expect(d.criteriaStatus).toEqual([{ text: "c1", planned: true, cases: 0, verdict: "pending", passedIn: null }]);
    expect(d.engines.map((e: { pack: string }) => e.pack)).toEqual(expect.arrayContaining(["triage", "test_design"]));
    expect(d.engines.find((e: { pack: string }) => e.pack === "triage")).toMatchObject({ stage: "Triage", chosen: null, runs: 1 });
  });

  it("shows the plan as approved once a person approves it, and sent back when it is sent back", async () => {
    const task = await pipeline.createTask({ title: "Login", criteria: ["c1"] });
    await pipeline.start(task.id);
    await pipeline.decide(task.id, "sent_back", "cover SessionEnd");
    expect((await detail(task.id)).plan).toMatchObject({ state: "waiting" });
    await pipeline.decide(task.id, "approved");
    expect((await detail(task.id)).plan.state).toBe("approved");
  });
});

describe("a task that asked a question", () => {
  it("lists it as open, then with the answer and who gave it", async () => {
    stubs.plan("triage", { outcome: "needs_input", needsInput: [{ question: "Which hook?", recommended: "Stop" }] });
    const task = await pipeline.createTask({ title: "Login" });
    await pipeline.start(task.id);
    const open = (await detail(task.id)).questions;
    expect(open).toEqual([expect.objectContaining({ text: "Which hook?", answer: null, answeredBy: null, open: true })]);
    await pipeline.answer(task.id, { "Which hook?": "SessionEnd" });
    const answered = (await detail(task.id)).questions;
    expect(answered[0]).toMatchObject({ text: "Which hook?", answer: "SessionEnd", answeredBy: "you", open: false });
    expect(answered[0].id).toBe(open[0].id);
  });
});
