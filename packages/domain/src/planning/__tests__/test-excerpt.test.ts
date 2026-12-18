import { describe, expect, it } from "vitest";

import { EXCERPT_CHARS, numberedExcerpt, scenarioTestRange, testExcerpt } from "../test-excerpt.ts";

const file = ["import { it } from 'vitest';", "// @scenario:S1", "it('one', () => {", "  expect(1).toBe(2);", "});", "// @scenario:S10", "it('ten', () => {", "  expect(10).toBe(11);", "});"].join("\n");

describe("testExcerpt", () => {
  it("cuts from the scenario's tag to the next scenario's", () => {
    expect(testExcerpt(file, "S1")).toBe("// @scenario:S1\nit('one', () => {\n  expect(1).toBe(2);\n});");
  });
  it("does not take S10 for S1", () => {
    expect(testExcerpt(file, "S10")).toContain("expect(10)");
    expect(testExcerpt(file, "S10")).not.toContain("expect(1)");
  });
  it("gives the head of the file when no line carries the tag", () => {
    expect(testExcerpt(file, "S7")).toBe(file);
  });
  it("is capped", () => {
    expect(testExcerpt(`// @scenario:S1\n${"x".repeat(EXCERPT_CHARS + 1000)}`, "S1")).toHaveLength(EXCERPT_CHARS);
  });
});

describe("scenarioTestRange", () => {
  it("gives the 1-based lines from the tag to the line before the next tag", () => {
    expect(scenarioTestRange(file, "S1")).toEqual({ start: 2, end: 5 });
  });
  it("runs to the end of the file for the last tag", () => {
    expect(scenarioTestRange(file, "S10")).toEqual({ start: 6, end: 9 });
  });
  it("does not take S10 for S1, and gives null for an unknown tag", () => {
    expect(scenarioTestRange("// @scenario:S10\nx", "S1")).toBeNull();
    expect(scenarioTestRange(file, "S7")).toBeNull();
  });
});

describe("numberedExcerpt", () => {
  it("prefixes the real file line numbers and marks one line", () => {
    expect(numberedExcerpt(file, "S1", 4)).toBe(["  2 | // @scenario:S1", "  3 | it('one', () => {", "> 4 |   expect(1).toBe(2);", "  5 | });"].join("\n"));
  });
  it("marks nothing without a mark, and gives null for an unknown tag", () => {
    expect(numberedExcerpt(file, "S1")).not.toMatch(/^>/m);
    expect(numberedExcerpt(file, "S7")).toBeNull();
  });
  it("is capped", () => {
    expect(numberedExcerpt(`// @scenario:S1\n${"x".repeat(EXCERPT_CHARS + 1000)}`, "S1")!.length).toBeLessThanOrEqual(EXCERPT_CHARS);
  });
});
