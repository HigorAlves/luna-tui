import { describe, expect, it } from "vitest";

import { verifyProgress } from "../verify-progress.ts";

describe("verifyProgress", () => {
  it("counts the first failed round as progress: there is nothing before it to compare", () => {
    expect(verifyProgress(undefined, ["finding:F1"])).toEqual({ progress: true, fixed: [], still: [], new: ["finding:F1"] });
  });

  it("is progress when the fix round removed at least one item, even with new ones beside it", () => {
    expect(verifyProgress(["finding:F1", "check:unit:a"], ["check:unit:a", "case:S2"])).toEqual({ progress: true, fixed: ["finding:F1"], still: ["check:unit:a"], new: ["case:S2"] });
  });

  it("is progress when every item is new: the round aimed at the old ones fixed them all", () => {
    expect(verifyProgress(["finding:F1"], ["finding:F2"]).progress).toBe(true);
  });

  it("is no progress when the same items fail again and nothing was fixed", () => {
    expect(verifyProgress(["finding:F1", "case:S1"], ["case:S1", "finding:F1"])).toEqual({ progress: false, fixed: [], still: ["case:S1", "finding:F1"], new: [] });
    expect(verifyProgress(["finding:F1"], ["finding:F1", "finding:F2"]).progress).toBe(false);
  });
});
