import { describe, expect, it } from "vitest";

import { suggestionOf } from "../triage-suggestion.ts";

const known = [{ id: "l1", name: "Backend" }, { id: "l2", name: "Bug" }, { id: "l3", name: "UI" }, { id: "l4", name: "Docs" }];
const base = { known, set: { estimateMinutes: false, labels: false }, previous: undefined, model: "m", at: "2026-12-02T00:00:00.000Z", version: 1 };

describe("suggestionOf", () => {
  it("keeps a range-checked estimate and the labels that exist, by id or name, at most three", () => {
    expect(suggestionOf({ ...base, answer: { suggestEstimateMinutes: 90, suggestLabels: ["l1", "bug", "nope", "l1", "l3", "l4"] } })).toEqual({ estimateMinutes: 90, labels: ["l1", "l2", "l3"], at: base.at, model: "m", version: 1 });
  });
  it("drops an estimate out of 15..2400 and non-numbers, and returns nothing when nothing is left", () => {
    expect(suggestionOf({ ...base, answer: { suggestEstimateMinutes: 5 } })).toBeUndefined();
    expect(suggestionOf({ ...base, answer: { suggestEstimateMinutes: 3000, suggestLabels: ["zzz"] } })).toBeUndefined();
    expect(suggestionOf({ ...base, answer: { suggestEstimateMinutes: "90", suggestLabels: "l1" } })).toBeUndefined();
    expect(suggestionOf({ ...base, answer: { suggestEstimateMinutes: 90.4 } })?.estimateMinutes).toBe(90);
  });
  it("never suggests over a value a person set", () => {
    const answer = { suggestEstimateMinutes: 90, suggestLabels: ["l1"] };
    expect(suggestionOf({ ...base, answer, set: { estimateMinutes: true, labels: false } })).toMatchObject({ labels: ["l1"] });
    expect(suggestionOf({ ...base, answer, set: { estimateMinutes: true, labels: false } })).not.toHaveProperty("estimateMinutes");
    expect(suggestionOf({ ...base, answer, set: { estimateMinutes: true, labels: true } })).toBeUndefined();
  });
  it("replaces an undismissed suggestion, and keeps a dismissed one as it is", () => {
    const old = { estimateMinutes: 60, at: "x", model: "o", version: 1 };
    expect(suggestionOf({ ...base, answer: { suggestEstimateMinutes: 120 }, previous: old, version: 2 })).toMatchObject({ estimateMinutes: 120, version: 2 });
    expect(suggestionOf({ ...base, answer: {}, previous: old, version: 2 })).toBeUndefined();
    const dismissed = { ...old, dismissedAt: "y" };
    expect(suggestionOf({ ...base, answer: { suggestEstimateMinutes: 120 }, previous: dismissed, version: 2 })).toBe(dismissed);
  });
});
