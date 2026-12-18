import { describe, expect, it } from "vitest";

import { NOT_TAUTOLOGICAL_PROBLEM, RIGHT_REASON_PROBLEM, SLICE_NOT_TAUTOLOGICAL, redReviewFix, redReviewLine, redReviewOutcome } from "../red-review.ts";

// DISC-53's S17 and S5: the writer kept both tests unchanged when told only "it asserts its own setup".
const s17 = { id: "S17", title: "only that manager's visible participants", then: "only that manager's visible participants are returned" };
const s5 = { id: "S5", title: "legacy keys are a subset", then: "the legacy keys are a subset of the DTO keys for all 20 operations" };

describe("redReviewLine: what the test writer is told to change", () => {
  it("names the outcome to assert for a test that would pass without the behaviour, and says a status or shape check is not it", () => {
    const line = redReviewLine(s17, NOT_TAUTOLOGICAL_PROBLEM);
    expect(line).toMatch(/^S17: /);
    expect(line).toContain("only that manager's visible participants are returned");
    expect(line).toMatch(/status code|shape/);
    expect(line).not.toMatch(/asserts its own setup/);
  });

  it("says to write the fixture a test reads when it fails on a missing fixture, and keeps the judge's words for any other wrong reason", () => {
    expect(redReviewLine(s5, RIGHT_REASON_PROBLEM, "AssertionError: frozen legacy fixtures exist: expected false to be true")).toMatch(/S5: .*fixture.*write it/i);
    expect(redReviewLine(s5, RIGHT_REASON_PROBLEM, "TypeError: foo is not a function")).toBe("S5: the test fails for a reason other than the missing behaviour. Fix the typo, import, path or fixture that makes it fail.");
  });

  it("falls back to the title, and passes any other problem through", () => {
    expect(redReviewLine({ id: "S1", title: "the cart totals" }, NOT_TAUTOLOGICAL_PROBLEM)).toContain("the cart totals");
    expect(redReviewLine({ id: "S1", title: "t" }, "no red reported")).toBe("S1: no red reported");
  });
});

describe("the writer's split: the machine's fix and the scenario's quoted outcome", () => {
  it("keeps the outcome out of the fix line and gives it as its own quote", () => {
    expect(redReviewFix(s17, NOT_TAUTOLOGICAL_PROBLEM)).not.toContain("visible participants");
    expect(redReviewFix(s17, NOT_TAUTOLOGICAL_PROBLEM)).toContain("Assert the outcome given for S17 below");
    expect(redReviewFix(s17, NOT_TAUTOLOGICAL_PROBLEM)).not.toMatch(/default branch/);
    expect(redReviewOutcome(s17, NOT_TAUTOLOGICAL_PROBLEM)).toBe('S17: "only that manager\'s visible participants are returned"');
    expect(redReviewOutcome(s17, RIGHT_REASON_PROBLEM)).toBeNull();
  });

  it("gives the implementer's slice a text that does not name holdsToday", () => {
    expect(SLICE_NOT_TAUTOLOGICAL).not.toContain("holdsToday");
  });
});

describe("redReviewLine: where the red fails", () => {
  const cart = { id: "S3", title: "the cart totals", then: "the cart total is 3" };

  it("names the line and says to assert only the outcome when the test fails in its setup", () => {
    const line = redReviewLine(cart, RIGHT_REASON_PROBLEM, "TypeError: x", { line: 14, kind: "setup" });
    expect(line).toContain("S3: the test fails at line 14");
    expect(line).toContain("assert only the outcome");
    expect(line).not.toMatch(/typo/);
    expect(redReviewFix(cart, RIGHT_REASON_PROBLEM, "TypeError: x", { line: 14, kind: "setup" })).toContain("line 14");
  });

  it("says to compare the outcome when the test fails on a value check", () => {
    const line = redReviewLine(cart, RIGHT_REASON_PROBLEM, "AssertionError: assert ['legacy'] == ['cart']", { line: 16, kind: "outcome" });
    expect(line).toContain("fails on a value check");
    expect(line).not.toMatch(/Fix the typo/);
  });

  it("keeps the generic line for a TypeError, and for a missing fixture", () => {
    expect(redReviewLine(cart, RIGHT_REASON_PROBLEM, "TypeError: foo is not a function", { line: 15, kind: "action" })).toMatch(/Fix the typo, import, path or fixture/);
    expect(redReviewLine(cart, RIGHT_REASON_PROBLEM, "AssertionError: fixture file missing")).toMatch(/write it/);
  });

  it("gives the outcome for both new cases only", () => {
    expect(redReviewOutcome(cart, RIGHT_REASON_PROBLEM, { line: 14, kind: "setup" })).toBe('S3: "the cart total is 3"');
    expect(redReviewOutcome(cart, RIGHT_REASON_PROBLEM, undefined, "AssertionError: assert 1 == 2")).toBe('S3: "the cart total is 3"');
    expect(redReviewOutcome(cart, RIGHT_REASON_PROBLEM, undefined, "TypeError: x")).toBeNull();
  });
});
