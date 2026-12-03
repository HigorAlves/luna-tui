import { describe, expect, it } from "vitest";
import type { Scenario } from "@hardness/contracts";

import { mergeTestChange, onlyTestsOf, type Replacement } from "../test-change.ts";

const scenario = (id: string, over: Partial<Scenario> = {}): Scenario => ({
  id,
  title: `then ${id}`,
  criterion: "a criterion",
  criterion_ref: "C1",
  type: "happy",
  given: `given ${id}`,
  when: `when ${id}`,
  then: `then ${id}`,
  approach: `Given given ${id}, when when ${id}, then then ${id} (unit)`,
  data_needs: [],
  layer: "unit",
  version: 1,
  ...over,
});
const approved = [scenario("S1"), scenario("S2", { criterion_ref: "C2" }), scenario("S3"), scenario("S4", { criterion_ref: "C2" })];
const locked = [
  { scenario: "S1", file: "src/a.test.ts" },
  { scenario: "S2", file: "src/a.test.ts" },
  { scenario: "S3", file: "src/b.test.ts" },
  { scenario: "S4", file: "src/c.test.ts" },
];
const reword = (id: string, then: string, over: Partial<Scenario> = {}): Replacement => ({ replaces: id, scenario: scenario(id, { then, title: then, ...over }) });

describe("onlyTestsOf: which locked tests a test-change request names", () => {
  it("resolves a named test file to the scenarios it holds, and carries the reason and the locked statement", () => {
    const only = onlyTestsOf({ request: "src/b.test.ts mocks a procedure the ticket retires", paths: ["src/b.test.ts"], locked, approved });
    expect(only?.tests).toEqual(["src/b.test.ts"]);
    expect(only?.scenarios.map((s) => s.id)).toEqual(["S3"]);
    expect(only?.scenarios[0]).toMatchObject({ criterion_ref: "C1", when: "when S3", then: "then S3" });
    expect(only?.reason).toContain("retires");
    expect(only?.locked).toMatch(/everything else is locked/i);
  });

  it("takes the scenarios a file holds together, and ones named by id, each once, in plan order", () => {
    const only = onlyTestsOf({ request: "src/a.test.ts and S4 contradict each other (S1 too)", paths: ["src/a.test.ts"], locked, approved });
    expect(only?.scenarios.map((s) => s.id)).toEqual(["S1", "S2", "S4"]);
    expect(only?.tests).toEqual(["src/a.test.ts", "src/c.test.ts"]);
  });

  it("names a scenario by id alone", () => {
    expect(onlyTestsOf({ request: "S3 cannot pass as written", paths: [], locked, approved })?.scenarios.map((s) => s.id)).toEqual(["S3"]);
  });

  it("is null, so the full re-plan runs, when no test or scenario is named", () => {
    expect(onlyTestsOf({ request: "the locked tests are wrong somehow", paths: [], locked, approved })).toBeNull();
  });

  it("is null when a named file is not a locked one", () => {
    expect(onlyTestsOf({ request: "src/a.test.ts and src/new.test.ts", paths: ["src/a.test.ts", "src/new.test.ts"], locked, approved })).toBeNull();
  });

  it("is null when a named scenario id is not in the approved plan", () => {
    expect(onlyTestsOf({ request: "S2 and S99", paths: [], locked, approved })).toBeNull();
  });
});

describe("mergeTestChange: the named scenarios are replaced, nothing else moves", () => {
  const only = onlyTestsOf({ request: "src/b.test.ts and S4 are wrong", paths: ["src/b.test.ts"], locked, approved })!;

  it("replaces a named scenario in place with its id, and leaves every other scenario exactly as it was", () => {
    const merged = mergeTestChange({ approved, only, replacements: [reword("S3", "the endpoint is gone")] });
    if (!merged.ok) throw new Error(merged.why);
    expect(merged.cases.map((c) => c.id)).toEqual(["S1", "S2", "S3", "S4"]);
    expect(merged.cases[2]).toMatchObject({ id: "S3", then: "the endpoint is gone", criterion_ref: "C1" });
    for (const at of [0, 1, 3]) expect(merged.cases[at]).toEqual(approved[at]);
  });

  it("shows what changed: the scenario before and after, and how many stayed", () => {
    const merged = mergeTestChange({ approved, only, replacements: [reword("S3", "the endpoint is gone")] });
    if (!merged.ok) throw new Error(merged.why);
    expect(merged.change).toEqual({
      reason: only.reason,
      tests: ["src/b.test.ts", "src/c.test.ts"],
      scenarios: [{ id: "S3", before: "given given S3, when when S3, then then S3", after: ["given given S3, when when S3, then the endpoint is gone"] }],
      unchanged: 3,
    });
  });

  it("gives an extra replacement for the same scenario the next free number, after the original", () => {
    const merged = mergeTestChange({ approved, only, replacements: [reword("S3", "gone for a caller"), reword("S3", "gone for an admin")] });
    if (!merged.ok) throw new Error(merged.why);
    expect(merged.cases.map((c) => c.id)).toEqual(["S1", "S2", "S3", "S5", "S4"]);
    expect(merged.change.scenarios[0]!.after).toHaveLength(2);
  });

  it("refuses an answer for a scenario that was not named", () => {
    expect(mergeTestChange({ approved, only, replacements: [reword("S1", "sneaky")] })).toMatchObject({ ok: false });
  });

  it("refuses an answer that does not say which scenario it replaces", () => {
    expect(mergeTestChange({ approved, only, replacements: [{ replaces: null, scenario: scenario("S9") }] })).toMatchObject({ ok: false });
  });

  it("refuses a replacement that moves the scenario to another criterion", () => {
    expect(mergeTestChange({ approved, only, replacements: [reword("S3", "gone", { criterion_ref: "C2" })] })).toMatchObject({ ok: false });
  });

  it("refuses an empty answer, and an answer that changes nothing", () => {
    expect(mergeTestChange({ approved, only, replacements: [] })).toMatchObject({ ok: false });
    expect(mergeTestChange({ approved, only, replacements: [{ replaces: "S3", scenario: scenario("S3") }] })).toMatchObject({ ok: false });
  });

  it("keeps a named scenario the answer says nothing about, as it was", () => {
    const wide = onlyTestsOf({ request: "src/a.test.ts", paths: ["src/a.test.ts"], locked, approved })!;
    const merged = mergeTestChange({ approved, only: wide, replacements: [reword("S2", "changed", { criterion_ref: "C2" })] });
    if (!merged.ok) throw new Error(merged.why);
    expect(merged.cases[0]).toEqual(approved[0]);
    expect(merged.cases[1]!.then).toBe("changed");
  });

  it("keeps titles unique", () => {
    const merged = mergeTestChange({ approved, only, replacements: [reword("S3", "then S1")] });
    if (!merged.ok) throw new Error(merged.why);
    expect(new Set(merged.cases.map((c) => c.title)).size).toBe(4);
    expect(merged.cases[0]!.title).toBe("then S1");
  });
});
