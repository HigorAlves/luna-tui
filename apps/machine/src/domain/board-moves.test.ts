import { COLUMNS, type Column, TaskRoute, TaskState } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { type BoardFacts, actionsOf, moveOf, movesOf } from "./board-moves.ts";
import { NO_RETRIES, TransitionError, transition } from "./transition.ts";

const facts = (state: TaskState, over: Partial<BoardFacts> = {}): BoardFacts => ({ state, route: "feature", resumeTo: null, queued: false, session: null, gate: null, worktree: false, branch: false, merged: false, ...over });
const gate = (state: TaskState, requested: Record<string, unknown> = {}) => ({ id: "g1", state, requested });
const legal = (f: BoardFacts): Column[] => movesOf(f).filter((m) => m.allowed).map((m) => m.to);
const action = (f: BoardFacts, id: string) => actionsOf(f).find((a) => a.id === id)!;

describe("a move on the board", () => {
  it("names every column once, and is allowed exactly when it gives no reason", () => {
    for (const state of TaskState.options) for (const route of TaskRoute.options) {
      const moves = movesOf(facts(state, { route }));
      expect(moves.map((m) => m.to)).toEqual([...COLUMNS]);
      for (const m of moves) {
        expect(m.allowed).toBe(m.reason === null);
        if (!m.allowed) expect(m.reason!.length).toBeGreaterThan(5);
      }
      for (const a of actionsOf(facts(state, { route }))) expect(a.allowed).toBe(a.reason === null);
    }
  });

  it("starts a draft by a drag to the column it starts in", () => {
    expect(legal(facts("draft"))).toEqual(["Triage"]);
    expect(moveOf(facts("draft"), "Triage").command).toEqual({ kind: "start" });
    expect(legal(facts("draft", { route: "review" }))).toEqual(["Verify"]);
    expect(legal(facts("draft", { route: "address" }))).toEqual(["Build"]);
    expect(legal(facts("draft", { route: "config" }))).toEqual([]);
    expect(moveOf(facts("draft"), "Build").reason).toContain("Triage");
  });

  it("decides the gate that is open", () => {
    expect(moveOf(facts("awaiting_approval", { gate: gate("awaiting_approval") }), "Build").command).toEqual({ kind: "decide", decision: "approved", needsReason: false });
    expect(moveOf(facts("awaiting_design", { gate: gate("awaiting_design") }), "Build").command).toEqual({ kind: "decide", decision: "sent_back", needsReason: true });
    expect(moveOf(facts("awaiting_ship", { gate: gate("awaiting_ship") }), "Evidence").command).toEqual({ kind: "decide", decision: "sent_back", needsReason: true });
    expect(moveOf(facts("awaiting_ship", { gate: gate("awaiting_ship", { gate: "ship_approval" }) }), "Done")).toMatchObject({ allowed: true, confirm: expect.stringContaining("merge") });
    expect(legal(facts("awaiting_ship", { gate: gate("awaiting_ship", { gate: "ship_approval" }) }))).toEqual(["Done"]);
    expect(moveOf(facts("escalated", { resumeTo: "verifying", gate: gate("escalated") }), "Plan").command).toEqual({ kind: "decide", decision: "sent_back", needsReason: true });
    expect(legal(facts("escalated", { resumeTo: "test_design", gate: gate("escalated") }))).toEqual([]);
  });

  it("says which moves need a note, and only those that are allowed and send back", () => {
    const needs = (f: BoardFacts) => movesOf(f).filter((m) => m.needsReason).map((m) => m.to);
    expect(needs(facts("awaiting_design", { gate: gate("awaiting_design") }))).toEqual(["Build"]);
    expect(needs(facts("awaiting_ship", { gate: gate("awaiting_ship") }))).toEqual(["Evidence"]);
    expect(needs(facts("awaiting_approval", { gate: gate("awaiting_approval", { outcome: "conversation" }) }))).toEqual(["Triage"]);
    for (const f of [facts("draft"), facts("implementing"), facts("in_session", { session: { stage: null } }), facts("awaiting_approval", { gate: gate("awaiting_approval") })]) expect(needs(f)).toEqual([]);
    for (const state of TaskState.options) for (const m of movesOf(facts(state, { gate: gate(state) }))) expect(m.needsReason).toBe(m.command?.kind === "decide" && m.command.needsReason);
  });

  it("refuses a split, a question and the context gate: they are answered in the ticket", () => {
    for (const outcome of ["split", "split_failed"]) expect(legal(facts("awaiting_approval", { gate: gate("awaiting_approval", { outcome }) }))).toEqual([]);
    expect(legal(facts("awaiting_answers", { gate: gate("awaiting_answers") }))).toEqual([]);
    expect(legal(facts("awaiting_setup", { gate: gate("awaiting_setup", { kind: "context" }) }))).toEqual([]);
    expect(moveOf(facts("awaiting_setup", { gate: gate("awaiting_setup", { kind: "dedup" }) }), "Triage").confirm).toContain("not a duplicate");
  });

  it("sends triage's own reply or archive with a sentence first, and back to Triage with a note", () => {
    const reply = facts("awaiting_approval", { gate: gate("awaiting_approval", { outcome: "conversation" }) });
    expect(moveOf(reply, "Done")).toMatchObject({ allowed: true, confirm: expect.any(String) });
    expect(moveOf(reply, "Triage").command).toEqual({ kind: "decide", decision: "sent_back", needsReason: true });
    expect(moveOf(reply, "Build").allowed).toBe(false);
  });

  it("moves nothing that a stage is working on, that waits for a window, or that has ended", () => {
    for (const state of ["triage", "implementing", "verifying", "shipping", "paused_rate_limit", "pr_watch", "closed", "archived"] as const) expect(legal(facts(state))).toEqual([]);
    expect(moveOf(facts("implementing", { queued: true }), "Verify").reason).toContain("slot");
    // A watched card holds a stage there, not a gate.
    expect(legal(facts("awaiting_ship"))).toEqual([]);
  });

  it("finishes, releases or hands off a ticket a session holds, each with a sentence first", () => {
    const held = facts("in_session", { session: { stage: "Verify" } });
    expect(legal(held)).toEqual(["Intake", "Triage", "Done"]);
    expect(moveOf(held, "Done")).toMatchObject({ command: { kind: "finish" }, confirm: expect.any(String) });
    expect(moveOf(held, "Intake")).toMatchObject({ command: { kind: "release" }, confirm: expect.any(String) });
    expect(moveOf(held, "Triage")).toMatchObject({ command: { kind: "handoff" }, confirm: expect.any(String) });
    expect(moveOf(held, "Verify").reason).toContain("already");
    expect(moveOf(held, "Build").reason).toContain("session");
  });

  it("only allows a decision the transition table takes, for every state, route and gate", () => {
    const asked = [{}, { outcome: "conversation" }, { outcome: "archive" }, { outcome: "split" }, { gate: "ship_approval" }, { kind: "context" }, { kind: "dedup" }];
    for (const state of TaskState.options) for (const route of TaskRoute.options) for (const requested of asked) for (const resumeTo of [null, "verifying", "test_design", "shipping"] as const) {
      if (requested.gate && (state !== "awaiting_ship" || route === "review")) continue;
      const f = facts(state, { route, resumeTo, gate: gate(state, requested) });
      for (const move of movesOf(f).filter((m) => m.allowed)) {
        const command = move.command!;
        if (command.kind !== "decide") continue;
        const snapshot = { state, route, resumeTo, retries: { ...NO_RETRIES } };
        const shipGate = requested.gate ? { gate: "ship_approval" as const } : {};
        const event = command.decision === "approved" ? ({ type: state === "awaiting_approval" && requested.outcome === "conversation" ? "replied" : "approved", ...shipGate } as never) : ({ type: "sent_back", from: requested.outcome ? "triage" : "plan", note: true, ...shipGate } as never);
        if (state === "awaiting_approval" && requested.outcome === "archive" && command.decision === "approved") continue; // the archive event takes any open card
        expect(() => transition(snapshot, event), `${state}/${route}/${move.to}`).not.toThrow(TransitionError);
      }
    }
  });
});

describe("a ticket's actions", () => {
  it("refuses a session's ticket what would reach it behind the session, and offers the session's own", () => {
    const held = facts("in_session", { session: { stage: null } });
    for (const id of ["start", "approve", "request_changes", "reject", "answer", "abort", "resume", "rewatch", "archive", "delete", "merge", "take_session"]) expect(action(held, id).allowed, id).toBe(false);
    expect(action(held, "start").reason).toContain("session");
    expect(action(held, "end_session")).toMatchObject({ allowed: true, confirm: expect.any(String) });
    expect(action(held, "handoff").allowed).toBe(true);
  });

  it("offers a session only a feature draft that is not queued", () => {
    expect(action(facts("draft"), "take_session").allowed).toBe(true);
    expect(action(facts("draft", { route: "review" }), "take_session").allowed).toBe(false);
    expect(action(facts("triage", { queued: true }), "take_session").allowed).toBe(false);
  });

  it("offers what the open gate takes", () => {
    const plan = facts("awaiting_approval", { gate: gate("awaiting_approval") });
    expect(["approve", "request_changes", "reject"].map((id) => action(plan, id).allowed)).toEqual([true, true, true]);
    const preview = facts("awaiting_ship", { gate: gate("awaiting_ship") });
    expect(action(preview, "reject").allowed).toBe(false);
    const release = facts("awaiting_ship", { gate: gate("awaiting_ship", { gate: "ship_approval" }) });
    expect(["approve", "request_changes", "reject"].map((id) => action(release, id).allowed)).toEqual([true, false, true]);
    expect(action(release, "approve").confirm).toContain("merge");
    const failed = facts("awaiting_approval", { gate: gate("awaiting_approval", { outcome: "split_failed" }) });
    expect(action(failed, "approve").allowed).toBe(false);
  });

  it("offers hold or release by what the escalated gate says of its clock", () => {
    const auto = (held: boolean) => facts("escalated", { resumeTo: "verifying", gate: gate("escalated", { auto: { at: "x", held } }) });
    expect([action(auto(false), "hold").allowed, action(auto(false), "release").allowed]).toEqual([true, false]);
    expect([action(auto(true), "hold").allowed, action(auto(true), "release").allowed]).toEqual([false, true]);
    expect(action(facts("escalated", { gate: gate("escalated") }), "hold").allowed).toBe(false);
  });

  it("offers a raise only for a budget a person sets here: the project's and the day's", () => {
    const hold = (scope: "ticket" | "project" | "day" | "repo") => action(facts("triage", { queued: true, hold: { kind: "budget", scope, spentUsd: 2, limitUsd: 1 } }), "raise");
    expect([hold("project").allowed, hold("day").allowed, hold("ticket").allowed, hold("repo").allowed]).toEqual([true, true, false, false]);
    expect(hold("repo").reason).toContain("luna.yaml");
    expect(action(facts("triage"), "raise").allowed).toBe(false);
  });

  it("says what an approve at the ticket's spent ceiling grants, and nothing at another escalation", () => {
    expect(action(facts("escalated", { resumeTo: "triage", gate: gate("escalated", { taskCeiling: { spentUsd: 2, ceilingUsd: 2 } }) }), "approve").confirm).toContain("ceiling");
    expect(action(facts("escalated", { resumeTo: "triage", gate: gate("escalated") }), "approve").confirm).toBeNull();
  });
});
