import type { EconomyStatus } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { economyMetrics } from "../metrics.ts";

const status = (over: Partial<EconomyStatus> = {}): EconomyStatus => ({ envelopes: {}, guard: [], cost: { exec: 0, overhead: 0, overheadShare: 0, overheadUnpriced: 0 }, ...over });
const event = (action: "gate" | "judge" | "redirect" | "stop") => ({ action, calls: 1, at: "2026-01-01T00:00:00Z", runId: "r1", pack: "plan" });
const fact = (state: "candidate" | "active" | "retired" | "dropped" | "promoted") => ({ id: "f", family: "build", source: "free" as const, state, text: "t", confirmations: 0, contradictions: 0, exercised: 0, fired: 0 });

describe("economyMetrics", () => {
  it("reports a zero overhead share when nothing was spent, not NaN", () => {
    expect(economyMetrics([]).overheadShare).toBe(0);
    expect(economyMetrics([status()]).overheadShare).toBe(0);
  });

  it("adds the costs of every repository and takes the overhead share of the sum", () => {
    const got = economyMetrics([status({ cost: { exec: 60, overhead: 10, overheadShare: 0, overheadUnpriced: 1 } }), status({ cost: { exec: 20, overhead: 10, overheadShare: 0, overheadUnpriced: 2 } })]);
    expect(got.effective).toEqual({ exec: 80, overhead: 20 });
    expect(got.overheadShare).toBe(0.2);
    expect(got.overheadUnpriced).toBe(3);
  });

  it("counts redirects and stops only, and active and promoted facts only", () => {
    const got = economyMetrics([status({ guard: [event("redirect"), event("stop"), event("stop"), event("gate"), event("judge")], facts: [fact("active"), fact("promoted"), fact("candidate"), fact("retired"), fact("dropped")] })]);
    expect(got.guard).toEqual({ redirects: 1, stops: 2 });
    expect(got.facts).toEqual({ active: 1, promoted: 1 });
  });

  it("counts the masked units of every pack", () => {
    const got = economyMetrics([status({ tools: { plan: { mask: ["a", "b"], proposal: [] }, implementing: { mask: ["c"], proposal: [{ unit: "d", unusedRuns: 3, cards: 3 }] } } })]);
    expect(got.masked).toBe(3);
  });
});
