import { describe, expect, it } from "vitest";

import { runOutcomeOf } from "../run-outcome.ts";

describe("runOutcomeOf", () => {
  it("reads a finished run as passed, needs_you or failed", () => {
    expect(runOutcomeOf("passed", "pass")).toBe("passed");
    expect(runOutcomeOf("passed", "test_change")).toBe("passed");
    expect(runOutcomeOf("passed", "needs_input")).toBe("needs_you");
    expect(runOutcomeOf("failed", "escalated")).toBe("needs_you");
    expect(runOutcomeOf("failed", "fail")).toBe("failed");
  });

  it("gives null for a run that did not finish", () => {
    for (const status of ["running", "paused", "aborted"]) expect(runOutcomeOf(status, null)).toBeNull();
  });
});
