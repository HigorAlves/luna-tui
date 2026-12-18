import { describe, expect, it } from "vitest";

import { percentile } from "../stats.ts";

describe("percentile", () => {
  it("interpolates like percentile_cont", () => {
    expect(percentile([1, 2, 3, 4], 0.5)).toBe(2.5);
    expect(percentile([10, 20, 30, 40, 50], 0.9)).toBe(46);
    expect(percentile([7], 0.9)).toBe(7);
  });

  it("is null without data, never NaN", () => {
    expect(percentile([], 0.5)).toBeNull();
  });
});
