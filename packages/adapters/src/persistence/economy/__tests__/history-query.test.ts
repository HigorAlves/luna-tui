import { describe, expect, it } from "vitest";

import { buildSeries } from "../history-query.ts";

describe("buildSeries", () => {
  it("counts hours by UTC weekday from Monday as 0, and fills the days between", () => {
    const run = (at: string) => ({ at: new Date(at), stage: "implementing", attempt: 1, status: "passed", engine: null, repo: null, cost: 0 });
    // 2026-12-14 is a Monday, 2026-12-20 a Sunday.
    const series = buildSeries({ closed: [], waiting: [], escalated: [], runs: [run("2026-12-14T10:30:00Z"), run("2026-12-14T10:45:00Z"), run("2026-12-20T23:59:00Z")] }, new Date("2026-12-14T08:00:00Z"), new Date("2026-12-20T23:59:59Z"));
    expect(series.days.map((d) => d.day)).toEqual(["2026-12-14", "2026-12-15", "2026-12-16", "2026-12-17", "2026-12-18", "2026-12-19", "2026-12-20"]);
    expect(series.hours).toEqual([
      { weekday: 0, hour: 10, runs: 2 },
      { weekday: 6, hour: 23, runs: 1 },
    ]);
  });
});
