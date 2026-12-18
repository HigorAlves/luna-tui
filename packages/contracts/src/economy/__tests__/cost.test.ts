import { describe, expect, it } from "vitest";

import { costOf } from "../../index.ts";

describe("costOf", () => {
  it("prices the tokens at the catalog's rate, rounded to 8 decimals as pack_runs keeps it", () => {
    expect(costOf({ inputPerMTokUsd: 0.042 }, 775, 125)).toBe(0.00003255);
    expect(costOf({ inputPerMTokUsd: 2, outputPerMTokUsd: 8 }, 1_000_000, 500_000)).toBe(6);
  });

  it("charges cached reads at the cached price and the rest of the input at the input price; input counts the cached tokens", () => {
    const pricing = { inputPerMTokUsd: 2, cachedInputPerMTokUsd: 0.2, outputPerMTokUsd: 12 };
    // 600k of the 1M input tokens came from the cache: 400k x 2 + 600k x 0.2 + 100k x 12, per million.
    expect(costOf(pricing, 1_000_000, 100_000, 600_000)).toBeCloseTo(0.8 + 0.12 + 1.2, 8);
    expect(costOf(pricing, 1_000_000, 0, 0)).toBe(2);
    expect(costOf(pricing, 1_000_000, 0, 5_000_000)).toBe(0.2);
  });

  it("charges cached reads at the input price when the model has no cached price", () => {
    expect(costOf({ inputPerMTokUsd: 0.042 }, 775, 125, 500)).toBe(0.00003255);
  });

  it("gives null without a price or an input count", () => {
    expect(costOf({ inputPerMTokUsd: 0.042 }, null, 125)).toBeNull();
    expect(costOf(undefined, 775, 0)).toBeNull();
  });
});
