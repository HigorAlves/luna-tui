import { describe, expect, it } from "vitest";

import { failingTestsOf, isTestOutcomeLine, missingToolIn, missingToolNote, testsAgainstBase } from "../failing-tests.ts";

describe("failingTestsOf", () => {
  it("reads vitest, with the turbo package and without colour", () => {
    const out = "@acme/api:test:unit:  \u001b[41m FAIL \u001b[49m src/a.test.ts > suite > one\n@acme/api:test:unit:  FAIL  src/a.test.ts > suite > one";
    expect(failingTestsOf(out)).toEqual(["@acme/api:src/a.test.ts > suite > one"]);
  });
  it("reads jest", () => expect(failingTestsOf("  ● Cart › adds an item\n")).toEqual(["Cart › adds an item"]));
  it("reads pytest", () => expect(failingTestsOf("FAILED tests/test_a.py::test_one - AssertionError: x")).toEqual(["tests/test_a.py::test_one"]));
  it("reads go", () => expect(failingTestsOf("--- FAIL: TestOne (0.00s)\nFAIL\tpkg\t0.01s")).toEqual(["TestOne"]));
  it("reads cargo", () => expect(failingTestsOf("test parser::tests::one ... FAILED\ntest parser::tests::two ... ok")).toEqual(["parser::tests::one"]));
  it("reads unittest", () => expect(failingTestsOf("FAIL: test_one (mod.Case)")).toEqual(["test_one (mod.Case)"]));
  it("gives no test for a runner it does not know", () => expect(failingTestsOf("not ok 1 - widget renders\nnot ok 2 - widget closes")).toEqual([]));
});

describe("testsAgainstBase", () => {
  it("quarantines tests on both and keeps the card's own", () => {
    const base = "FAILED t.py::a\nFAILED t.py::b";
    expect(testsAgainstBase("FAILED t.py::b\nFAILED t.py::c", base)).toEqual({ quarantined: ["t.py::b"], own: ["t.py::c"] });
  });
  it("is null when a side names no test, so the text compare stays", () => {
    expect(testsAgainstBase("FAILED t.py::a", "exited (129)")).toBeNull();
    expect(testsAgainstBase("not ok 1 - x", "FAILED t.py::a")).toBeNull();
  });
});

describe("isTestOutcomeLine", () => {
  it("covers a test line and a total, not another failure", () => {
    expect(isTestOutcomeLine("pkg:test: FAIL src/a.test.ts > x")).toBe(true);
    expect(isTestOutcomeLine("pkg:test: Tests  2 failed | 667 passed (669)")).toBe(true);
    expect(isTestOutcomeLine("error TS2322: bad type")).toBe(false);
  });
});

describe("missingToolIn", () => {
  it.each([
    ["sh: 1: widget: not found", "widget"],
    ["Error: spawn widget ENOENT", "widget"],
    ["bash: widget: command not found", "widget"],
    ['exec: "widget": executable file not found in $PATH', "widget"],
  ])("names the tool in %s", (text, tool) => expect(missingToolIn(text)).toEqual({ tool }));
  it("says a tool is missing when none is named", () => expect(missingToolIn("check exited (127)")).toEqual({ tool: null }));
  it("is null for an ordinary failure", () => expect(missingToolIn("FAILED t.py::a")).toBeNull());
  it("points at the repository's image", () => expect(missingToolNote("lint", "widget")).toMatch(/devcontainer.*sandbox\.image\.base/));
});
