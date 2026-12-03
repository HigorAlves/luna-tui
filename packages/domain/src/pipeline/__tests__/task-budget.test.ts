import { describe, expect, it } from "vitest";

import { applyCeilingInput, grantOf, limitOf, viewOf } from "../task-budget.ts";

describe("a card's ceiling in money (RFC 0014)", () => {
  it("is the machine's ceiling until the card has its own, and no ceiling at all when neither is set", () => {
    expect(limitOf(100, undefined)).toEqual({ limitUsd: 100, exempt: false });
    expect(limitOf(100, { ceilingUsd: 20 })).toEqual({ limitUsd: 20, exempt: false });
    expect(limitOf(null, undefined)).toEqual({ limitUsd: null, exempt: false });
    expect(limitOf(null, { ceilingUsd: 20 })).toEqual({ limitUsd: 20, exempt: false });
  });

  it("is lifted for an exempt card, whatever the machine's ceiling is", () => {
    expect(limitOf(100, { exempt: true })).toEqual({ limitUsd: null, exempt: true });
  });

  it("adds what each approve at the gate granted: one more ceiling's worth each", () => {
    const card = { grants: [{ at: "2026-12-01T10:00:00.000Z", usd: 100, spentUsd: 101.5, by: "person" as const }] };
    expect(limitOf(100, card)).toEqual({ limitUsd: 200, exempt: false });
    expect(limitOf(100, { ...card, ceilingUsd: 30 })).toEqual({ limitUsd: 130, exempt: false });
    expect(limitOf(100, { grants: [...card.grants, { ...card.grants[0]!, usd: 100 }] })).toEqual({ limitUsd: 300, exempt: false });
  });

  it("grants the ceiling in force, and nothing where there is none or the card is exempt", () => {
    const at = new Date("2026-12-01T10:00:00.000Z");
    expect(grantOf(100, undefined, 103.2, at)).toEqual({ at: at.toISOString(), usd: 100, spentUsd: 103.2, by: "person" });
    expect(grantOf(100, { ceilingUsd: 25 }, 26, at)).toMatchObject({ usd: 25 });
    expect(grantOf(null, undefined, 5, at)).toBeNull();
    expect(grantOf(100, { exempt: true }, 500, at)).toBeNull();
  });

  it("shows the board the ceiling in force, what was granted and whether the card is exempt", () => {
    expect(viewOf(100, undefined)).toEqual({ ceilingUsd: 100, exempt: false, grantedUsd: 0 });
    expect(viewOf(100, { grants: [{ at: "x", usd: 100, spentUsd: 100, by: "person" }] })).toEqual({ ceilingUsd: 200, exempt: false, grantedUsd: 100 });
    expect(viewOf(100, { exempt: true })).toEqual({ ceilingUsd: null, exempt: true, grantedUsd: 0 });
    expect(viewOf(null, undefined)).toEqual({ ceilingUsd: null, exempt: false, grantedUsd: 0 });
  });

  it("applies a request: exempt on and off, its own ceiling set and cleared; the grants are kept", () => {
    const grants = [{ at: "x", usd: 100, spentUsd: 100, by: "person" as const }];
    expect(applyCeilingInput({ grants }, { exempt: true })).toEqual({ grants, exempt: true });
    expect(applyCeilingInput({ grants, exempt: true }, { exempt: false })).toEqual({ grants });
    expect(applyCeilingInput({ grants }, { ceilingUsd: 40 })).toEqual({ grants, ceilingUsd: 40 });
    expect(applyCeilingInput({ grants, ceilingUsd: 40 }, { ceilingUsd: null })).toEqual({ grants });
    expect(applyCeilingInput(undefined, { ceilingUsd: 40 })).toEqual({ ceilingUsd: 40 });
  });
});
