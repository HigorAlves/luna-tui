import type { TaskState } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { duration, journeyOf, ordinal, pageOf, type TimelineInput } from "../task-timeline.ts";
import type { ApprovalRow, EventRow, StageRunRow } from "../task.ts";

/** Minutes after Tuesday 09:00. */
const t = (minutes: number, seconds = 0) => new Date(Date.UTC(2026, 11, 1, 9, minutes, seconds));
let id = 0;
const event = (at: Date, kind: string, payload: Record<string, unknown> = {}, stageRunId: string | null = null): EventRow => ({ id: String(++id), taskId: "t", stageRunId, kind, payload, at });
const move = (at: Date, from: TaskState, to: TaskState, name: string, more: Record<string, unknown> = {}) => event(at, "transition", { event: name, from, to, ...more });
const run = (runId: string, stage: TaskState, start: Date, end: Date | null, over: Partial<StageRunRow> = {}): StageRunRow =>
  ({ id: runId, taskId: "t", stage, attempt: 1, status: "passed", outcome: "pass", costUsd: null, turns: null, cases: null, engine: "claude:opus", modelId: null, effort: null, startedAt: start, endedAt: end, ...over }) as StageRunRow;
const gate = (kind: TaskState, createdAt: Date, decidedAt: Date | null, over: Partial<ApprovalRow> = {}): ApprovalRow => ({ id: `g${++id}`, taskId: "t", kind, requested: {}, decision: decidedAt ? "approved" : null, reason: null, response: null, createdAt, decidedAt, ...over });

/** The task of the design: captured at 09:12 (here 00), triaged with a question and a sent-back plan, approved, queued overnight, then building. */
type World = TimelineInput & { events: EventRow[]; approvals: ApprovalRow[]; runs: StageRunRow[] };
function world(): World {
  id = 0;
  const events = [
    event(t(0), "task.created", { title: "Hook state hardening" }),
    event(t(1), "jira.linked", { key: "PLAT-412" }),
    move(t(28), "draft", "triage", "start"),
    event(t(29), "stage.started", { stage: "triage", attempt: 1 }, "r1"),
    event(t(46), "stage.finished", { stage: "triage", status: "passed", outcome: "plan", detail: { criteria: ["a", "b", "c", "d"] } }, "r1"),
    move(t(47), "triage", "awaiting_answers", "stage_done"),
    move(t(167), "awaiting_answers", "triage", "answered"),
    move(t(180), "triage", "awaiting_approval", "stage_done"),
    move(t(300), "awaiting_approval", "triage", "sent_back", { reason: "Cover SessionEnd too" }),
    move(t(320), "triage", "awaiting_approval", "stage_done"),
    move(t(420), "awaiting_approval", "implementing", "approved"),
    event(t(1500), "stage.started", { stage: "implementing", attempt: 1 }, "r2"),
    event(t(1510), "build.something_new", { a: 1 }),
  ];
  return {
    task: { state: "implementing", createdAt: t(0), stateSince: t(420), updatedAt: t(1510), source: { kind: "notch", ref: "LUNA-45", id: "x" }, jira: null },
    events,
    approvals: [
      gate("awaiting_answers", t(47), t(167), { requested: { questions: [{ question: "Should a Stop count as Finished?", recommended: "no" }] }, decision: "answered", response: { answers: { "Should a Stop count as Finished?": "No, show it as waiting" } } }),
      gate("awaiting_approval", t(180), t(300), { decision: "sent_back", reason: "Cover SessionEnd too", requested: { brief: "v1" } }),
      gate("awaiting_approval", t(320), t(420), { requested: { brief: "v2", plan: { steps: [{ description: "plan" }, { description: "tests" }, { description: "implement" }, { description: "wire" }, { description: "docs" }] } } }),
    ],
    runs: [run("r1", "triage", t(29), t(46)), run("r2", "implementing", t(1500), null, { status: "running", effort: "high", modelId: "claude-opus-5-5" })],
    comments: [{ id: "c1", taskId: "t", author: "person", name: null, body: "Looks right to me", kind: "note", at: t(500).toISOString(), seq: 1 }],
    now: t(1518),
    limitMs: 4 * 3_600_000,
    queuePosition: null,
    plan: { estimateMinutes: 180, labels: ["hooks", "notch"] },
  };
}

describe("a task's journey", () => {
  it("spends every millisecond of the wall clock on exactly one of four things", () => {
    const j = journeyOf(world());
    expect(j.totals.wallMs).toBe(1518 * 60_000);
    const { agentsMs, onYouMs, waitingForStartMs, notTriagedMs, wallMs } = j.totals;
    expect(agentsMs + onYouMs + waitingForStartMs + notTriagedMs).toBe(wallMs);
    expect(notTriagedMs).toBe(28 * 60_000);
    // Gates 47-167, 180-300, 320-420.
    expect(onYouMs).toBe((120 + 120 + 100) * 60_000);
    // Triage ran at 28 and waited a minute; Build waited from 420 to 1500, nights and weekends count.
    expect(waitingForStartMs).toBe((1 + 1080) * 60_000);
    expect(j.since).toBe(t(0).toISOString());
  });

  it("lists the stages in the order reached, with when, how long, who moved the card in and what waited on you", () => {
    const j = journeyOf(world());
    // The plan sent back (Plan, Triage, Plan) stays inside the Plan block: one row each.
    expect(j.stages.map((s) => s.stage)).toEqual(["Intake", "Triage", "Plan", "Build"]);
    const [intake, triage, plan, build] = j.stages;
    expect(intake).toMatchObject({ start: t(0).toISOString(), end: t(28).toISOString(), durationMs: 28 * 60_000, current: false, by: { kind: "person", name: "you" }, limitMs: null });
    expect(triage).toMatchObject({ by: { kind: "person", name: "you" }, waitingOnYouMs: 120 * 60_000, end: t(180).toISOString() });
    expect(plan).toMatchObject({ stage: "Plan", start: t(180).toISOString(), end: t(420).toISOString(), by: { kind: "agent", name: "Claude Code" }, waitingOnYouMs: 220 * 60_000 });
    expect(build).toMatchObject({ stage: "Build", start: t(420).toISOString(), end: null, durationMs: 1098 * 60_000, current: true, limitMs: 4 * 3_600_000, by: { kind: "person" } });
    for (let i = 1; i < j.stages.length; i++) expect(j.stages[i]!.start).toBe(j.stages[i - 1]!.end);
    expect(j.stages.reduce((sum, s) => sum + s.durationMs, 0)).toBe(j.totals.wallMs);
  });

  it("counts a move to an earlier stage but not a plan sent back, and says what comes next", () => {
    expect(journeyOf(world()).movesBack).toBe(0);
    const w = world();
    w.events.push(move(t(1520), "implementing", "verifying", "stage_done"), move(t(1530), "verifying", "implementing", "stage_done"));
    w.task = { ...w.task, updatedAt: t(1530), stateSince: t(1530) };
    w.now = t(1540);
    const j = journeyOf(w);
    expect(j.movesBack).toBe(1);
    expect(j.stages.map((s) => s.stage).slice(-3)).toEqual(["Build", "Verify", "Build"]);
    expect(j.next).toEqual({ stage: "Verify", when: "when the pull request is found" });
  });

  it("is over at the card's end: Done has no time, nothing is current and nothing comes next", () => {
    const w = world();
    w.events.push(move(t(1600), "implementing", "closed", "stage_done"));
    w.task = { ...w.task, state: "closed", stateSince: t(1600) };
    w.now = t(5000);
    const j = journeyOf(w);
    expect(j.totals.wallMs).toBe(1600 * 60_000);
    expect(j.stages.at(-1)).toMatchObject({ stage: "Done", durationMs: 0, current: false });
    expect(j.next).toBeNull();
    expect(j.totals.agentsMs + j.totals.onYouMs + j.totals.waitingForStartMs + j.totals.notTriagedMs).toBe(j.totals.wallMs);
  });

  it("says what the card waits for when it waits at a gate", () => {
    const w = world();
    w.events.push(move(t(1520), "implementing", "awaiting_ship", "stage_done"));
    w.task = { ...w.task, state: "awaiting_ship", stateSince: t(1520) };
    w.approvals.push(gate("awaiting_ship", t(1520), null));
    expect(journeyOf(w).next).toEqual({ stage: "Done", when: "when you approve the release" });
  });
});

describe("the line under each stage", () => {
  it("says what the stage did in the design's words, from its own entries", () => {
    const w = world();
    w.events.push(event(t(1505), "stage.slice.committed", { id: 1, title: "plan" }, "r2"), event(t(1506), "stage.slice.committed", { id: 2, title: "tests" }, "r2"));
    const [intake, triage, plan, build] = journeyOf(w).stages;
    expect(intake!.summary).toBe("Captured from the notch · linked to PLAT-412");
    expect(triage!.summary).toBe("4 criteria, 3h, 1 question · waited 1m for a free slot");
    expect(plan!.summary).toBe("plan sent back once · Your Approve, plan v2");
    expect(build!.summary).toBe("Phase 3 of 5, implement · waited 18h for a free slot");
  });

  it("has nothing to say for a stage that did nothing worth a line", () => {
    const w = world();
    w.events.push(move(t(1520), "implementing", "verifying", "stage_done"));
    w.task = { ...w.task, state: "verifying", stateSince: t(1520) };
    expect(journeyOf(w).stages.at(-1)).toMatchObject({ stage: "Verify", summary: null });
  });

  it("counts the plan's steps and test scenarios when the plan stage wrote them, and says how many times it was sent back", () => {
    const w = world();
    w.events.push(event(t(300), "stage.finished", { stage: "test_design", status: "passed", detail: { slices: [1, 2, 3], cases: [1, 2, 3, 4, 5] } }, "r1"));
    expect(journeyOf(w).stages[2]!.summary).toBe("3 steps, 5 test scenarios · plan sent back once · Your Approve, plan v2");
  });

  it("closes a finished Build with the phases it committed", () => {
    const w = world();
    w.events.push(event(t(1505), "stage.slice.committed", { id: 1, title: "plan" }, "r2"), move(t(1520), "implementing", "verifying", "stage_done"));
    w.task = { ...w.task, state: "verifying", stateSince: t(1520) };
    expect(journeyOf(w).stages.find((s) => s.stage === "Build")!.summary).toBe("1 of 5 phases committed · waited 18h for a free slot");
  });
});

describe("Build's line across its visits and plans", () => {
  const steps = (n: number) => ({ steps: Array.from({ length: n }, (_, i) => ({ description: `step ${i + 1}` })) });
  const commit = (at: Date, ids: number[]) => ids.map((i) => event(at, "stage.slice.committed", { id: i, title: `step ${i}` }, "r2"));
  /** A re-plan from Build: back to the plan gate with a new plan, approved, and Build again. */
  const replan = (w: World, at: number, brief: string, n: number) => {
    w.events.push(move(t(at), "implementing", "awaiting_approval", "stage_done"), move(t(at + 10), "awaiting_approval", "implementing", "approved"), event(t(at + 10, 30), "stage.started", { stage: "implementing", attempt: 2 }, "r3"));
    w.approvals.push(gate("awaiting_approval", t(at), t(at + 10), { requested: { brief, plan: steps(n) } }));
    w.task = { ...w.task, stateSince: t(at + 10) };
    w.now = t(at + 20);
  };
  const builds = (w: World) => journeyOf(w).stages.filter((s) => s.stage === "Build").map((s) => s.summary);

  it("counts the slices committed on an earlier visit when Build comes back from Verify, as the card's phase does", () => {
    const w = world();
    w.events.push(...commit(t(1505), [1, 2, 3, 4, 5]), move(t(1520), "implementing", "verifying", "stage_done"), move(t(1530), "verifying", "implementing", "stage_done"), event(t(1530, 30), "stage.started", { stage: "implementing", attempt: 2 }, "r3"));
    w.task = { ...w.task, stateSince: t(1530) };
    w.now = t(1540);
    expect(builds(w)).toEqual(["5 of 5 phases committed · waited 18h for a free slot", "Phase 5 of 5, docs"]);
  });

  it("reads each visit by the plan it was built from: a re-plan does not rewrite the Build before it", () => {
    const w = world();
    w.approvals[2] = { ...w.approvals[2]!, requested: { brief: "v2", plan: steps(3) } };
    w.events.push(...commit(t(1505), [1, 2]));
    replan(w, 1520, "v3", 5);
    expect(builds(w)).toEqual(["2 of 3 phases committed · waited 18h for a free slot", "Phase 1 of 5, step 1"]);
  });

  it("keeps every plan's count through two re-plans", () => {
    const w = world();
    w.approvals[2] = { ...w.approvals[2]!, requested: { brief: "v2", plan: steps(3) } };
    w.events.push(...commit(t(1505), [1, 2]));
    replan(w, 1520, "v3", 4);
    w.events.push(...commit(t(1535), [1]));
    replan(w, 1540, "v4", 2);
    expect(builds(w)).toEqual(["2 of 3 phases committed · waited 18h for a free slot", "1 of 4 phases committed", "Phase 1 of 2, step 1"]);
  });
});

describe("an ordinal", () => {
  it("is 1st, 2nd, 3rd, then th, with the teens apart", () => {
    const of = (ns: number[]) => ns.map(ordinal);
    expect(of([1, 2, 3, 4])).toEqual(["1st", "2nd", "3rd", "4th"]);
    expect(of([11, 12, 13])).toEqual(["11th", "12th", "13th"]);
    expect(of([21, 22, 23, 24])).toEqual(["21st", "22nd", "23rd", "24th"]);
    expect(of([101, 102, 103, 104, 111, 112, 113])).toEqual(["101st", "102nd", "103rd", "104th", "111th", "112th", "113th"]);
  });
});

describe("how the card came into each stage", () => {
  it("is the verb phrase the page draws: created by, moved by, your Approve with the plan's version", () => {
    const w = world();
    const how = journeyOf(w).stages.map((s) => s.by.how);
    expect(how).toEqual(["created by you", "moved by you", "moved by Claude Code", "your Approve, plan v2"]);
  });

  it("says your Start for a card the person started again, and the machine's own approval as the machine's", () => {
    const w = world();
    w.events.push(move(t(1520), "implementing", "verifying", "stage_done"), move(t(1530), "verifying", "escalated", "crash"), move(t(1540), "escalated", "implementing", "start"));
    w.task = { ...w.task, stateSince: t(1540) };
    w.now = t(1550);
    expect(journeyOf(w).stages.at(-1)!.by.how).toBe("your Start");
    const auto = world();
    auto.approvals[2] = { ...auto.approvals[2]!, response: { by: "machine" } };
    expect(journeyOf(auto).stages.at(-1)!.by.how).toBe("Luna's Approve, plan v2");
  });
});

describe("how a card was archived", () => {
  const draft = (): World => {
    const w = world();
    w.events = [event(t(0), "task.created", { title: "x" })];
    w.approvals = [];
    w.runs = [];
    w.comments = [];
    w.task = { ...w.task, state: "draft", stateSince: t(0) };
    return w;
  };
  const archived = (w: World, more: Record<string, unknown>, from: TaskState = "draft") => {
    w.events.push(move(t(10), from, "archived", "archive", more));
    w.task = { ...w.task, state: "archived", stateSince: t(10) };
    return journeyOf(w).stages.at(-1)!.by;
  };

  it("reads a draft a person moved to Done as the person's Cancel", () => {
    expect(archived(draft(), { archiveReason: "cancelled" })).toMatchObject({ kind: "person", name: "you", how: "your Cancel" });
  });

  it("reads an archive decided at a gate as whoever decided it, and one the machine made on its own as the machine's", () => {
    const split = draft();
    split.approvals = [gate("awaiting_approval", t(5), t(10), { decision: "approved" })];
    expect(archived(split, { archiveReason: "split" }, "awaiting_approval")).toMatchObject({ kind: "person", how: "your Split" });
    const auto = draft();
    auto.approvals = [gate("awaiting_approval", t(5), t(10), { decision: "rejected", response: { by: "machine" } })];
    expect(archived(auto, { archiveReason: "rejected" }, "awaiting_approval")).toMatchObject({ kind: "system", how: "archived by Luna" });
    // The clock's archive at an unanswered gate decides nothing: the machine's.
    const late = draft();
    late.approvals = [gate("awaiting_answers", t(5), null)];
    expect(archived(late, { archiveReason: "no_answer" }, "awaiting_answers")).toMatchObject({ kind: "system", how: "archived by Luna" });
  });
});

describe("the place in the queue", () => {
  it("is on the open wait for a slot only, null on the ones that are over and on the holds", () => {
    const w = world();
    w.events.push(event(t(1501), "slot.waited", { stage: "implementing", reason: "full" }));
    const entries = journeyOf(w).stages.flatMap((s) => s.entries);
    expect(entries.filter((e) => e.kind === "waiting_for_start").map((e) => e.queuePosition)).toEqual([null, null]);
    expect(entries.find((e) => e.kind === "queued")).toMatchObject({ queuePosition: null });
    const open = world();
    open.events = open.events.filter((e) => e.kind !== "stage.started" || e.payload.stage !== "implementing");
    open.runs = open.runs.filter((r) => r.id !== "r2");
    open.queuePosition = 2;
    const waiting = journeyOf(open).stages.flatMap((s) => s.entries).filter((e) => e.kind === "waiting_for_start");
    expect(waiting.at(-1)).toMatchObject({ text: expect.stringContaining("so far"), queuePosition: 2 });
    expect(waiting.slice(0, -1).every((e) => e.queuePosition === null)).toBe(true);
  });

  it("is said in the stage's line while the card waits", () => {
    const open = world();
    open.events = open.events.filter((e) => e.kind !== "stage.started" || e.payload.stage !== "implementing");
    open.runs = open.runs.filter((r) => r.id !== "r2");
    open.queuePosition = 2;
    expect(journeyOf(open).stages.at(-1)!.summary).toBe("waiting 18h 18m for a free slot, 2nd in the queue");
  });
});

describe("the entries of a journey", () => {
  const all = (j: ReturnType<typeof journeyOf>) => j.stages.flatMap((s) => s.entries);

  it("hold one entry for every event, none lost, and a kind the page does not know is `other`", () => {
    const w = world();
    const j = journeyOf(w);
    const ids = all(j).map((e) => e.id);
    for (const e of w.events) expect(ids).toContain(`e${e.id}`);
    expect(new Set(ids).size).toBe(ids.length);
    expect(all(j).find((e) => e.id === `e${w.events.find((x) => x.kind === "build.something_new")!.id}`)).toMatchObject({ kind: "other", text: "Build something new" });
  });

  it("say it in the page's words, as the design draws the stages", () => {
    const j = journeyOf(world());
    const by = (kind: string) => all(j).filter((e) => e.kind === kind);
    expect(by("captured")[0]).toMatchObject({ text: "Captured from the notch: Hook state hardening", actor: { kind: "person" } });
    expect(by("linked_jira")[0]!.text).toBe("Linked to Jira PLAT-412");
    expect(by("run_started").map((e) => e.text)).toEqual(["Started run 1 · Claude Code triages the ticket", "Started run 2 · Claude Code builds the change · claude-opus-5-5 · High"]);
    expect(by("wrote_plan")[0]).toMatchObject({ text: "Wrote 4 acceptance criteria, an estimate of 3h, labels hooks and notch", actor: { kind: "agent", name: "Claude Code", engine: "claude:opus" } });
    expect(by("question_asked")[0]).toMatchObject({ text: 'Asked: "Should a Stop count as Finished?"', quote: "Should a Stop count as Finished?" });
    expect(by("answered")[0]).toMatchObject({ text: 'Answered: "No, show it as waiting"', actor: { kind: "person", name: "you" } });
    expect(by("plan_ready").map((e) => e.text)).toEqual(["Plan ready for your approval", "Plan ready for your approval"]);
    expect(by("sent_back")[0]).toMatchObject({ text: "Sent the plan back", quote: "Cover SessionEnd too", tone: "back" });
    expect(by("approved")[0]).toMatchObject({ text: "Approved the plan", tone: "normal" });
    expect(by("comment")[0]).toMatchObject({ text: "Commented", quote: "Looks right to me" });
  });

  it("show each wait on you, and the wait for a slot, as a band with its time", () => {
    const j = journeyOf(world());
    const waits = all(j).filter((e) => e.kind === "waiting_on_you");
    expect(waits.map((e) => [e.text, e.waitMs, e.tone])).toEqual([
      ["Waiting on you · 2h", 120 * 60_000, "waiting"],
      ["Waiting on you · 2h", 120 * 60_000, "waiting"],
      ["Waiting on you · 1h 40m", 100 * 60_000, "waiting"],
    ]);
    expect(all(j).filter((e) => e.kind === "waiting_for_start").map((e) => [e.text, e.waitMs])).toEqual([["Waited for a free slot · 1m", 60_000], ["Waited for a free slot · 18h", 1080 * 60_000]]);
    // The band follows the question that opened it.
    const order = all(j).map((e) => e.kind);
    expect(order.indexOf("waiting_on_you")).toBe(order.indexOf("question_asked") + 1);
  });

  it("keep an open wait counting to now, and a failed run's error as the quote", () => {
    const w = world();
    w.events.push(event(t(1512), "stage.finished", { stage: "implementing", status: "failed", outcome: "fail", error: "the container never started" }, "r2"));
    w.approvals.push(gate("awaiting_ship", t(1510), null));
    const entries = all(journeyOf(w));
    expect(entries.find((e) => e.kind === "waiting_on_you" && e.text.endsWith("so far"))).toMatchObject({ waitMs: 8 * 60_000 });
    expect(entries.find((e) => e.kind === "run_finished")).toMatchObject({ text: "Run 2 failed", quote: "the container never started" });
  });
});

describe("a page of the timeline", () => {
  it("is the current stage in the stages view, and every stage's entries in the everything view", () => {
    const j = journeyOf(world());
    const stages = pageOf(j, { view: "stages", before: null, limit: 100 }).stages;
    expect(stages.slice(0, -1).every((s) => s.entries === undefined)).toBe(true);
    expect(stages.at(-1)!.entries!.map((e) => e.kind)).toEqual(expect.arrayContaining(["run_started", "other"]));
    const everything = pageOf(j, { view: "everything", before: null, limit: 100 }).stages;
    expect(everything.every((s) => s.entries !== undefined)).toBe(true);
  });

  it("walks back from the newest entries with a cursor, each entry once, in the order of the whole", () => {
    const j = journeyOf(world());
    const whole = pageOf(j, { view: "everything", before: null, limit: 1000 }).stages.flatMap((s) => s.entries!).map((e) => e.id);
    const seen: string[][] = [];
    let before = null as ReturnType<typeof pageOf>["nextCursor"];
    do {
      const page = pageOf(j, { view: "everything", before, limit: 7 });
      seen.unshift(page.stages.flatMap((s) => s.entries ?? []).map((e) => e.id));
      before = page.nextCursor;
    } while (before);
    expect(seen.flat()).toEqual(whole);
    expect(seen.length).toBe(Math.ceil(whole.length / 7));
    expect(pageOf(j, { view: "everything", before: null, limit: 1000 }).nextCursor).toBeNull();
  });
});

describe("a duration", () => {
  it("reads as the page does", () => {
    expect([duration(30_000), duration(45 * 60_000), duration(80 * 60_000), duration(18 * 3_600_000), duration(25 * 3_600_000)]).toEqual(["30s", "45m", "1h 20m", "18h", "1d 1h"]);
  });
});

const total = (j: ReturnType<typeof journeyOf>) => j.totals.agentsMs + j.totals.onYouMs + j.totals.waitingForStartMs + j.totals.notTriagedMs;
const entryIds = (j: ReturnType<typeof journeyOf>) => j.stages.flatMap((s) => (s.entries ?? []).map((e) => e.id));

describe("a card waiting for a slot", () => {
  it("counts the time since it entered a running state as waiting for a start, until the run starts", () => {
    id = 0;
    const input: TimelineInput = {
      task: { state: "implementing", createdAt: t(0), stateSince: t(10), updatedAt: t(10), source: { kind: "luna", by: "person" }, jira: null },
      events: [event(t(0), "task.created", { title: "x" }), move(t(10), "draft", "implementing", "start")],
      approvals: [],
      runs: [],
      comments: [],
      now: t(40),
      limitMs: null,
      queuePosition: null,
      plan: { estimateMinutes: null, labels: [] },
    };
    const j = journeyOf(input);
    expect(j.totals).toMatchObject({ agentsMs: 0, waitingForStartMs: 30 * 60_000, notTriagedMs: 10 * 60_000, wallMs: 40 * 60_000 });
    const band = j.stages.flatMap((s) => s.entries ?? []).find((e) => e.kind === "waiting_for_start");
    expect(band).toMatchObject({ text: "Waiting for a free slot · 30m so far", waitMs: 30 * 60_000, tone: "waiting" });
  });
});

describe("the design's own example: a plan sent back and revised", () => {
  it("is one Triage row and one Plan row, the send-back an entry of tone back, and not a move back", () => {
    id = 0;
    const events = [
      event(t(0), "task.created", { title: "Hook state hardening" }),
      move(t(28), "draft", "triage", "start"),
      event(t(29), "stage.started", { stage: "triage", attempt: 1 }, "r1"),
      move(t(47), "triage", "awaiting_answers", "stage_done"),
      move(t(127), "awaiting_answers", "triage", "answered"),
      move(t(150), "triage", "awaiting_approval", "stage_done"),
      move(t(300), "awaiting_approval", "triage", "sent_back", { reason: "Cover SessionEnd too" }),
      event(t(301), "stage.started", { stage: "triage", attempt: 2 }, "r2"),
      move(t(320), "triage", "awaiting_approval", "stage_done"),
      move(t(420), "awaiting_approval", "implementing", "approved"),
    ];
    const j = journeyOf({
      task: { state: "implementing", createdAt: t(0), stateSince: t(420), updatedAt: t(420), source: { kind: "notch", ref: "LUNA-45", id: "x" }, jira: null },
      events,
      approvals: [gate("awaiting_approval", t(150), t(300), { decision: "sent_back", reason: "Cover SessionEnd too" }), gate("awaiting_approval", t(320), t(420))],
      runs: [run("r1", "triage", t(29), t(47)), run("r2", "triage", t(301), t(320))],
      comments: [],
      now: t(430),
      limitMs: null,
      queuePosition: null,
      plan: { estimateMinutes: null, labels: [] },
    });
    expect(j.stages.map((s) => s.stage)).toEqual(["Intake", "Triage", "Plan", "Build"]);
    expect(j.movesBack).toBe(0);
    const plan = j.stages[2]!;
    expect(plan.entries!.map((e) => e.kind)).toEqual(expect.arrayContaining(["sent_back", "plan_ready"]));
    expect(plan.entries!.find((e) => e.kind === "sent_back")).toMatchObject({ tone: "back", quote: "Cover SessionEnd too" });
    expect(j.stages[1]!.entries!.map((e) => e.kind)).toEqual(expect.arrayContaining(["question_asked", "answered"]));
    expect(total(j)).toBe(j.totals.wallMs);
  });
});

describe("a journey the log tells badly", () => {
  const base = (events: EventRow[], state: TaskState = "implementing", now = t(100)): TimelineInput => ({
    task: { state, createdAt: t(10), stateSince: t(50), updatedAt: t(50), source: { kind: "luna", by: "person" }, jira: null },
    events,
    approvals: [],
    runs: [],
    comments: [],
    now,
    limitMs: null,
    queuePosition: null,
    plan: { estimateMinutes: null, labels: [] },
  });

  it("never throws on a state the board has no column for, or a transition with nothing in it, and shows them as entries", () => {
    id = 0;
    const j = journeyOf(base([event(t(10), "task.created", {}), move(t(20), "draft", "triage", "start"), move(t(30), "triage", "a_state_from_the_future" as TaskState, "stage_done"), event(t(31), "transition", {}), move(t(40), "a_state_from_the_future" as TaskState, "implementing", "stage_done")]));
    expect(j.stages.every((s) => s.stage !== undefined)).toBe(true);
    expect(j.movesBack).toBe(0);
    expect(total(j)).toBe(j.totals.wallMs);
    expect(entryIds(j).filter((x) => x.startsWith("e"))).toHaveLength(5);
  });

  it("does not count an archived stretch as the card's time, shows Done only while the card is over, and picks up again when it is restored", () => {
    id = 0;
    const events = [event(t(10), "task.created", {}), move(t(20), "draft", "implementing", "start"), event(t(21), "stage.started", { stage: "implementing", attempt: 1 }), move(t(30), "implementing", "archived", "archive", { archiveReason: "sla_expired" }), move(t(60), "archived", "draft", "approved"), move(t(70), "draft", "implementing", "start"), event(t(71), "stage.started", { stage: "implementing", attempt: 2 })];
    const restored = journeyOf(base(events, "implementing", t(100)));
    expect(restored.stages.map((s) => s.stage)).not.toContain("Done");
    expect(restored.totals.wallMs).toBe((100 - 10 - 30) * 60_000);
    expect(total(restored)).toBe(restored.totals.wallMs);
    expect(restored.movesBack).toBe(0);
    const over = journeyOf(base(events.slice(0, 4), "archived", t(100)));
    expect(over.stages.at(-1)).toMatchObject({ stage: "Done", durationMs: 0, current: false });
    expect(over.totals.wallMs).toBe(20 * 60_000);
  });
});

/** A small deterministic random. */
const random = (seed: number) => () => ((seed = (seed * 1664525 + 1013904223) % 4294967296) / 4294967296);

describe("the partition of the wall clock, whatever order the log is in", () => {
  it("is exact for out-of-order, duplicated and before-created timestamps: no negative time, no entry in two stages, four totals that add up", () => {
    const rand = random(7);
    const states: TaskState[] = ["draft", "triage", "awaiting_answers", "awaiting_approval", "test_design", "implementing", "verifying", "escalated", "awaiting_ship", "paused_rate_limit", "in_session", "closed", "archived"];
    for (let round = 0; round < 300; round++) {
      id = 0;
      const events: EventRow[] = [event(t(5), "task.created", { title: "x" })];
      const approvals: ApprovalRow[] = [];
      let at = 5;
      for (let i = 0; i < 1 + Math.floor(rand() * 10); i++) {
        at += Math.floor(rand() * 40) - 8;
        const to = states[Math.floor(rand() * states.length)]!;
        events.push(move(t(Math.max(-30, at)), states[Math.floor(rand() * states.length)]!, to, ["stage_done", "approved", "sent_back", "archive", "start"][Math.floor(rand() * 5)]!));
        if (rand() < 0.3) events.push(event(t(Math.max(-30, at)), "stage.started", { stage: to, attempt: 1 }));
        if (rand() < 0.3) events.push(events.at(-1)!);
        if (rand() < 0.3) approvals.push(gate("awaiting_approval", t(at - 5), rand() < 0.5 ? null : t(at + 5)));
      }
      const shuffled = [...events].sort(() => rand() - 0.5);
      const last = events.filter((e) => e.kind === "transition").at(-1);
      const state = (last?.payload.to ?? "draft") as TaskState;
      const j = journeyOf({ task: { state, createdAt: t(5), stateSince: t(Math.max(at, 5)), updatedAt: t(Math.max(at, 5)), source: null, jira: null }, events: shuffled, approvals, runs: [], comments: [], now: t(Math.floor(rand() * 200) - 20), limitMs: null, queuePosition: null, plan: { estimateMinutes: null, labels: [] } });
      expect(total(j), `round ${round}`).toBe(j.totals.wallMs);
      for (const v of [j.totals.agentsMs, j.totals.onYouMs, j.totals.waitingForStartMs, j.totals.notTriagedMs, j.totals.wallMs]) expect(v).toBeGreaterThanOrEqual(0);
      let previousEnd = -Infinity;
      for (const s of j.stages) {
        expect(s.durationMs).toBeGreaterThanOrEqual(0);
        expect(s.waitingOnYouMs).toBeLessThanOrEqual(s.durationMs);
        expect(Date.parse(s.start)).toBeGreaterThanOrEqual(previousEnd);
        previousEnd = Date.parse(s.start) + s.durationMs;
      }
      const ids = entryIds(j);
      expect(new Set(ids).size, `round ${round}`).toBe(ids.length);
    }
  });
});

describe("the entries, in the design's words", () => {
  it("shows a person's accept or dismiss of triage's suggestion, and says the comments since the plan", () => {
    const w = world();
    w.events.push(event(t(1520), "record.suggestion_accepted", { fields: ["estimateMinutes", "labels"], version: 1 }), event(t(1521), "record.suggestion_dismissed", { fields: [], version: 1 }));
    w.comments = [...w.comments, { id: "c2", taskId: "t", author: "person", name: null, body: "one more thing", kind: "note", at: t(450).toISOString(), seq: 2 }, { id: "c3", taskId: "t", author: "machine", name: null, body: "x", kind: "status", at: t(451).toISOString(), seq: 3 }];
    expect(journeyOf(w).stages.find((s) => s.stage === "Plan")?.summary ?? "").not.toContain("since this plan");
    w.approvals[2] = { ...w.approvals[2]!, decision: null, decidedAt: null };
    const j = journeyOf(w);
    const entries = j.stages.flatMap((s) => s.entries ?? []);
    expect(entries.find((e) => e.kind === "suggestion" && e.text.startsWith("Accepted"))).toMatchObject({ actor: { kind: "person" }, text: "Accepted the suggested hours and labels" });
    expect(entries.find((e) => e.kind === "suggestion" && e.text.startsWith("Dismissed"))).toMatchObject({ actor: { kind: "person" }, text: "Dismissed the suggestion" });
    expect(j.stages.find((s) => s.stage === "Plan")?.summary).toContain("2 comments since this plan");
  });

  it("says what a revised plan changed, from the planner's own note and from a person's edit", () => {
    const w = world();
    w.events.push(
      event(t(1520), "plan.edited", { fields: ["brief", "rollback"] }),
      event(t(1521), "stage.finished", { stage: "test_design", status: "passed", outcome: "pass", detail: { slices: [{}, {}], cases: [{}], changed: "added the subtask Release on SessionEnd" } }, "r3"),
    );
    w.runs.push(run("r3", "test_design", t(1519), t(1521)));
    w.events.splice(0, w.events.length, ...[...w.events].sort((a, b) => a.at.getTime() - b.at.getTime()));
    const entries = journeyOf(w).stages.flatMap((s) => s.entries ?? []);
    expect(entries.find((e) => e.kind === "plan_revised" && e.actor.kind === "person")?.text).toBe("Revised the plan: brief, rollback");
    expect(entries.find((e) => e.kind === "plan_revised" && e.actor.kind === "agent")?.text).toBe("Revised the plan: added the subtask Release on SessionEnd");
  });

  it("says a queue wait as Waited for a free slot with its time", () => {
    const j = journeyOf(world());
    expect(j.stages.flatMap((s) => s.entries ?? []).filter((e) => e.kind === "waiting_for_start").map((e) => e.text)).toEqual(["Waited for a free slot · 1m", "Waited for a free slot · 18h"]);
  });
});
