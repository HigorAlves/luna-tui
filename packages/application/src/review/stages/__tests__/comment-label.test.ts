import { describe, expect, it } from "vitest";

import { labelComment, labelOf } from "../comment-label.ts";
import { verdictOf } from "../pr-review.ts";

describe("the label a posted comment starts with", () => {
  it("names the severity of the finding on that line, so the author sees what blocks the merge", () => {
    expect(labelOf("security")).toBe("[Security]");
    expect(labelOf("bug")).toBe("[Bug]");
    expect(labelOf("api-surface")).toBe("[API]");
    expect(labelOf("test")).toBe("[Test]");
    expect(labelOf("suggestion")).toBe("[Suggestion]");
    expect(labelOf("question")).toBe("[Question]");
    expect(labelOf("nit")).toBe("[Nit]");
  });

  it("calls a compliance finding that blocks a compliance blocker, and any other compliance finding compliance", () => {
    expect(labelOf("security", true)).toBe("[Compliance Blocker]");
    expect(labelOf("bug", true)).toBe("[Compliance Blocker]");
    expect(labelOf("suggestion", true)).toBe("[Compliance]");
    expect(labelOf("question", true)).toBe("[Compliance]");
  });

  it("has no label for a severity it does not know, or for a comment on a line with no finding", () => {
    expect(labelOf("other")).toBeNull();
    expect(labelComment("Wrong total: sums twice.", undefined)).toBe("Wrong total: sums twice.");
  });

  it("goes before the body once: a body that already starts with that label is left as it is", () => {
    expect(labelComment("Wrong total: sums twice.", "bug")).toBe("[Bug] Wrong total: sums twice.");
    expect(labelComment("[Bug] Wrong total: sums twice.", "bug")).toBe("[Bug] Wrong total: sums twice.");
    expect(labelComment("[nit] rename it", "nit")).toBe("[nit] rename it");
    expect(labelComment("Email in the log [GDPR Art. 5]", "security", true)).toBe("[Compliance Blocker] Email in the log [GDPR Art. 5]");
  });
});

describe("the event of a review whose findings are all nits", () => {
  it("approves: a nit does not prevent the merge", () => {
    expect(verdictOf([{ severity: "nit" }])).toBe("approve");
    expect(verdictOf([{ severity: "nit" }, { severity: "nit" }])).toBe("approve");
  });

  it("still comments when anything else is among them, and still requests changes on a blocker", () => {
    expect(verdictOf([{ severity: "nit" }, { severity: "question" }])).toBe("comment");
    expect(verdictOf([{ severity: "nit" }, { severity: "suggestion" }])).toBe("comment");
    expect(verdictOf([{ severity: "nit" }, { severity: "bug" }])).toBe("request_changes");
    expect(verdictOf([])).toBe("approve");
  });
});
