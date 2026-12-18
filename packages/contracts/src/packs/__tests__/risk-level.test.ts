import { describe, expect, it } from "vitest";

import { riskLevelOf } from "../packs.ts";

// A score on the wire is 0 to 2; its level is the rounded score plus 1, so 1 to 3.
const at = (blast: number, reversibility: number, data: number) =>
  riskLevelOf({ blast_radius: { score: blast }, reversibility: { score: reversibility }, data_sensitivity: { score: data } });

describe("the plan's risk is the product of the three levels", () => {
  it("riskLevelOf: the product of the three levels, low up to 4, medium 5 to 11, high from 12", () => {
    const rows: [number, number, number, string][] = [
      [0, 0, 0, "low"],
      [1, 0, 0, "low"],
      [1, 1, 0, "low"],
      [0, 0, 2, "low"],
      [2, 1, 0, "medium"],
      [2, 2, 0, "medium"],
      [1, 1, 2, "high"],
      [2, 2, 2, "high"],
      [0.4, 0.4, 0.4, "low"],
      [1.5, 1.5, 1.5, "high"],
    ];
    for (const [blast, reversibility, data, level] of rows) {
      expect(at(blast, reversibility, data), `${blast} x ${reversibility} x ${data}`).toBe(level);
    }
  });
});
