import { describe, expect, it } from "vitest";

import { plannerSettingsOf, plannerValues } from "../planner-settings.ts";

describe("the planner's settings", () => {
  it("show every value, with what nobody set filled in", () => {
    expect(plannerValues.read({})).toMatchObject({ timeZone: "UTC", rollover: true, planningAt: 540 });
    expect(plannerValues.read({ timeZone: "America/Sao_Paulo" })).toMatchObject({ timeZone: "America/Sao_Paulo", rollover: true });
  });
  it("change only what a part names", () => {
    const next = plannerValues.patch({ timeZone: "America/Sao_Paulo", rollover: false }, { planningAt: 600 });
    expect(next).toMatchObject({ timeZone: "America/Sao_Paulo", rollover: false, planningAt: 600 });
  });
  it("refuse a zone that is none, and a field that is not theirs", () => {
    for (const part of [{ timeZone: "Mars/Olympus" }, { nope: 1 }, { planningAt: 1440 }]) expect(() => plannerValues.patch({}, part)).toThrow();
  });
  it("read as the defaults when what is stored no longer fits", () => {
    expect(plannerSettingsOf({ timeZone: 5 }).timeZone).toBe("UTC");
  });
  it("keep Luna's own client data as given, up to 16 KB, replaced whole by a patch, and read none of it", () => {
    const client = { dueDates: true, templates: false, aiSuggestions: true, boardView: { layout: "list", groupBy: "status" }, collapsed: ["Done"] };
    const next = plannerValues.patch({ rollover: false }, { client });
    expect(next).toMatchObject({ rollover: false, client });
    expect(plannerValues.patch(next, { client: { collapsed: [] } }).client).toEqual({ collapsed: [] });
    expect(plannerValues.read({}).client).toEqual({});
    expect(() => plannerValues.patch({}, { client: { blob: "x".repeat(17_000) } })).toThrow(/16 KB/);
    expect(() => plannerValues.patch({}, { client: { blob: "€".repeat(6_000) } })).toThrow(/16 KB/);
    expect(() => plannerValues.patch({}, { client: ["not", "an", "object"] })).toThrow();
  });
});
