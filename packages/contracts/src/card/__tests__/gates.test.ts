import { describe, expect, it } from "vitest";

import { FACTORY_DEFAULTS, CONSUMED_FROM, factoryConfigOf } from "../../config/config-v22.ts";
import { GateAuto, GateFault, GateHoldInput, GatePayload } from "../gates.ts";
import { LunaConfig, StageInput } from "../../stage/stage.ts";

describe("the gate payload", () => {
  it("types what a stop says about itself: reason, options, fault, failing, tried", () => {
    const parsed = GatePayload.parse({ reason: "the install failed twice", options: ["run the install again"], fault: "environment", failing: "fetch failed", tried: ["installed twice, 30 s apart"] });
    expect(parsed).toMatchObject({ fault: "environment", options: ["run the install again"] });
    expect(GatePayload.safeParse({ fault: "nobody" }).success).toBe(false);
    expect(GateFault.options).toEqual(["change", "base", "environment", "harness", "unknown"]);
  });

  it("says when the machine will answer by itself, which answer it is, and the ceiling", () => {
    const auto = { at: "2026-12-01T10:05:00.000Z", action: "suggestion", attempt: 1, of: 2 };
    expect(GateAuto.parse(auto)).toEqual(auto);
    expect(GateAuto.parse({ ...auto, action: "retry", held: true })).toMatchObject({ held: true });
    expect(GatePayload.parse({ auto }).auto).toEqual(auto);
    expect(GatePayload.parse({ auto: null, autoOff: "answered twice by itself, the same stop came back" }).auto).toBeNull();
    expect(GateAuto.safeParse({ ...auto, action: "merge" }).success).toBe(false);
    expect(GateAuto.safeParse({ ...auto, attempt: 0 }).success).toBe(false);
  });

  it("holds a gate with a boolean and nothing else", () => {
    expect(GateHoldInput.parse({ hold: true })).toEqual({ hold: true });
    expect(GateHoldInput.safeParse({ hold: "yes" }).success).toBe(false);
    expect(GateHoldInput.safeParse({}).success).toBe(false);
  });
});

describe("gates.escalated in luna.yaml", () => {
  it("answers after 5 minutes, twice for one stop and ten times for a card, and 0 turns it off", () => {
    expect(FACTORY_DEFAULTS.gates).toEqual({ escalated: { auto_after_minutes: 5, auto_max: 2, auto_card_max: 10 } });
    expect(factoryConfigOf({ gates: { escalated: { auto_after_minutes: 0 } } }).gates.escalated).toEqual({ auto_after_minutes: 0, auto_max: 2, auto_card_max: 10 });
    for (const key of ["auto_after_minutes", "auto_max", "auto_card_max"]) expect(CONSUMED_FROM[`gates.escalated.${key}`], key).toBe(19);
  });

  it("refuses a negative wait, a fraction of an answer and a key it does not know", () => {
    expect(LunaConfig.safeParse({ gates: { escalated: { auto_after_minutes: 15, auto_max: 1, auto_card_max: 3 } } }).success).toBe(true);
    expect(LunaConfig.safeParse({ gates: { escalated: { auto_after_minutes: -1 } } }).success).toBe(false);
    expect(LunaConfig.safeParse({ gates: { escalated: { auto_max: 1.5 } } }).success).toBe(false);
    expect(LunaConfig.safeParse({ gates: { escalated: { auto_max: 50 } } }).success).toBe(false);
    expect(LunaConfig.safeParse({ gates: { escalated: { nope: 1 } } }).success).toBe(false);
    expect(LunaConfig.safeParse({ gates: { approved: {} } }).success).toBe(false);
  });
});

describe("a decision in a stage's input", () => {
  it("says whether the machine or a person made it, when it says", () => {
    const shape = StageInput.shape.decisions.element;
    expect(shape.safeParse({ at: "escalated", decision: "approved", reason: "run the install again", answers: {}, by: "machine" }).success).toBe(true);
    expect(shape.safeParse({ at: "escalated", decision: "approved", reason: null, answers: {} }).success).toBe(true);
    expect(shape.safeParse({ at: "escalated", decision: "approved", reason: null, answers: {}, by: "robot" }).success).toBe(false);
  });
});
