import { describe, expect, it } from "vitest";

import { defaultDeadline, vulnLane } from "../vuln-triage.ts";

describe("the default deadline", () => {
  it("is the creation date plus the days of the alert's severity", () => {
    expect(defaultDeadline("critical", "2026-11-01T00:00:00Z", "2026-11-16")).toBe("2026-11-08");
    expect(defaultDeadline("high", "2026-11-01T00:00:00Z", "2026-11-16")).toBe("2026-12-01");
    expect(defaultDeadline("medium", "2026-11-01T00:00:00Z", "2026-11-16")).toBe("2027-01-30");
    expect(defaultDeadline("low", "not a date", "2026-11-16")).toBe("2027-05-15");
  });
});

const dep = (over: Partial<Parameters<typeof vulnLane>[0]> = {}) => ({ source: "dependabot" as const, severity: "high" as const, vulnerableRange: ">= 4.0.0, < 4.17.21", patchedVersion: "4.17.21", needsDecision: false, ...over });

describe("the lane of a vulnerability alert", () => {
  it("is fast when the lower bound of the range and the patched version share a major version", () => {
    expect(vulnLane(dep())).toBe("fast");
    expect(vulnLane(dep({ vulnerableRange: ">= v4.2, < 4.17.21" }))).toBe("fast");
    expect(vulnLane(dep({ vulnerableRange: "= 4.1.0", patchedVersion: "4.1.1" }))).toBe("fast");
  });

  it("is full for a major bump, a missing patched version, or a range with no single lower bound", () => {
    expect(vulnLane(dep({ patchedVersion: "5.0.0" }))).toBe("full");
    expect(vulnLane(dep({ patchedVersion: null }))).toBe("full");
    expect(vulnLane(dep({ vulnerableRange: "< 4.17.21" }))).toBe("full");
    expect(vulnLane(dep({ vulnerableRange: ">= 3.0.0, < 3.5.0 || >= 4.0.0, < 4.17.21" }))).toBe("full");
    expect(vulnLane(dep({ vulnerableRange: null }))).toBe("full");
  });

  it("is hold for a critical alert, and for one the model says needs a person's decision", () => {
    expect(vulnLane(dep({ severity: "critical" }))).toBe("hold");
    expect(vulnLane(dep({ needsDecision: true }))).toBe("hold");
  });

  it("is never fast for a code-scanning alert", () => {
    expect(vulnLane(dep({ source: "code_scanning", vulnerableRange: null, patchedVersion: null }))).toBe("full");
    expect(vulnLane(dep({ source: "code_scanning", severity: "critical", vulnerableRange: null, patchedVersion: null }))).toBe("hold");
  });
});
