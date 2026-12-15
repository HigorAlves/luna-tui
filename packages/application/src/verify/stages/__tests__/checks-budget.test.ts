import { describe, expect, it } from "vitest";

import { checksBudgetOf } from "../verify.ts";

const MINUTE = 60_000;

describe("checksBudgetOf", () => {
  it("is 30 minutes for a small card whose checks say nothing about their length", () => {
    expect(checksBudgetOf([], [{ name: "unit", run: "npm test" }])).toBe(30 * MINUTE);
  });

  it("covers the repository's own declared check minutes with half again as headroom (gatherapi's pytest takes 31 minutes in CI)", () => {
    expect(checksBudgetOf([], [{ name: "ruff", run: "ruff check .", minutes: 1 }, { name: "pytest", run: "pytest", minutes: 40 }])).toBe(Math.round(41 * 1.5) * MINUTE);
  });

  it("keeps the larger of the two", () => {
    expect(checksBudgetOf([], [{ name: "lint", run: "x", minutes: 2 }])).toBe(30 * MINUTE);
  });
});
