import { describe, expect, it } from "vitest";

import { sizeScale } from "../../index.ts";

describe("sizeScale", () => {
  it("is 1 up to 2,000 lines, 2 up to 8,000, 3 above", () => {
    expect(sizeScale(0)).toBe(1);
    expect(sizeScale(2000)).toBe(1);
    expect(sizeScale(2001)).toBe(2);
    expect(sizeScale(8000)).toBe(2);
    expect(sizeScale(8001)).toBe(3);
    expect(sizeScale(40_000)).toBe(3);
  });
  it("is 1 when there is no estimate", () => {
    expect(sizeScale(null)).toBe(1);
    expect(sizeScale(undefined)).toBe(1);
    expect(sizeScale(Number.NaN)).toBe(1);
  });
});
