import { describe, expect, it } from "vitest";

import { commonModeFailure, machineRedLines, testFacts, testPassedInRun } from "../machine-red.ts";

const source = ["import pytest", "", "# @scenario:S1", "def test_total_is_zero(cart):", "    assert total(cart) == 0", "", "# @scenario:S2", "def test_export(cart):", "    assert export(cart) == []"].join("\n");
const failing = ["============ FAILURES ============", "___ test_export ___", "    def test_export(cart):", ">       assert export(cart) == []", "E       NameError: name 'export' is not defined", "tests/test_cart.py:9: NameError", "FAILED tests/test_cart.py::test_export - NameError"].join("\n");

describe("machineRedLines", () => {
  it("cuts the runner's lines around the frame that is inside the scenario's test", () => {
    const lines = machineRedLines(failing, "tests/test_cart.py", source, "S2")!;
    expect(lines).toContain("NameError: name 'export'");
    expect(lines).toContain("tests/test_cart.py:9");
  });
  it("is null when no frame is in the scenario's range", () => {
    expect(machineRedLines(failing, "tests/test_cart.py", source, "S1")).toBeNull();
  });
});

describe("testPassedInRun", () => {
  it("is true for a verbose PASSED line of the test", () => {
    expect(testPassedInRun("tests/test_cart.py::test_total_is_zero PASSED\ntests/test_cart.py::test_export FAILED", "tests/test_cart.py", source, "S1")).toBe(true);
  });
  it("is true for a clean run that names the file and counts passes", () => {
    expect(testPassedInRun("tests/test_cart.py ..\n2 passed in 0.1s", "tests/test_cart.py", source, "S1")).toBe(true);
  });
  it("is false when the run shows a failure in the test or says nothing about it", () => {
    expect(testPassedInRun(failing, "tests/test_cart.py", source, "S2")).toBe(false);
    expect(testPassedInRun("1 passed", "tests/test_cart.py", source, "S1")).toBe(false);
    expect(testPassedInRun("tests/test_cart.py ..F\n1 failed, 2 passed", "tests/test_cart.py", source, "S1")).toBe(false);
  });
});

describe("testFacts", () => {
  it("reads the language from the extension and the runner from the repo's commands", () => {
    expect(testFacts("tests/test_cart.py")).toEqual({ language: "python", runner: "pytest" });
    expect(testFacts("web/cart.test.ts", ["pnpm exec vitest run"])).toEqual({ language: "typescript", runner: "vitest" });
    expect(testFacts("web/cart.test.ts", [])).toEqual({ language: "typescript" });
  });
});

describe("commonModeFailure", () => {
  const two = [
    ...["# @scenario:S1", "def test_total_is_zero(cart):", "    assert total(cart) == 0", ""],
    ...["# @scenario:S2", "def test_export(cart):", "    assert export(cart) == []"],
  ].join("\n");
  const scenarios = [
    { id: "S1", file: "tests/test_cart.py", source: two },
    { id: "S2", file: "tests/test_cart.py", source: two },
  ];
  const run = (first: string, second: string) =>
    [
      "___ test_total_is_zero ___",
      "    def test_total_is_zero(cart):",
      ">       assert total(cart) == 0",
      `E       ${first}`,
      "tests/test_cart.py:3: ProgrammingError",
      "___ test_export ___",
      "    def test_export(cart):",
      ">       assert export(cart) == []",
      `E       ${second}`,
      "tests/test_cart.py:7: ProgrammingError",
    ].join("\n");
  const table = "pymysql.err.ProgrammingError: (1146, \"Table 'acme.cases' doesn't exist\")";

  it("returns the error line that every scenario's lines share", () => {
    expect(commonModeFailure(run(table, table), scenarios)).toBe(table);
  });
  it("is null when the scenarios fail with different errors", () => {
    expect(commonModeFailure(run(table, "assert [1] == []"), scenarios)).toBeNull();
  });
  it("is null for one scenario, or when a scenario has no lines in the run", () => {
    expect(commonModeFailure(run(table, table), scenarios.slice(0, 1))).toBeNull();
    expect(commonModeFailure("nothing here", scenarios)).toBeNull();
  });
});
