import { PlannerSettings } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { occurrenceId } from "@hardness/domain/tickets";
import { FakePlannerStore } from "@hardness/testing/planner-fakes";
import { PlannerClock } from "../planner-clock.ts";

const R = "11111111-1111-4111-8111-111111111111";
const T = "22222222-2222-4222-8222-222222222222";
const L = "33333333-3333-4333-8333-333333333333";

function world(at: string, settings: Partial<PlannerSettings> = {}) {
  const store = new FakePlannerStore();
  const made: Array<Record<string, unknown>> = [];
  const keys = new Set<string>();
  const warned: string[] = [];
  let now = new Date(at);
  const clock = new PlannerClock({
    store,
    pipeline: {
      createTaskOnce: async (order, key) => {
        const created = !keys.has(key);
        keys.add(key);
        if (created) {
          made.push(order as never);
          store.taken.add(order.id!);
          store.ticket({ id: order.id!, day: order.day ?? null, recurrenceId: order.recurrenceId ?? null });
        }
        return { task: { id: order.id } as never, created };
      },
    },
    settings: async () => ({ ...PlannerSettings.parse({}), timeZone: "America/New_York", ...settings }),
    now: () => now,
    warn: (message) => warned.push(message),
  });
  const template = (over: object = {}) => store.put("template", T, { title: "Stand-up", brief: "b", estimateMinutes: 15, manualPriority: "none", labels: [L], subtasks: ["one", "two"], projectId: null, ...over });
  const recurrence = (over: object = {}) => store.put("recurrence", R, { rule: { kind: "daily" }, startDay: "2026-03-01", atMinute: 150, templateId: T, stoppedAfter: null, ...over });
  return { store, made, clock, warned, template, recurrence, at: (iso: string) => (now = new Date(iso)) };
}

describe("the planner's clock", () => {
  it("rolls what was left open when the client's day turns, not the machine's, on the night the clocks change", async () => {
    // 23:30 EST on Saturday 2026-03-07; the clocks spring forward that night.
    const w = world("2026-03-08T04:30:00Z");
    w.store.ticket({ id: "a", day: "2026-03-07", startMinute: 600 });
    await w.clock.pass();
    expect(w.store.tickets[0]!.day).toBe("2026-03-07");
    w.at("2026-03-08T05:00:01Z"); // 00:00:01 EST, the 8th
    await w.clock.pass();
    expect(w.store.tickets[0]).toMatchObject({ day: "2026-03-08", startMinute: null, rolledCount: 1, lastRoll: { from: "2026-03-07", onto: "2026-03-08" } });
    w.at("2026-03-09T03:59:59Z"); // 23:59:59 EDT, still the 8th: a day of 23 hours
    await w.clock.pass();
    expect(w.store.tickets[0]!.rolledCount).toBe(1);
    w.at("2026-03-09T04:00:01Z");
    await w.clock.pass();
    expect(w.store.tickets[0]).toMatchObject({ day: "2026-03-09", rolledCount: 2 });
  });

  it("makes each day's copy once through the change of the clocks, at its wall-clock minute", async () => {
    const w = world("2026-03-07T17:00:00Z");
    w.template();
    w.recurrence(); // 02:30, an hour that does not exist on the 8th: the wall clock is kept as it was said
    await w.clock.pass();
    expect(w.made.map((m) => [m.day, m.startMinute])).toEqual([["2026-03-07", 150], ["2026-03-08", 150]]);
    expect(w.made[1]).toMatchObject({ id: occurrenceId(R, "2026-03-08"), title: "Stand-up", description: "b", recurrenceId: R, labels: [L], estimateMinutes: 15, source: { kind: "luna", by: "person" } });
    expect([...w.store.rows.values()].filter((r) => r.entity === "subtask").map((r) => r.value.text)).toEqual(["one", "two", "one", "two"]);
    await w.clock.pass();
    expect(w.made).toHaveLength(2);
    for (const at of ["2026-03-08T16:00:00Z", "2026-03-09T16:00:00Z"]) {
      w.at(at);
      await w.clock.pass();
    }
    expect(w.made.map((m) => m.day)).toEqual(["2026-03-07", "2026-03-08", "2026-03-09", "2026-03-10"]);
  });

  it("makes no copy of the day whose ticket it was made from, nor one that was deleted", async () => {
    const w = world("2026-03-07T17:00:00Z");
    w.template();
    w.recurrence();
    w.store.ticket({ id: "origin", day: "2026-03-07", recurrenceId: R });
    w.store.taken.add(occurrenceId(R, "2026-03-08"));
    await w.clock.pass();
    expect(w.made).toEqual([]);
  });

  it("leaves out a project that is gone or archived, and says why a recurrence cannot be made, without stopping the others", async () => {
    const w = world("2026-03-07T17:00:00Z");
    w.template({ projectId: "44444444-4444-4444-8444-444444444444" });
    w.recurrence({ rule: { kind: "weekly", days: [7] } });
    w.store.put("recurrence", "55555555-5555-4555-8555-555555555555", { rule: { kind: "daily" }, startDay: "2026-01-01", atMinute: null, templateId: "gone", stoppedAfter: null });
    await w.clock.pass();
    expect(w.made.map((m) => [m.day, m.projectId])).toEqual([["2026-03-07", null]]);
    expect(w.warned.some((line) => line.includes("its template gone is gone"))).toBe(true);
  });

  it("shares a pass that runs, and goes round once more for a call made meanwhile", async () => {
    const w = world("2026-03-07T17:00:00Z");
    const first = w.clock.pass();
    w.template();
    w.recurrence();
    await Promise.all([first, w.clock.pass()]);
    expect(w.made).toHaveLength(2);
  });
});
