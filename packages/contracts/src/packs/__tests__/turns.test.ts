import { describe, expect, it } from "vitest";

import { PACKS } from "../../index.ts";

describe("the turns of the triage pack", () => {
  it("are enough for a real ticket: 12 ran out twice on one Discover ticket (DISCOVER-300)", () => {
    expect(PACKS.triage.maxTurns).toBe(30);
  });
});
