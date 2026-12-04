import { describe, expect, it } from "vitest";

import { type CheckStatus, tieToChecks } from "../machine-proof.ts";

const result = (over: Record<string, unknown> = {}) => ({ title: "lint passes", criterion: "C3", approach: "proved by the machine's checks", outcome: "pass", proved_by: "machine_checks", check: "lint", ...over });
const statuses = (map: Record<string, CheckStatus>) => (name: string): CheckStatus => map[name] ?? "unknown";

describe("a criterion the reviewer left to the machine's checks", () => {
  it("is met when the check it names passed, and says so", () => {
    const tied = tieToChecks([result()], statuses({ lint: "passed" }));
    expect(tied.results).toEqual([result()]);
    expect(tied.proof).toEqual([{ title: "lint passes", check: "lint", status: "passed" }]);
    expect(tied.findings).toEqual([]);
  });

  it("is not met when the check it names failed, whatever the reviewer wrote", () => {
    const tied = tieToChecks([result({ outcome: "pass" })], statuses({ lint: "failed" }));
    expect(tied.results[0]).toMatchObject({ title: "lint passes", outcome: "fail" });
    expect(tied.proof).toEqual([{ title: "lint passes", check: "lint", status: "failed" }]);
  });

  it("is met when the check passed on a rerun, and when it fails on the base the same way (the base's, not the change's), the proof saying which", () => {
    expect(tieToChecks([result()], statuses({ lint: "flaky" })).results[0]).toMatchObject({ outcome: "pass" });
    const base = tieToChecks([result()], statuses({ lint: "base" }));
    expect(base.results[0]).toMatchObject({ outcome: "pass" });
    expect(base.proof[0]).toMatchObject({ status: "base" });
  });

  it("is unproven, with a should_fix finding that never fails the stage, when the check it names did not run or is not one the repository has", () => {
    for (const status of ["not_run", "unknown"] as const) {
      const tied = tieToChecks([result({ check: "typecheck" })], statuses({ typecheck: status }));
      expect(tied.results[0]).toMatchObject({ outcome: "pass" });
      expect(tied.proof[0]).toMatchObject({ check: "typecheck", status });
      expect(tied.findings).toHaveLength(1);
      expect(tied.findings[0]).toMatchObject({ severity: "should_fix", category: "missing_criterion", confidence: 1, review_note: true });
      expect(tied.findings[0]!.title).toMatch(/lint passes/);
    }
  });

  it("names no check: the same unproven finding, since the machine cannot tie it to anything", () => {
    const tied = tieToChecks([result({ check: undefined })], statuses({ lint: "passed" }));
    expect(tied.proof[0]).toMatchObject({ check: null, status: "unknown" });
    expect(tied.findings).toHaveLength(1);
  });

  it("leaves every other result as the reviewer gave it", () => {
    const own = { title: "export works", criterion: "C1", approach: "a test", outcome: "fail" };
    const tied = tieToChecks([own, result()], statuses({ lint: "failed" }));
    expect(tied.results[0]).toBe(own);
    expect(tied.proof).toHaveLength(1);
  });
});
