import type { TaskGate, TaskHold } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { boardFactsOf } from "../board-facts.ts";
import type { TaskRow } from "../task.ts";

const row = (over: Record<string, unknown> = {}): TaskRow => ({ state: "draft", route: "feature", resumeTo: null, queued: false, handoff: null, session: null, worktreePath: null, branch: null, source: null, ...over }) as unknown as TaskRow;

describe("boardFactsOf", () => {
  it("reads a bare draft as no worktree, no branch, not merged, not from the notch", () => {
    expect(boardFactsOf(row(), null)).toEqual({ state: "draft", route: "feature", resumeTo: null, queued: false, handoffPending: false, session: null, gate: null, worktree: false, branch: false, merged: false, hold: null, notch: false });
  });

  it("reads a worktree and a branch from their being set, and a hand-off only while it is pending", () => {
    expect(boardFactsOf(row({ worktreePath: "/w/x", branch: "feat/x" }), null)).toMatchObject({ worktree: true, branch: true });
    expect(boardFactsOf(row({ handoff: { branch: null, note: null, at: "t", pending: true } }), null).handoffPending).toBe(true);
    expect(boardFactsOf(row({ handoff: { branch: null, note: null, at: "t", pending: false } }), null).handoffPending).toBe(false);
  });

  it("reads a ticket as merged when its card names the ticket it merged into", () => {
    expect(boardFactsOf(row({ card: { mergedInto: "t-2" } }), null).merged).toBe(true);
    expect(boardFactsOf(row({ card: {} }), null).merged).toBe(false);
  });

  it("reads the notch from the source's kind, and passes the gate and the hold through", () => {
    const gate = { id: "g1", state: "awaiting_approval", requested: {} } as unknown as TaskGate;
    const hold = { kind: "budget", scope: "repo", spentUsd: 2, limitUsd: 1 } as TaskHold;
    const got = boardFactsOf(row({ source: { kind: "notch", ref: "r", id: "i" }, session: { stage: "Build" } }), gate, hold);
    expect(got).toMatchObject({ notch: true, gate, hold, session: { stage: "Build" } });
    expect(boardFactsOf(row({ source: { kind: "github", repo: "acme/app", number: 1, url: "u" } }), null).notch).toBe(false);
  });
});
