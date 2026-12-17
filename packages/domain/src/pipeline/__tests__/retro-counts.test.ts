import { describe, expect, it } from "vitest";

import { countedRecalibration, estLocBias, planMisses } from "../retro-counts.ts";

describe("estLocBias", () => {
  it("divides the actual lines by the estimated lines over the slices that have both", () => {
    expect(estLocBias([{ estLoc: 40, actualLoc: 60 }, { estLoc: 60, actualLoc: 90 }, { estLoc: 100, actualLoc: null }, { estLoc: null, actualLoc: 7 }])).toBe(1.5);
  });
  it("rounds to two decimals", () => {
    expect(estLocBias([{ estLoc: 3, actualLoc: 10 }])).toBe(3.33);
  });
  it("is null when no slice has an estimate above zero or no slice has both numbers", () => {
    expect(estLocBias([])).toBeNull();
    expect(estLocBias([{ estLoc: 0, actualLoc: 5 }])).toBeNull();
    expect(estLocBias([{ estLoc: 10 }, { actualLoc: 10 }])).toBeNull();
  });
});

describe("countedRecalibration", () => {
  const retries = (verify: number, e2e: number, ci: number) => ({ verify, e2e, ci, total: verify + e2e + ci });
  it("gives a row for iterations and for escalations when they are above the predicted zero", () => {
    expect(countedRecalibration({ retries: retries(2, 0, 1), escalations: 1 })).toEqual([
      { dimension: "iterations", predicted: "0", actual: "3", note: "verify 2, e2e 0, ci 1" },
      { dimension: "escalations", predicted: "0", actual: "1", note: "" },
    ]);
  });
  it("gives no row when the machine counted none", () => {
    expect(countedRecalibration({ retries: retries(0, 0, 0), escalations: 0 })).toEqual([]);
  });
});

describe("planMisses", () => {
  it("lists the changed files that no touchpoint names, once each, in order", () => {
    expect(planMisses(["src/a.ts", "./src/b.ts", "src/c.ts", "src/c.ts", "src/d.ts"], ["src/a.ts", "src/b.ts"])).toEqual(["src/c.ts", "src/d.ts"]);
  });
  it("lists every changed file when the plan names none", () => {
    expect(planMisses(["a.ts"], [])).toEqual(["a.ts"]);
  });
  it("keeps at most 50 paths", () => {
    expect(planMisses(Array.from({ length: 80 }, (_, i) => `f${i}.ts`), [])).toHaveLength(50);
  });
});
