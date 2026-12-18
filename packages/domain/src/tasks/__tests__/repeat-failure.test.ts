import { describe, expect, it } from "vitest";

import type { StageRunRow } from "../task.ts";

import { certainRepeat, normaliseError } from "../repeat-failure.ts";

const at = (minute: number) => new Date(Date.UTC(2026, 0, 1, 0, minute));
const run = (minute: number, over: Partial<StageRunRow> = {}) => ({ stage: "implementing" as const, status: "failed" as const, outcome: "fail", error: "scope check failed: file outside the plan (src/a.ts)", inputCommit: "aaa1111", outputCommit: "aaa1111", startedAt: at(minute), ...over });

describe("normaliseError", () => {
  it("drops numbers and hashes so two runs of one failure read the same", () => {
    expect(normaliseError("failed 3 times at 1a2b3c4d5e6f after 12.5s")).toBe(normaliseError("failed 9 times at 9f8e7d6c5b4a after 40.1s"));
  });
  it("keeps the words", () => {
    expect(normaliseError("lint failed")).not.toBe(normaliseError("unit failed"));
  });
});

describe("certainRepeat", () => {
  it("names the error when a run failed as the one before did and left the branch where it found it", () => {
    const reason = certainRepeat({ runs: [run(10), run(0)], head: "aaa1111", since: 0 });
    expect(reason).toMatch(/failed the same way twice/);
    expect(reason).toContain("scope check failed: file outside the plan (src/a.ts)");
  });

  it("reads the same error with other numbers as the same", () => {
    expect(certainRepeat({ runs: [run(10, { error: "sweep failed after 41 s" }), run(0, { error: "sweep failed after 7 s" })], head: "aaa1111", since: 0 })).not.toBeNull();
  });

  it("is silent when the errors differ", () => {
    expect(certainRepeat({ runs: [run(10, { error: "lint failed" }), run(0)], head: "aaa1111", since: 0 })).toBeNull();
  });

  it("is silent when the run moved the branch", () => {
    expect(certainRepeat({ runs: [run(10, { outputCommit: "bbb2222" }), run(0)], head: "bbb2222", since: 0 })).toBeNull();
  });

  it("is silent when the branch moved between the two runs", () => {
    expect(certainRepeat({ runs: [run(10, { inputCommit: "ccc3333", outputCommit: "ccc3333" }), run(0)], head: "ccc3333", since: 0 })).toBeNull();
  });

  it("is silent when a run between did not fail, or the earlier run is older than a person's answer", () => {
    expect(certainRepeat({ runs: [run(10), run(5, { status: "passed", outcome: "pass", error: null }), run(0)], head: "aaa1111", since: 0 })).toBeNull();
    expect(certainRepeat({ runs: [run(10), run(0)], head: "aaa1111", since: at(5).getTime() })).toBeNull();
  });

  it("is silent without a head, a run, or an error to compare", () => {
    expect(certainRepeat({ runs: [run(10)], head: "aaa1111", since: 0 })).toBeNull();
    expect(certainRepeat({ runs: [run(10, { error: null }), run(0, { error: null })], head: "aaa1111", since: 0 })).toBeNull();
    expect(certainRepeat({ runs: [run(10, { inputCommit: null }), run(0)], head: null, since: 0 })).toBeNull();
  });
  it("counts a run that started in the same millisecond as the person's answer: the answer started it", () => {
    expect(certainRepeat({ runs: [run(10), run(0)], head: "aaa1111", since: at(0).getTime() })).not.toBeNull();
  });

  it("looks only at the stage asked about", () => {
    expect(certainRepeat({ runs: [run(10, { stage: "verifying" }), run(0)], head: "aaa1111", since: 0, stage: "implementing" })).toBeNull();
  });
});
