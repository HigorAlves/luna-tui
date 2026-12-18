import { describe, expect, it } from "vitest";

import { PACKS } from "../../index.ts";

describe("the turns of the triage pack", () => {
  it("are enough for a real ticket: 12 ran out twice on one Discover ticket (DISCOVER-300)", () => {
    expect(PACKS.triage.maxTurns).toBe(30);
  });
});

describe("the turns of the vuln_triage pack", () => {
  it("leave room for a retry after an answer off the schema: with a cap of one, 29 of 518 runs ended with 'maximum number of turns (1)'", () => {
    expect(PACKS.vuln_triage.maxTurns).toBeGreaterThanOrEqual(3);
  });
});
