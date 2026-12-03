import { describe, expect, it } from "vitest";

import { NO_RETRIES } from "@domain/tasks/transition.ts";
import type { TaskRow } from "@domain/tasks/task.ts";
import { computeSla, endOfDay, gateFactor, parseDuration, slaFlags } from "../sla.ts";

const NOW = new Date("2026-10-28T12:00:00Z");
const task = (over: Partial<TaskRow> = {}): TaskRow => ({
  id: "t1", title: "x", description: "", criteria: [], repoPath: null, source: null, route: "feature", branch: null, worktreePath: null,
  state: "awaiting_approval", retries: { ...NO_RETRIES }, resumeTo: null, reason: null, archiveReason: null, queued: false, queuedAt: null, stateSince: null, idempotencyKey: null, requestHash: null, stages: {}, seq: "1",
  diffAdded: null, diffRemoved: null, testsPassed: null, testsTotal: null, jira: null, classification: null, record: null, evidence: null,
  createdAt: new Date("2026-10-27T12:00:00Z"), updatedAt: NOW, ...over,
});
const defaults = { gate: 3600, cycle: null };

describe("parseDuration", () => {
  it("reads minutes, hours, days, bare seconds and off", () => {
    expect(parseDuration("30m")).toBe(1800);
    expect(parseDuration("4h")).toBe(14_400);
    expect(parseDuration("3d")).toBe(259_200);
    expect(parseDuration("90")).toBe(90);
    expect(parseDuration("off")).toBeNull();
    expect(() => parseDuration("soon", "MACHINE_SLA_GATE")).toThrow(/MACHINE_SLA_GATE must be a duration/);
    expect(() => parseDuration("0h")).toThrow(/positive/);
  });
});

describe("a ticket a session holds (in_session)", () => {
  it("has the cycle clock and Jira's due date, as any open ticket, and no gate or stage clock", () => {
    const sla = computeSla({ task: task({ state: "in_session", jira: { dueAt: "2026-10-30" } as TaskRow["jira"] }), stateSince: new Date("2026-10-27T12:00:00Z"), stageStartedAt: new Date("2026-10-27T12:00:00Z"), targets: { gate: 60, cycle: 60, stage: { in_session: 60 } }, defaults }, NOW);
    expect(sla).toMatchObject({ gate: null, stage: null, cycle: { overdue: true }, jiraDue: { overdue: false } });
  });
});

describe("a PR card watching its PR (pr_watch)", () => {
  it("has no gate, stage or cycle clock: it waits for the PR, not for a person or a run", () => {
    const targets = { gate: 60, cycle: 60, stage: { pr_watch: 60 } };
    expect(computeSla({ task: task({ state: "pr_watch", route: "review" }), stateSince: new Date("2026-10-27T12:00:00Z"), stageStartedAt: null, targets, defaults }, NOW)).toBeNull();
  });
});

describe("computeSla at a state that holds a stage or a gate", () => {
  const since = new Date("2026-10-28T11:30:00Z");
  it("has a gate clock for awaiting_ship only with an open gate", () => {
    const watched = computeSla({ task: task({ state: "awaiting_ship" }), stateSince: since, stageStartedAt: null, targets: null, defaults, gateOpen: false }, NOW);
    expect(watched).toBeNull();
    expect(computeSla({ task: task({ state: "awaiting_ship" }), stateSince: since, stageStartedAt: null, targets: null, defaults }, NOW)).toBeNull();
    const gated = computeSla({ task: task({ state: "awaiting_ship" }), stateSince: since, stageStartedAt: null, targets: null, defaults, gateOpen: true }, NOW);
    expect(gated?.gate).toMatchObject({ state: "awaiting_ship", targetSecs: 3600 });
    expect(computeSla({ task: task({ state: "awaiting_approval" }), stateSince: since, stageStartedAt: null, targets: null, defaults, gateOpen: false }, NOW)?.gate).not.toBeNull();
  });
});

describe("computeSla", () => {
  it("runs the gate clock from the moment the task started waiting, with the repo's target over the machine's", () => {
    const since = new Date("2026-10-28T11:30:00Z");
    const sla = computeSla({ task: task(), stateSince: since, stageStartedAt: null, targets: null, defaults }, NOW);
    expect(sla?.gate).toEqual({ dueAt: "2026-10-28T12:30:00.000Z", overdue: false, targetSecs: 3600, since: since.toISOString(), state: "awaiting_approval" });
    const tight = computeSla({ task: task(), stateSince: since, stageStartedAt: null, targets: { gate: 600 }, defaults }, NOW);
    expect(tight?.gate).toMatchObject({ dueAt: "2026-10-28T11:40:00.000Z", overdue: true, targetSecs: 600 });
    expect(computeSla({ task: task(), stateSince: since, stageStartedAt: null, targets: { gate: null }, defaults }, NOW)).toBeNull();
    expect(computeSla({ task: task({ state: "implementing" }), stateSince: since, stageStartedAt: since, targets: null, defaults }, NOW)).toBeNull();
  });

  it("tightens the gate for a High or Highest Jira priority and relaxes it for Lowest", () => {
    expect(gateFactor("Highest")).toBe(0.5);
    expect(gateFactor("high")).toBe(0.5);
    expect(gateFactor("Lowest")).toBe(2);
    expect(gateFactor("Medium")).toBe(1);
    expect(gateFactor(null)).toBe(1);
    const jira = { key: "PLAT-1", url: "u", issueType: "Bug", status: null, priority: "High", dueAt: null, syncedAt: null, blocked: null };
    const sla = computeSla({ task: task({ jira }), stateSince: new Date("2026-10-28T11:00:00Z"), stageStartedAt: null, targets: null, defaults }, NOW);
    expect(sla?.gate).toMatchObject({ targetSecs: 1800, dueAt: "2026-10-28T11:30:00.000Z", overdue: true });
  });

  it("runs the stage clock only for a running stage the repo named, warning from 80% of the target", () => {
    const started = new Date("2026-10-28T08:40:00Z");
    const targets = { stage: { implementing: 14_400 } };
    const sla = computeSla({ task: task({ state: "implementing" }), stateSince: null, stageStartedAt: started, targets, defaults }, NOW);
    expect(sla?.stage).toEqual({ dueAt: "2026-10-28T12:40:00.000Z", overdue: false, targetSecs: 14_400, since: "2026-10-28T08:40:00.000Z", stage: "implementing", warn: true });
    const fresh = computeSla({ task: task({ state: "implementing" }), stateSince: null, stageStartedAt: new Date("2026-10-28T11:00:00Z"), targets, defaults }, NOW);
    expect(fresh?.stage).toMatchObject({ warn: false, overdue: false, since: "2026-10-28T11:00:00.000Z" });
    // Without the run's own start the clock counts from when the card entered the state.
    expect(computeSla({ task: task({ state: "implementing" }), stateSince: new Date("2026-10-28T10:00:00Z"), stageStartedAt: null, targets, defaults }, NOW)?.stage).toMatchObject({ since: "2026-10-28T10:00:00.000Z" });
    expect(computeSla({ task: task({ state: "verifying" }), stateSince: null, stageStartedAt: started, targets, defaults }, NOW)).toBeNull();
    expect(computeSla({ task: task({ state: "implementing" }), stateSince: null, stageStartedAt: null, targets, defaults }, NOW)).toBeNull();
  });

  it("runs the cycle clock from creation while open, and the Jira due date to the end of its day", () => {
    const jira = { key: "PLAT-1", url: "u", issueType: null, status: null, priority: null, dueAt: "2026-10-27", syncedAt: null, blocked: null };
    const sla = computeSla({ task: task({ state: "implementing", jira }), stateSince: null, stageStartedAt: null, targets: { cycle: 86_400 }, defaults }, NOW);
    expect(sla?.cycle).toEqual({ dueAt: "2026-10-28T12:00:00.000Z", overdue: false, targetSecs: 86_400, since: "2026-10-27T12:00:00.000Z" });
    expect(sla?.jiraDue).toEqual({ dueAt: "2026-10-27T23:59:59.999Z", overdue: true, targetSecs: 43_200, since: "2026-10-27T12:00:00.000Z" });
    expect(computeSla({ task: task({ state: "closed", jira }), stateSince: null, stageStartedAt: null, targets: { cycle: 86_400 }, defaults }, NOW)).toBeNull();
    expect(slaFlags(sla)).toBe("00001");
    expect(slaFlags(null)).toBe("");
  });

  it("ends the Jira due date at 23:59:59 in the site's timezone and counts it from creation or the link, whichever is later", () => {
    const jira = { key: "PLAT-1", url: "u", issueType: null, status: null, priority: null, dueAt: "2026-10-28", syncedAt: null, blocked: null };
    const at = (timeZone: string | null, linkedAt: string | null = null) =>
      computeSla({ task: task({ state: "implementing", jira: { ...jira, timeZone, linkedAt } }), stateSince: null, stageStartedAt: null, targets: null, defaults }, NOW)?.jiraDue;
    // São Paulo is UTC-3: its day ends three hours into the next UTC day. Tokyo (UTC+9) ends before the UTC day does.
    expect(at("America/Sao_Paulo")).toEqual({ dueAt: "2026-10-29T02:59:59.999Z", overdue: false, targetSecs: 140_400, since: "2026-10-27T12:00:00.000Z" });
    expect(at("Asia/Tokyo")).toEqual({ dueAt: "2026-10-28T14:59:59.999Z", overdue: false, targetSecs: 97_200, since: "2026-10-27T12:00:00.000Z" });
    expect(at(null)?.dueAt).toBe("2026-10-28T23:59:59.999Z");
    expect(at("Nowhere/Unknown")?.dueAt).toBe("2026-10-28T23:59:59.999Z");
    // Linked six hours after the ticket was made: the clock's span runs from the link.
    expect(at("Asia/Tokyo", "2026-10-28T06:00:00Z")).toMatchObject({ targetSecs: 32_400, since: "2026-10-28T06:00:00.000Z" });
    expect(at("Asia/Tokyo", "2026-10-27T06:00:00Z")?.targetSecs).toBe(97_200);
    expect(endOfDay("2026-10-28T10:00:00Z", "Asia/Tokyo")?.toISOString()).toBe("2026-10-28T10:00:00.000Z");
    expect(endOfDay("soon", null)).toBeNull();
  });
});
