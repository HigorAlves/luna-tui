import type { Finding } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import type { StageResult } from "@application/shared/ports.ts";
import { unmetCaseFindings, verifyItemsOf } from "../verify-items.ts";

const finding = (over: Partial<Finding>): Finding => ({ path: "src/a.ts", line: 3, start_line: null, severity: "blocker", category: "correctness", title: "Filter instances", body: "", suggestion_code: null, confidence: 0.9, ...over });
const check = (name: string, tail: string): Finding => finding({ path: "", line: 0, severity: "test", category: "tests", title: `${name} failed`, body: tail, confidence: 1 });
const failed = (findings: Finding[], detail: Record<string, unknown> = {}): StageResult => ({ outcome: "fail", findings, detail });

describe("verifyItemsOf", () => {
  it("names each blocker and should-fix finding, each failing line of a failed check and each unmet case; a nit is no item", () => {
    const result = failed(
      [finding({ id: "F1" }), finding({ severity: "should_fix", title: "Split the change" }), finding({ severity: "nit", title: "Rename" }), check("unit", " FAIL  src/x.test.ts > adds rows\nAssertionError: expected 2 to be 3\n")],
      { step: "review", cases: [{ ok: true, title: "S1 holds" }, { ok: false, title: "S2 returns no instance" }] },
    );
    const { items, envOnly } = verifyItemsOf(result);
    expect(envOnly).toBe(false);
    expect(items).toContain("finding:F1");
    expect(items.some((i) => i.startsWith("finding:F") && i !== "finding:F1")).toBe(true);
    expect(items).toContain("case:S2 returns no instance");
    expect(items.filter((i) => i.startsWith("check:unit:"))).toHaveLength(2);
    expect(items.some((i) => i.includes("Rename"))).toBe(false);
    expect(items.some((i) => i.includes("S1 holds"))).toBe(false);
  });

  it("gives the same keys for the same failure with a different measured value", () => {
    const a = verifyItemsOf(failed([check("unit", " FAIL  src/t.test.ts > is fast\nAssertionError: expected 66.93116599999996 to be less than 50\n")])).items;
    const b = verifyItemsOf(failed([check("unit", " FAIL  src/t.test.ts > is fast\nAssertionError: expected 71.20411832000003 to be less than 50\n")])).items;
    expect(a).toEqual(b);
  });

  it("leaves out a check that died of the environment, and says so when nothing else failed", () => {
    const killed = check("typecheck", "@discover/application#check-types: ERROR command exited (129)\nFailed:    @discover/application#check-types\n");
    expect(verifyItemsOf(failed([killed]))).toEqual({ items: [], envOnly: true });
    expect(verifyItemsOf(failed([killed, finding({ id: "F1" })]))).toEqual({ items: ["finding:F1"], envOnly: false });
  });

  it("names a failed check whose output has no failing line by its name alone", () => {
    expect(verifyItemsOf(failed([check("lint", "something went wrong")])).items).toEqual(["check:lint"]);
  });
});

describe("unmetCaseFindings", () => {
  it("turns each unmet case of Verify's review into a should-fix finding the fix round reads", () => {
    expect(unmetCaseFindings({ cases: [{ ok: false, title: "S2 returns no instance" }, { ok: true, title: "S1" }] })).toEqual([
      { path: "", line: 0, start_line: null, severity: "should_fix", category: "tests", title: "Unmet case: S2 returns no instance", body: "Verify checked this case against the change and it does not hold. Make it hold.", suggestion_code: null, confidence: 1 },
    ]);
    expect(unmetCaseFindings({})).toEqual([]);
  });
});
