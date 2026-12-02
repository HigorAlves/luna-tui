import type { TaskState } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { duration, journeyOf, pageOf, type TimelineInput } from "./task-timeline.ts";
import type { ApprovalRow, EventRow, StageRunRow } from "./task.ts";

/** Minutes after Tuesday 09:00. */
const t = (minutes: number, seconds = 0) => new Date(Date.UTC(2026, 11, 1, 9, minutes, seconds));
let id = 0;
const event = (at: Date, kind: string, payload: Record<string, unknown> = {}, stageRunId: string | null = null): EventRow => ({ id: String(++id), taskId: "t", stageRunId, kind, payload, at });
const move = (at: Date, from: TaskState, to: TaskState, name: string, more: Record<string, unknown> = {}) => event(at, "transition", { event: name, from, to, ...more });
const run = (runId: string, stage: TaskState, start: Date, end: Date | null, over: Partial<StageRunRow> = {}): StageRunRow =>
  ({ id: runId, taskId: "t", stage, attempt: 1, status: "passed", outcome: "pass", costUsd: null, turns: null, cases: null, engine: "claude:opus", modelId: null, effort: null, startedAt: start, endedAt: end, ...over }) as StageRunRow;
const gate = (kind: TaskState, createdAt: Date, decidedAt: Date | null, over: Partial<ApprovalRow> = {}): ApprovalRow => ({ id: `g${++id}`, taskId: "t", kind, requested: {}, decision: decidedAt ? "approved" : null, reason: null, response: null, createdAt, decidedAt, ...over });

/** The task of the design: captured at 09:12 (here 00), triaged with a question and a sent-back plan, approved, queued overnight, then building. */
type World = TimelineInput & { events: EventRow[]; approvals: ApprovalRow[] };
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
      gate("awaiting_approval", t(180), t(300), { decision: "sent_back", reason: "Cover SessionEnd too" }),
      gate("awaiting_approval", t(320), t(420)),
    ],
    runs: [run("r1", "triage", t(29), t(46)), run("r2", "implementing", t(1500), null, { status: "running", effort: "high" })],
    comments: [{ id: "c1", taskId: "t", author: "person", name: null, body: "Looks right to me", kind: "note", at: t(500).toISOString(), seq: 1 }],
    now: t(1518),
    limitMs: 4 * 3_600_000,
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
    expect(j.stages.map((s) => s.stage)).toEqual(["Intake", "Triage", "Plan", "Triage", "Plan", "Build"]);
    const [intake, triage, , , , build] = j.stages;
    expect(intake).toMatchObject({ start: t(0).toISOString(), end: t(28).toISOString(), durationMs: 28 * 60_000, current: false, by: { kind: "person", name: "you" }, limitMs: null });
    expect(triage).toMatchObject({ by: { kind: "person", name: "you" }, waitingOnYouMs: 120 * 60_000 });
    expect(j.stages[2]).toMatchObject({ stage: "Plan", by: { kind: "agent", name: "Claude Code" }, waitingOnYouMs: 120 * 60_000 });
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
    expect(by("run_started").map((e) => e.text)).toEqual(["Started run 1 · Claude Code triages the ticket", "Started run 2 · Claude Code builds the change · High"]);
    expect(by("wrote_plan")[0]).toMatchObject({ text: "Wrote 4 acceptance criteria", actor: { kind: "agent", name: "Claude Code", engine: "claude:opus" } });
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
