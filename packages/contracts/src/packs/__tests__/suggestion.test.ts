import { describe, expect, it } from "vitest";

import { TriageAnswer } from "../packs.ts";
import { TriageRecord, TriageSuggestion } from "../../stage/stage.ts";
import { ENTRY_KINDS } from "../../api/api.ts";

const record = { source: "luna", kind: "bug", goal: "g", size: "S", urgency: "P2", risk: "low", signals: {}, qa: [], decision: "plan", reason: "r", at: "2026-12-02T00:00:00.000Z", model: "m" };

describe("triage's suggestion on the contract", () => {
  it("is optional on the record, so a record written before parses as it was", () => {
    expect(TriageRecord.parse(record)).toEqual(record);
    const suggestion = { estimateMinutes: 90, labels: ["a"], at: "2026-12-02T00:00:00.000Z", model: "m", version: 1, dismissedAt: "2026-12-02T01:00:00.000Z", accepted: ["labels"] };
    expect(TriageRecord.parse({ ...record, suggestion }).suggestion).toEqual(suggestion);
  });
  it("holds the hours to 15..2400 and at most three labels", () => {
    const base = { at: "x", model: "m", version: 1 };
    expect(TriageSuggestion.safeParse({ ...base, estimateMinutes: 14 }).success).toBe(false);
    expect(TriageSuggestion.safeParse({ ...base, estimateMinutes: 2401 }).success).toBe(false);
    expect(TriageSuggestion.safeParse({ ...base, labels: ["a", "b", "c", "d"] }).success).toBe(false);
    expect(TriageSuggestion.safeParse({ ...base, estimateMinutes: 15, labels: ["a", "b", "c"] }).success).toBe(true);
  });
  it("is two optional, unchecked fields of the agent's answer: an odd value never fails the stage", () => {
    const answer = { kind: "brief", summary: "s" };
    expect(TriageAnswer.safeParse(answer).success).toBe(true);
    expect(TriageAnswer.safeParse({ ...answer, suggestEstimateMinutes: 5, suggestLabels: ["x", "y", "z", "w"] }).success).toBe(true);
  });
  it("has one timeline entry kind", () => {
    expect(ENTRY_KINDS).toContain("suggestion");
  });
});
