import { describe, expect, it } from "vitest";

import { PR_TARGET_MINUTES, SCOREBOARD_SKIPPED_STAGES, failureCause, prTargetMinutes } from "../scoreboard.ts";

const failed = (error: string | null, outcome: string | null = "escalated") => ({ status: "failed", outcome, error });

describe("failureCause", () => {
  it.each([
    ["the regression sweep failed: 3 tests", "sweep"],
    ["scope check failed: touched a.ts", "scope"],
    ["implementer left uncommitted changes", "uncommitted"],
    ["verifying left uncommitted changes", "uncommitted"],
    ["`pnpm test` failed: exit 1", "check_command"],
    ["git push rejected", "git"],
    ["Reached maximum number of turns (40)", "max_turns"],
    ["OUTPUT_SCHEMA_NOT_FULFILLED: missing field", "schema"],
    ["answer off the schema", "schema"],
    ["no structured output", "schema"],
    ["MODEL_CALL_FAILED: 529", "model_call"],
    ["something new", "other"],
  ])("reads %j as %s", (error, cause) => {
    expect(failureCause(failed(error))).toBe(cause);
  });

  it("calls a Verify run that failed with no error a review that found problems; the same bare failure of another stage stays other", () => {
    expect(failureCause({ ...failed(null, "fail"), stage: "verifying" })).toBe("review_findings");
    expect(failureCause({ ...failed(null, "fail"), stage: "shipping" })).toBe("other");
    expect(failureCause({ ...failed("`pnpm test` failed: exit 1", "fail"), stage: "verifying" })).toBe("check_command");
  });

  it("calls an aborted run aborted, whatever its error", () => {
    expect(failureCause({ status: "aborted", outcome: null, error: "git gone" })).toBe("aborted");
  });

  it("calls an escalation with no error escalated, and any other bare failure other", () => {
    expect(failureCause(failed(null))).toBe("escalated");
    expect(failureCause(failed(null, "fail"))).toBe("other");
  });
});

describe("pull request targets", () => {
  it("sets a target per size and none for XL or an unknown size", () => {
    expect(PR_TARGET_MINUTES).toEqual({ S: 30, M: 120, L: 240 });
    expect(prTargetMinutes("M")).toBe(120);
    expect(prTargetMinutes("XL")).toBeNull();
    expect(prTargetMinutes(null)).toBeNull();
  });

  it("leaves the wait stages out of the scoreboard", () => {
    expect([...SCOREBOARD_SKIPPED_STAGES].sort()).toEqual(["awaiting_ship", "evidence"]);
  });
});
