import { describe, expect, it } from "vitest";

import { DIFFICULTY_REDS, strongerVerdict } from "../stronger-engine.ts";

const base = { consecutiveReds: 0, progressed: false, environmental: false, budgetSpent: null } as const;

describe("strongerVerdict: the stronger engine is for difficulty, shown by the ledger", () => {
  it("is warranted when the run made real attempts on a slice and none went green", () => {
    expect(strongerVerdict({ ...base, consecutiveReds: DIFFICULTY_REDS })).toEqual({ warranted: true });
  });

  it("is not warranted with fewer reds than that: an agent that gave up on contradictory tests after one look has shown no difficulty", () => {
    const verdict = strongerVerdict({ ...base, consecutiveReds: DIFFICULTY_REDS - 1 });
    expect(verdict).toMatchObject({ warranted: false });
    expect(verdict.warranted === false && verdict.why).toMatch(/attempt/);
  });

  it("is not warranted when the stop is the time budget and slices were still landing, however many reds ended the ledger", () => {
    const verdict = strongerVerdict({ ...base, budgetSpent: "minutes", progressed: true, consecutiveReds: 5 });
    expect(verdict).toMatchObject({ warranted: false });
    expect(verdict.warranted === false && verdict.why).toMatch(/slices/);
  });

  it("is not warranted when only the minutes budget was reached and no slice was even tried", () => {
    expect(strongerVerdict({ ...base, budgetSpent: "minutes" })).toMatchObject({ warranted: false });
  });

  it("is warranted when a budget ran out on a slice that stayed red after real attempts", () => {
    expect(strongerVerdict({ ...base, budgetSpent: "iterations", consecutiveReds: 4 })).toEqual({ warranted: true });
  });

  it("is never warranted after a run whose failures were the environment's", () => {
    const verdict = strongerVerdict({ ...base, consecutiveReds: 9, environmental: true });
    expect(verdict).toMatchObject({ warranted: false });
    expect(verdict.warranted === false && verdict.why).toMatch(/environment/);
  });
});
