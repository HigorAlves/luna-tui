import { NO_PLAN, PlannerSettings } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { addDays, daysBetween, dueOccurrences, fallsOn, monthStartIn, msToNextDay, occurrenceId, rollover, todayIn, weekdayOf } from "../planner-days.ts";

const settings = (over: Partial<PlannerSettings> = {}): PlannerSettings => ({ ...PlannerSettings.parse({}), ...over });
const rec = (rule: Parameters<typeof fallsOn>[0]["rule"], over: object = {}) => ({ id: "11111111-1111-4111-8111-111111111111", rule, startDay: "2026-01-01", atMinute: null, stoppedAfter: null, ...over });

describe("days", () => {
  it("is the client's day, not the machine's", () => {
    const at = new Date("2026-12-01T02:30:00Z");
    expect(todayIn("UTC", at)).toBe("2026-12-01");
    expect(todayIn("America/Sao_Paulo", at)).toBe("2026-11-30");
    expect(todayIn("Asia/Tokyo", at)).toBe("2026-12-01");
  });

  it("adds and counts civil days across a change of the clocks", () => {
    // New York springs forward on 2026-03-08 (23 hours) and falls back on 2026-11-01 (25 hours).
    expect(addDays("2026-03-07", 1)).toBe("2026-03-08");
    expect(addDays("2026-03-08", 1)).toBe("2026-03-09");
    expect(daysBetween("2026-03-07", "2026-03-09")).toBe(2);
    expect(daysBetween("2026-10-31", "2026-11-02")).toBe(2);
    expect(addDays("2026-02-28", 1)).toBe("2026-03-01");
    expect(weekdayOf("2026-11-01")).toBe(1);
  });

  it("turns the day at the client's midnight, on a short day and on a long one", () => {
    const zone = "America/New_York";
    const until = (at: string, of = zone) => new Date(Date.parse(at) + msToNextDay(of, new Date(at))).toISOString();
    // 2026-03-07 12:00 EST: the next midnight is EST (05:00Z). 2026-03-08 12:00 EDT: the next is EDT (04:00Z).
    expect(until("2026-03-07T17:00:00Z")).toBe("2026-03-08T05:00:00.000Z");
    expect(until("2026-03-08T16:00:00Z")).toBe("2026-03-09T04:00:00.000Z");
    // 2026-11-01 starts in EDT and ends in EST: 25 hours from 04:00Z.
    expect(until("2026-11-01T04:00:00Z")).toBe("2026-11-02T05:00:00.000Z");
    expect(todayIn(zone, new Date("2026-11-02T04:59:59Z"))).toBe("2026-11-01");
    // A zone whose midnight does not exist on the day the clocks change (Cairo, 2026-04-24 00:00 is 01:00).
    expect(until("2026-04-23T12:00:00Z", "Africa/Cairo")).toBe("2026-04-23T22:00:00.000Z");
    expect(todayIn("Africa/Cairo", new Date(until("2026-04-23T12:00:00Z", "Africa/Cairo")))).toBe("2026-04-24");
  });

  it("starts the month in the client's zone", () => {
    expect(monthStartIn("UTC", new Date("2026-12-01T02:30:00Z")).toISOString()).toBe("2026-12-01T00:00:00.000Z");
    expect(monthStartIn("America/Sao_Paulo", new Date("2026-12-01T02:30:00Z")).toISOString()).toBe("2026-11-01T03:00:00.000Z");
    expect(monthStartIn("America/New_York", new Date("2026-11-20T12:00:00Z")).toISOString()).toBe("2026-11-01T04:00:00.000Z");
  });
});

describe("a recurrence's days", () => {
  it("falls by its rule, from its first day to the day it was stopped after", () => {
    expect(fallsOn(rec({ kind: "daily" }), "2025-12-31")).toBe(false);
    expect(fallsOn(rec({ kind: "daily" }), "2026-01-01")).toBe(true);
    expect(fallsOn(rec({ kind: "daily" }, { stoppedAfter: "2026-01-02" }), "2026-01-03")).toBe(false);
    // 2026-03-07 is a Saturday.
    expect(["2026-03-06", "2026-03-07", "2026-03-08", "2026-03-09"].map((d) => fallsOn(rec({ kind: "weekdays" }), d))).toEqual([true, false, false, true]);
    expect(fallsOn(rec({ kind: "weekly", days: [1, 7] }), "2026-03-08")).toBe(true);
    expect(fallsOn(rec({ kind: "weekly", days: [2] }), "2026-03-08")).toBe(false);
  });

  it("every N days and on a weekday, through the change of the clocks", () => {
    const every3 = rec({ kind: "everyNDays", n: 3 }, { startDay: "2026-03-06" });
    expect(["2026-03-06", "2026-03-07", "2026-03-08", "2026-03-09", "2026-03-12"].map((d) => fallsOn(every3, d))).toEqual([true, false, false, true, true]);
    const autumn = rec({ kind: "everyNDays", n: 2 }, { startDay: "2026-10-31" });
    expect(["2026-11-01", "2026-11-02", "2026-11-03", "2026-11-04"].map((d) => fallsOn(autumn, d))).toEqual([false, true, false, true]);
  });

  it("monthly on a day past the month's end is the last day", () => {
    const last = rec({ kind: "monthly", day: 31 });
    expect(["2026-02-27", "2026-02-28", "2026-04-30", "2026-05-30", "2026-05-31", "2028-02-29"].map((d) => fallsOn(last, d))).toEqual([false, true, true, false, true, true]);
  });

  it("makes each day's copy once, under one id for a recurrence and a day", () => {
    const r = rec({ kind: "daily" }, { startDay: "2026-03-07" });
    const first = dueOccurrences([r], "2026-03-08", new Set());
    expect(first.map((o) => o.day)).toEqual(["2026-03-08", "2026-03-09"]);
    expect(first[0]!.id).toBe(occurrenceId(r.id, "2026-03-08"));
    expect(dueOccurrences([r], "2026-03-08", new Set([first[0]!.id])).map((o) => o.day)).toEqual(["2026-03-09"]);
    // The notch's own: SHA-256 of "UUID|day", version nibble 5.
    expect(occurrenceId(r.id, "2026-03-08")).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
    expect(occurrenceId(r.id.toUpperCase(), "2026-03-08")).toBe(occurrenceId(r.id, "2026-03-08"));
    expect(occurrenceId("11111111-1111-4111-8111-111111111111", "2026-03-08")).not.toBe(occurrenceId(r.id, "2026-03-09"));
  });
});

describe("rollover", () => {
  const ticket = (id: string, day: string | null, over: object = {}) => ({ id, ended: false, ...NO_PLAN, day, ...over });

  it("moves what is late onto today, counts it, keeps where it was and drops its timebox", () => {
    const moved = rollover([ticket("a", "2026-03-07", { startMinute: 540, rolledCount: 1 }), ticket("b", "2026-03-08"), ticket("c", "2026-03-06", { ended: true }), ticket("d", null)], "2026-03-08", settings());
    expect(moved).toEqual([{ id: "a", day: "2026-03-08", startMinute: null, rolledCount: 2, lastRoll: { from: "2026-03-07", onto: "2026-03-08" }, dayOrder: expect.any(Number) }]);
  });

  it("leaves what is too late, what recurs unless asked, and everything when it is off", () => {
    const late = [ticket("a", "2026-02-01"), ticket("r", "2026-03-07", { recurrenceId: "x" }), ticket("b", "2026-03-07")];
    expect(rollover(late, "2026-03-08", settings()).map((m) => m.id)).toEqual(["b"]);
    expect(rollover(late, "2026-03-08", settings({ rollRecurring: true })).map((m) => m.id).sort()).toEqual(["b", "r"]);
    expect(rollover(late, "2026-03-08", settings({ rollover: false }))).toEqual([]);
    expect(rollover(late, "2026-03-08", settings({ rollLimitDays: 60 })).map((m) => m.id)).toEqual(["a", "b"]);
  });

  it("puts them after the day's own, or before, and counts days over the change of the clocks", () => {
    const board = [ticket("t", "2026-03-09", { dayOrder: 5 }), ticket("y", "2026-03-08", { order: 2 }), ticket("x", "2026-03-07", { order: 9 })];
    expect(rollover(board, "2026-03-09", settings()).map((m) => [m.id, m.dayOrder])).toEqual([["x", 6], ["y", 7]]);
    expect(rollover(board, "2026-03-09", settings({ rollToTop: true })).map((m) => [m.id, m.dayOrder])).toEqual([["x", 4], ["y", 3]]);
    expect(rollover(board, "2026-03-09", settings({ rollLimitDays: 1 })).map((m) => m.id)).toEqual(["y"]);
  });
});
