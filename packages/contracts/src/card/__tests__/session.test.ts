import { describe, expect, it } from "vitest";

import { COLUMN_OF, RUNNING, RUN_OR_GATE, SessionReportInput, TERMINAL, TakeSessionInput, TaskSource, TaskState, WAITING_ON_USER, columnOf, waitsOnPerson } from "../../index.ts";

const id = "6e1fb9bd-2a5a-4df0-8ac0-0d0d0f2c7a11";

describe("in_session", () => {
  it("is a state of its own: in none of the sets that mean a stage runs, a person is asked or the card ended", () => {
    expect(TaskState.options).toContain("in_session");
    for (const set of [RUNNING, RUN_OR_GATE, WAITING_ON_USER, TERMINAL]) expect(set.has("in_session")).toBe(false);
    expect(waitsOnPerson("in_session", true)).toBe(false);
  });

  it("is shown where the session says its stage is, and in Build without one", () => {
    expect(COLUMN_OF.in_session).toBe("Build");
    expect(columnOf("in_session", null)).toBe("Build");
    expect(columnOf("in_session", null, { stage: null })).toBe("Build");
    for (const stage of ["Plan", "Build", "Verify", "Evidence", "Ship"] as const) expect(columnOf("in_session", null, { stage })).toBe(stage);
    // Only in_session reads it: a session left on a row in another state moves nothing.
    expect(columnOf("draft", null, { stage: "Ship" })).toBe("Intake");
  });
});

describe("the session bodies", () => {
  it("takes the three agents, and no path", () => {
    expect(TakeSessionInput.parse({ sessionId: id, agent: "codex", client: "luna-notch" })).toEqual({ sessionId: id, agent: "codex", client: "luna-notch" });
    expect(TakeSessionInput.safeParse({ sessionId: id, agent: "cursor", client: "x" }).success).toBe(false);
    expect(TakeSessionInput.safeParse({ sessionId: id, agent: "codex", client: "x", cwd: "/Users/me/app" }).success).toBe(false);
  });

  it("reads a report of any part, with its key", () => {
    expect(SessionReportInput.parse({ sessionId: id, reportKey: "r1", stage: "Ship", pr: { repo: "github.com/acme/app", number: 12 } })).toMatchObject({ pr: { number: 12 } });
    expect(SessionReportInput.safeParse({ sessionId: id }).success).toBe(false);
    expect(SessionReportInput.safeParse({ sessionId: id, reportKey: "r", pr: { repo: "/Users/me/app", number: 1 } }).success).toBe(false);
    expect(SessionReportInput.safeParse({ sessionId: id, reportKey: "r", costUsd: -1 }).success).toBe(false);
  });
});

describe("the luna source", () => {
  it("names who made the ticket", () => {
    expect(TaskSource.parse({ kind: "luna", by: "session" })).toEqual({ kind: "luna", by: "session" });
    expect(TaskSource.safeParse({ kind: "luna", by: "clock" }).success).toBe(false);
  });
});
