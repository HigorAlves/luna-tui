import { describe, expect, it } from "vitest";

import { isProjectActive } from "../active.ts";

describe("isProjectActive", () => {
  it("is on unless the project says false, so an existing project stays on", () => {
    expect(isProjectActive({})).toBe(true);
    expect(isProjectActive({ active: true })).toBe(true);
    expect(isProjectActive({ active: false })).toBe(false);
    expect(isProjectActive(null)).toBe(true);
  });
});
