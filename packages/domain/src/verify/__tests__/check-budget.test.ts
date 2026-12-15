import { describe, expect, it } from "vitest";

import { checkBudgetMs, checksBudget, rememberDuration } from "../check-budget.ts";

const MINUTE = 60_000;

describe("checkBudgetMs", () => {
  it("is 5 minutes for a check that says nothing and has no history", () => {
    expect(checkBudgetMs({})).toBe(5 * MINUTE);
  });

  it("covers the declared minutes with half again", () => {
    expect(checkBudgetMs({ declaredMinutes: 40 })).toBe(60 * MINUTE);
  });

  it("learns from the last successful runs: twice the slowest", () => {
    expect(checkBudgetMs({ recentMs: [20 * MINUTE, 31 * MINUTE, 25 * MINUTE] })).toBe(62 * MINUTE);
  });

  it("takes the larger of what the repository declares and what it learned", () => {
    expect(checkBudgetMs({ declaredMinutes: 2, recentMs: [10 * MINUTE] })).toBe(20 * MINUTE);
    expect(checkBudgetMs({ declaredMinutes: 50, recentMs: [10 * MINUTE] })).toBe(75 * MINUTE);
  });
});

describe("checksBudget", () => {
  it("adds the checks' budgets, keeps the size rule as a floor, and holds the total to the ceiling", () => {
    expect(checksBudget({ perCheckMs: [5 * MINUTE, 60 * MINUTE], sizeFloorMs: 30 * MINUTE, ceilingMs: 180 * MINUTE })).toEqual({ budgetMs: 65 * MINUTE, capped: false });
    expect(checksBudget({ perCheckMs: [5 * MINUTE], sizeFloorMs: 30 * MINUTE, ceilingMs: 180 * MINUTE })).toEqual({ budgetMs: 30 * MINUTE, capped: false });
    expect(checksBudget({ perCheckMs: [150 * MINUTE, 60 * MINUTE], sizeFloorMs: 30 * MINUTE, ceilingMs: 180 * MINUTE })).toEqual({ budgetMs: 180 * MINUTE, capped: true });
  });
});

describe("rememberDuration", () => {
  it("keeps the last five successful runs of each check", () => {
    let book = {};
    for (const ms of [1, 2, 3, 4, 5, 6]) book = rememberDuration(book, "pytest", ms);
    expect(book).toEqual({ pytest: [2, 3, 4, 5, 6] });
  });
});
