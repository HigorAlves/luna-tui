import { COLUMNS, type Column, TaskRoute, TaskState, columnOf } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { type BoardFacts, type MoveCommand, actionsOf, moveOf, movesOf } from "../board-moves.ts";
import { NO_RETRIES, TransitionError, transition } from "../transition.ts";

const facts = (state: TaskState, over: Partial<BoardFacts> = {}): BoardFacts => ({ state, route: "feature", resumeTo: null, queued: false, handoffPending: false, session: null, gate: null, worktree: false, branch: false, merged: false, ...over });
const gate = (state: TaskState, requested: Record<string, unknown> = {}) => ({ id: "g1", state, requested });
const legal = (f: BoardFacts): Column[] => movesOf(f).filter((m) => m.allowed).map((m) => m.to);
const action = (f: BoardFacts, id: string) => actionsOf(f).find((a) => a.id === id)!;

const CANCEL = "This cancels the ticket: it is archived and stays in Done.";
const INTAKE_ONLY = "Moves happen in Intake only.";

/** What a gate may have asked: the plan's, triage's own outcomes, a split, the release question, the setup's kinds, an auto clock and a ceiling. */
const ASKED: Array<Record<string, unknown>> = [{}, { outcome: "conversation" }, { outcome: "archive" }, { outcome: "split" }, { outcome: "split_failed" }, { gate: "ship_approval" }, { kind: "context" }, { kind: "dedup" }, { auto: { at: "x", held: false } }, { taskCeiling: { spentUsd: 2, ceilingUsd: 2 } }];
const RESUME: Array<TaskState | null> = [null, "verifying", "test_design", "shipping", "triage"];

/** Every card the rules can be shown: each state, route, gate (or none), resume stage, queue and session. */
function* everyCard(): Generator<BoardFacts> {
  for (const state of TaskState.options)
    for (const route of TaskRoute.options)
      for (const requested of [null, ...ASKED])
        for (const resumeTo of RESUME)
          for (const queued of [false, true]) {
            const session = state === "in_session" ? { stage: "Verify" as const } : null;
            yield facts(state, { route, resumeTo, queued, session, gate: requested ? gate(state, requested) : null });
          }
}

// Built once: each of the three walks below reads every card.
const CARDS = [...everyCard()];
const labelOf = (f: BoardFacts) => `${f.state}/${f.route}/${JSON.stringify(f.gate?.requested ?? null)}/${f.resumeTo}/${f.queued ? "queued" : "free"}`;

/** A draft's moves, by route: the start where the route enters (when that is past Intake), and the cancel. */
const DRAFT_MOVES: Record<TaskRoute, Partial<Record<Column, MoveCommand>>> = {
  feature: { Triage: { kind: "start" }, Done: { kind: "cancel" } },
  setup: { Done: { kind: "cancel" } },
  config: { Done: { kind: "cancel" } },
  ci_fix: { Verify: { kind: "start" }, Done: { kind: "cancel" } },
  review: { Verify: { kind: "start" }, Done: { kind: "cancel" } },
  address: { Build: { kind: "start" }, Done: { kind: "cancel" } },
};

describe("a move on the board", () => {
  it("names every column once, and is allowed exactly when it gives no reason", () => {
    // The walk collects its failures: one expect per card costs seconds over this many cards.
    const problems: string[] = [];
    for (const f of CARDS) {
      const at = labelOf(f);
      const moves = movesOf(f);
      if (moves.map((m) => m.to).join() !== [...COLUMNS].join()) problems.push(`${at}: columns are ${moves.map((m) => m.to).join()}`);
      for (const m of moves) {
        if (m.allowed !== (m.reason === null)) problems.push(`${at} → ${m.to}: allowed ${m.allowed} with reason ${m.reason}`);
        if (m.allowed !== (m.command !== null)) problems.push(`${at} → ${m.to}: allowed ${m.allowed} with command ${JSON.stringify(m.command)}`);
        if (!m.allowed && !(m.reason!.length > 5)) problems.push(`${at} → ${m.to}: reason too short`);
      }
      for (const a of actionsOf(f)) if (a.allowed !== (a.reason === null)) problems.push(`${at} action ${a.id}: allowed ${a.allowed} with reason ${a.reason}`);
    }
    expect(problems).toEqual([]);
  });

  it("moves only a draft that waits for no slot: every state × route × column, with any gate", () => {
    const problems: string[] = [];
    for (const f of CARDS) {
      const expected = f.state === "draft" && !f.queued ? DRAFT_MOVES[f.route] : {};
      for (const to of COLUMNS) {
        const move = moveOf(f, to);
        const want = expected[to];
        const at = `${labelOf(f)} → ${to}`;
        if (JSON.stringify(move.command) !== JSON.stringify(want ?? null)) problems.push(`${at}: command ${JSON.stringify(move.command)}`);
        const confirm = want?.kind === "cancel" ? CANCEL : null;
        if (move.confirm !== confirm) problems.push(`${at}: confirm ${JSON.stringify(move.confirm)}`);
      }
    }
    expect(problems).toEqual([]);
  });

  it("starts a feature draft in Triage, and cancels any draft in Done after its sentence", () => {
    expect(legal(facts("draft"))).toEqual(["Triage", "Done"]);
    expect(moveOf(facts("draft"), "Triage")).toEqual({ to: "Triage", allowed: true, reason: null, confirm: null, command: { kind: "start" } });
    expect(moveOf(facts("draft"), "Done")).toEqual({ to: "Done", allowed: true, reason: null, confirm: CANCEL, command: { kind: "cancel" } });
    expect(legal(facts("draft", { route: "setup" }))).toEqual(["Done"]);
    expect(legal(facts("draft", { route: "config" }))).toEqual(["Done"]);
  });

  it("moves no draft that waits for a slot or whose hand-off is not yet started", () => {
    for (const route of TaskRoute.options) {
      expect(legal(facts("draft", { route, queued: true })), route).toEqual([]);
      expect(legal(facts("draft", { route, handoffPending: true })), route).toEqual([]);
    }
    expect(moveOf(facts("draft", { handoffPending: true }), "Done").reason).toBe("The ticket is being handed to the pipeline.");
    expect(legal(facts("draft", { handoffPending: false }))).toEqual(["Triage", "Done"]);
  });

  it("says where a draft goes instead", () => {
    expect(moveOf(facts("draft"), "Intake").reason).toBe("The ticket is already in Intake.");
    for (const to of ["Plan", "Build", "Verify", "Evidence", "Ship"] as const) expect(moveOf(facts("draft"), to).reason).toBe("A draft moves to Triage to start, or to Done to cancel.");
    expect(moveOf(facts("draft", { route: "review" }), "Triage").reason).toBe("A draft moves to Verify to start, or to Done to cancel.");
    expect(moveOf(facts("draft", { route: "setup" }), "Triage").reason).toBe("Start it in the ticket, or move it to Done to cancel.");
    expect(moveOf(facts("draft", { route: "config" }), "Triage").reason).toBe("A draft with no stage to start moves only to Done, to cancel.");
    expect(moveOf(facts("draft", { queued: true }), "Done").reason).toBe("The ticket waits for a free slot.");
  });

  it("refuses every other drag with the reason, and points to the ticket for a gate", () => {
    const why = (f: BoardFacts, to: Column = "Done") => moveOf(f, to).reason;
    expect(why(facts("awaiting_approval", { gate: gate("awaiting_approval") }), "Build")).toBe(`${INTAKE_ONLY} Approve or send it back in the ticket.`);
    expect(why(facts("awaiting_design", { gate: gate("awaiting_design") }), "Build")).toBe(`${INTAKE_ONLY} Approve or send it back in the ticket.`);
    expect(why(facts("awaiting_ship", { gate: gate("awaiting_ship") }), "Evidence")).toBe(`${INTAKE_ONLY} Approve or send it back in the ticket.`);
    expect(why(facts("awaiting_ship", { gate: gate("awaiting_ship", { gate: "ship_approval" }) }))).toBe(`${INTAKE_ONLY} Approve or reject the release in the ticket.`);
    expect(why(facts("awaiting_approval", { gate: gate("awaiting_approval", { outcome: "split" }) }))).toBe(`${INTAKE_ONLY} Answer the split in the ticket.`);
    expect(why(facts("awaiting_answers", { gate: gate("awaiting_answers") }))).toBe(`${INTAKE_ONLY} Answer the open questions in the ticket.`);
    expect(why(facts("awaiting_setup", { gate: gate("awaiting_setup", { kind: "context" }) }))).toBe(`${INTAKE_ONLY} Give the ticket what it misses, in the ticket.`);
    expect(why(facts("awaiting_setup", { gate: gate("awaiting_setup", { kind: "dedup" }) }), "Triage")).toBe(`${INTAKE_ONLY} Answer the setup in the ticket.`);
    expect(why(facts("escalated", { resumeTo: "verifying", gate: gate("escalated") }), "Plan")).toBe(`${INTAKE_ONLY} Answer the escalation in the ticket.`);
    expect(why(facts("implementing"))).toBe(`${INTAKE_ONLY} A stage is running.`);
    expect(why(facts("awaiting_ship"))).toBe(`${INTAKE_ONLY} A stage is running.`);
    expect(why(facts("implementing", { queued: true }), "Verify")).toBe(`${INTAKE_ONLY} The ticket waits for a free slot.`);
    expect(why(facts("paused_rate_limit", { resumeTo: "implementing" }))).toBe(`${INTAKE_ONLY} The ticket is paused until the usage window resets.`);
    expect(why(facts("pr_watch", { route: "review" }))).toBe(`${INTAKE_ONLY} The ticket waits for its pull request to be merged or closed.`);
    expect(why(facts("closed"), "Intake")).toBe("The ticket has ended.");
    expect(why(facts("archived"), "Triage")).toBe("The ticket has ended.");
    expect(why(facts("closed"))).toBe("The ticket is already in Done.");
  });

  it("leaves a session's ticket to the session's own actions", () => {
    const held = facts("in_session", { session: { stage: "Verify" } });
    expect(legal(held)).toEqual([]);
    for (const to of ["Intake", "Triage", "Done"] as const) expect(moveOf(held, to).reason).toBe(`${INTAKE_ONLY} Release, hand off or finish the session in the ticket.`);
    expect(moveOf(held, "Verify").reason).toContain("already");
  });

  it("starts and cancels as the transition table takes them", () => {
    for (const route of TaskRoute.options) {
      const snapshot = { state: "draft" as const, route, resumeTo: null, retries: { ...NO_RETRIES } };
      expect(() => transition(snapshot, { type: "archive", reason: "cancelled" }), route).not.toThrow(TransitionError);
      expect(transition(snapshot, { type: "archive", reason: "cancelled" })).toMatchObject({ state: "archived", archiveReason: "cancelled" });
      expect(columnOf("archived", null)).toBe("Done");
    }
  });
});

describe("what a drag no longer does, a ticket's action does", () => {
  /** The drags the board took before moves were kept to Intake, with the sentence each asked first and whether it took a note, and the action each is now. */
  const ENDS = "This ends the session's hold on the ticket. The session is not stopped.";
  const FORMER: Array<{ f: BoardFacts; was: string; action: string; confirm: string | null; needsReason: boolean }> = [
    { f: facts("in_session", { session: { stage: "Build" } }), was: "→ Intake: release", action: "end_session", confirm: ENDS, needsReason: false },
    { f: facts("in_session", { session: { stage: "Build" } }), was: "→ Triage: hand-off", action: "handoff", confirm: "This gives the ticket to the pipeline, which starts it. The session is not stopped.", needsReason: false },
    { f: facts("in_session", { session: { stage: "Build" } }), was: "→ Done: finish", action: "finish_session", confirm: "This ends the session's hold and closes the ticket.", needsReason: false },
    { f: facts("awaiting_setup", { gate: gate("awaiting_setup", { kind: "dedup" }) }), was: "dedup → Triage: approve", action: "approve", confirm: "This says the ticket is not a duplicate.", needsReason: false },
    { f: facts("awaiting_setup", { gate: gate("awaiting_setup") }), was: "setup → Triage: approve", action: "approve", confirm: "This writes the proposed luna.yaml.", needsReason: false },
    { f: facts("awaiting_setup", { route: "setup", gate: gate("awaiting_setup") }), was: "setup route → Done: approve", action: "approve", confirm: "This writes the proposed luna.yaml and closes the ticket.", needsReason: false },
    { f: facts("awaiting_setup", { route: "config", gate: gate("awaiting_setup") }), was: "config route → Done: approve", action: "approve", confirm: "This writes the proposed luna.yaml and closes the ticket.", needsReason: false },
    { f: facts("awaiting_approval", { gate: gate("awaiting_approval", { outcome: "conversation" }) }), was: "reply → Triage: send back", action: "request_changes", confirm: null, needsReason: true },
    { f: facts("awaiting_approval", { gate: gate("awaiting_approval", { outcome: "conversation" }) }), was: "reply → Done: approve", action: "approve", confirm: "This sends the reply and closes the ticket.", needsReason: false },
    { f: facts("awaiting_approval", { gate: gate("awaiting_approval", { outcome: "archive" }) }), was: "archive → Triage: send back", action: "request_changes", confirm: null, needsReason: true },
    { f: facts("awaiting_approval", { gate: gate("awaiting_approval", { outcome: "archive" }) }), was: "archive → Done: approve", action: "approve", confirm: "This archives the ticket.", needsReason: false },
    { f: facts("awaiting_approval", { gate: gate("awaiting_approval") }), was: "plan → Build: approve", action: "approve", confirm: null, needsReason: false },
    { f: facts("awaiting_test_check", { gate: gate("awaiting_test_check") }), was: "tests → Build: approve", action: "approve", confirm: null, needsReason: false },
    { f: facts("awaiting_design", { gate: gate("awaiting_design") }), was: "design → Build: send back", action: "request_changes", confirm: null, needsReason: true },
    { f: facts("awaiting_ship", { route: "review", gate: gate("awaiting_ship") }), was: "review → Verify: send back", action: "request_changes", confirm: null, needsReason: true },
    { f: facts("awaiting_ship", { gate: gate("awaiting_ship", { gate: "ship_approval" }) }), was: "release → Done: approve", action: "approve", confirm: "This merges the pull request.", needsReason: false },
    { f: facts("awaiting_ship", { gate: gate("awaiting_ship") }), was: "preview → Evidence: send back", action: "request_changes", confirm: null, needsReason: true },
    { f: facts("reviewing_memory", { gate: gate("reviewing_memory") }), was: "memory → Done: approve", action: "approve", confirm: null, needsReason: false },
    { f: facts("escalated", { resumeTo: "verifying", gate: gate("escalated") }), was: "escalation → Plan: send back", action: "request_changes", confirm: null, needsReason: true },
  ];

  it("offers each former drag as an allowed action, with its sentence and its note exactly as the drag had them", () => {
    for (const { f, was, action: id, confirm, needsReason } of FORMER) {
      expect(legal(f), was).toEqual([]);
      expect(action(f, id), was).toMatchObject({ allowed: true, reason: null, confirm, needsReason });
    }
  });

  it("asks for a note only of a send-back, and only when it is allowed", () => {
    const problems: string[] = [];
    for (const f of CARDS) for (const a of actionsOf(f)) if (a.needsReason !== (a.allowed && a.id === "request_changes")) problems.push(`${labelOf(f)}/${a.id}: needsReason ${a.needsReason}`);
    expect(problems).toEqual([]);
  });
});

describe("a ticket's actions", () => {
  it("refuses a session's ticket what would reach it behind the session, and offers the session's own", () => {
    const held = facts("in_session", { session: { stage: null } });
    for (const id of ["start", "approve", "request_changes", "reject", "answer", "abort", "resume", "rewatch", "archive", "delete", "merge", "take_session"]) expect(action(held, id).allowed, id).toBe(false);
    expect(action(held, "start").reason).toContain("session");
    expect(action(held, "end_session")).toMatchObject({ allowed: true, confirm: expect.any(String) });
    expect(action(held, "handoff").allowed).toBe(true);
    expect(action(held, "finish_session")).toMatchObject({ allowed: true, confirm: "This ends the session's hold and closes the ticket." });
  });

  it("offers a session's finish only to a ticket a session holds", () => {
    for (const state of TaskState.options.filter((s) => s !== "in_session")) expect(action(facts(state), "finish_session")).toMatchObject({ allowed: false, reason: "No session works on this ticket." });
  });

  it("offers a session only a feature draft that is not queued", () => {
    expect(action(facts("draft"), "take_session").allowed).toBe(true);
    expect(action(facts("draft", { route: "review" }), "take_session").allowed).toBe(false);
    expect(action(facts("triage", { queued: true }), "take_session").allowed).toBe(false);
    expect(action(facts("draft", { queued: true }), "take_session").allowed).toBe(false);
    expect(action(facts("draft", { handoffPending: true }), "take_session").allowed).toBe(false);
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

describe("the confirmation of a refused action", () => {
  it("is null: only an action that can run asks the person to confirm", () => {
    // Reject is refused with no gate open, and it would ask to archive the ticket if it could run.
    const refused = action(facts("awaiting_approval"), "reject");
    expect(refused.allowed).toBe(false);
    expect(refused.confirm).toBeNull();
    // The same action, allowed on a plan's gate, asks.
    expect(action(facts("awaiting_approval", { gate: gate("awaiting_approval") }), "reject")).toMatchObject({ allowed: true, confirm: "This archives the ticket." });
  });

  it("is null for an action refused because a session holds the ticket", () => {
    const ended = action(facts("in_session", { session: { stage: "Build" } }), "archive");
    expect(ended.allowed).toBe(false);
    expect(ended.confirm).toBeNull();
  });
});
