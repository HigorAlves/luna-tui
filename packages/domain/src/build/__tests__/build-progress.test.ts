import { describe, expect, it } from "vitest";

import { NO_PROGRESS, NO_PROGRESS_SUGGESTION, type ProgressFact, minutesSinceProgress, noProgressStop } from "../build-progress.ts";

const MIN = 60_000;
const at = (minute: number): number => minute * MIN;
const since = (facts: ProgressFact[], now: number, from = 0): number => minutesSinceProgress({ since: at(from), now: at(now), facts });

describe("minutesSinceProgress", () => {
  it("counts from the run's start when nothing improved", () => {
    expect(since([], 30)).toBe(30);
  });

  it("restarts at a slice that turned red, green or committed", () => {
    expect(since([{ at: at(10), kind: "slice", id: 1, status: "red" }], 30)).toBe(20);
    expect(since([{ at: at(10), kind: "slice", id: 1, status: "red" }, { at: at(20), kind: "slice", id: 1, status: "green" }], 30)).toBe(10);
    expect(since([{ at: at(25), kind: "slice", id: 1, status: "committed" }], 30)).toBe(5);
  });

  it("does not count a slice that stays where it was, or a pending one", () => {
    const facts: ProgressFact[] = [{ at: at(5), kind: "slice", id: 1, status: "red" }, { at: at(20), kind: "slice", id: 1, status: "red" }, { at: at(25), kind: "slice", id: 2, status: "pending" }];
    expect(since(facts, 30)).toBe(25);
  });

  it("restarts at a new commit and a scenario reported red that was not, once each", () => {
    expect(since([{ at: at(8), kind: "commit", sha: "a1" }, { at: at(18), kind: "commit", sha: "a1" }], 30)).toBe(22);
    expect(since([{ at: at(8), kind: "scenario_red", key: "S1" }, { at: at(18), kind: "scenario_red", key: "S1" }], 30)).toBe(22);
    expect(since([{ at: at(8), kind: "scenario_red", key: "S1" }, { at: at(18), kind: "scenario_red", key: "S2" }], 30)).toBe(12);
  });

  it("restarts when a command's failing count goes below the lowest so far, never on its first sight or a repeat", () => {
    const run = (count: number, minute: number): ProgressFact => ({ at: at(minute), kind: "failing", command: "t", count });
    expect(since([run(5, 3)], 30)).toBe(30);
    expect(since([run(5, 3), run(5, 10), run(7, 12)], 30)).toBe(30);
    expect(since([run(5, 3), run(4, 10), run(6, 12)], 30)).toBe(20);
    expect(since([run(5, 3), run(4, 10), run(5, 14), run(4, 20)], 30)).toBe(20);
    // another command has its own lowest
    expect(since([run(5, 3), { at: at(9), kind: "failing", command: "lint", count: 9 }, { at: at(22), kind: "failing", command: "lint", count: 8 }], 30)).toBe(8);
  });

  it("restarts when a command that failed passes, three times at most for one command, and never on a first pass", () => {
    const run = (...oks: boolean[]) => minutesSinceProgress({ since: 0, now: 100 * 60_000, facts: oks.map((ok, i) => ({ at: (i + 1) * 60_000, kind: "command" as const, command: "c", ok })) });
    expect(run(true)).toBe(100);
    expect(run(false, false)).toBe(100);
    expect(run(false, true)).toBe(98);
    expect(run(false, true, false, true, false, true, false, true)).toBe(94);
  });

  it("counts a file only the first time it is touched", () => {
    expect(since([{ at: at(4), kind: "files", files: ["a.ts"] }, { at: at(15), kind: "files", files: ["a.ts"] }], 30)).toBe(26);
    expect(since([{ at: at(4), kind: "files", files: ["a.ts"] }, { at: at(15), kind: "files", files: ["a.ts", "b.ts"] }], 30)).toBe(15);
  });

  it("takes the facts in time order whatever order they come in", () => {
    expect(since([{ at: at(20), kind: "commit", sha: "b" }, { at: at(5), kind: "commit", sha: "a" }], 30)).toBe(10);
  });

  it("does not count the minutes spent waiting for a run slot", () => {
    const facts: ProgressFact[] = [{ at: at(10), kind: "commit", sha: "a" }, { at: at(12), kind: "slot_waiting" }, { at: at(32), kind: "slot_granted" }];
    expect(since(facts, 40)).toBe(10);
    // still waiting now: the open wait runs to `now`
    expect(since([{ at: at(10), kind: "commit", sha: "a" }, { at: at(12), kind: "slot_waiting" }], 40)).toBe(2);
    // a wait before the last progress costs nothing
    expect(since([{ at: at(1), kind: "slot_waiting" }, { at: at(6), kind: "slot_granted" }, { at: at(10), kind: "commit", sha: "a" }], 20)).toBe(10);
  });
});

describe("noProgressStop", () => {
  it("is nothing while the run is within the limit or the limit is off", () => {
    expect(noProgressStop({ since: 0, now: at(44), facts: [], limitMinutes: 45 })).toBeNull();
    expect(noProgressStop({ since: 0, now: at(500), facts: [], limitMinutes: 0 })).toBeNull();
  });

  it("says what the run was doing, the last failing line, what it tried and a suggestion once the limit passes", () => {
    const stop = noProgressStop({ since: 0, now: at(46), facts: [], limitMinutes: 45, doing: "→ Bash run the suite", failing: "FAIL cart.test.ts: expected 2, got 3", tried: ["ran the suite 4 times"] });
    expect(stop).not.toBeNull();
    expect(stop!.reason.startsWith(NO_PROGRESS)).toBe(true);
    expect(stop!.reason).toContain("45 minutes");
    expect(stop!.reason).toContain("→ Bash run the suite");
    expect(stop!.failing).toBe("FAIL cart.test.ts: expected 2, got 3");
    expect(stop!.tried).toEqual(["ran the suite 4 times"]);
    expect(stop!.options[0]).toBe(NO_PROGRESS_SUGGESTION);
    expect(stop!.fault).toBe("unknown");
  });

  it("never ends a run that improved something within the limit", () => {
    expect(noProgressStop({ since: 0, now: at(100), facts: [{ at: at(60), kind: "commit", sha: "a" }], limitMinutes: 45 })).toBeNull();
  });
});
