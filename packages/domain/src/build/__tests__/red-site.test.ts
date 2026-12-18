import { describe, expect, it } from "vitest";

import { failingLines, isValueMismatch, redSite } from "../red-site.ts";

const py = [
  "import pytest",
  "from acme.cart import total",
  "",
  "def _open(cart): pass",
  "def _add(cart, item): pass",
  "",
  "# @scenario:S2",
  "def test_s2(cart):",
  "    assert total(cart) == 0",
  "",
  "# @scenario:S3",
  "def test_s3(cart):",
  "    _open(cart)",
  "    assert total(cart) == 0",
  "    _add(cart, 'apple')",
  "    assert total(cart) == 3",
  "    cart.close()",
  "",
  "# @scenario:S4",
  "def test_s4(cart):",
  "    pass",
].join("\n");

const fail = (line: number, file = "tests/test_cart.py") => `${file}:${line}: AssertionError`;

describe("failingLines", () => {
  it("reads pytest, short traceback, vitest, jest, go and rust frames", () => {
    expect(failingLines("tests/test_cart.py:252: AssertionError", "tests/test_cart.py")).toEqual([252]);
    expect(failingLines("test_cart.py:7: in test_s8", "tests/test_cart.py")).toEqual([7]);
    expect(failingLines(" ❯ src/cart.test.ts:12:5", "src/cart.test.ts")).toEqual([12]);
    expect(failingLines("at Object.<anonymous> (src/cart.test.ts:13:5)", "src/cart.test.ts")).toEqual([13]);
    expect(failingLines("    cart_test.go:21: got 1 want 2", "pkg/cart_test.go")).toEqual([21]);
    expect(failingLines("  --> src/lib.rs:30:9", "src/lib.rs")).toEqual([30]);
  });
  it("strips colour, drops /work/ and ./, and keeps distinct lines in order", () => {
    const out = "\u001b[31m/work/tests/test_cart.py:14\u001b[0m\n./tests/test_cart.py:9: x\ntests/test_cart.py:14: y";
    expect(failingLines(out, "tests/test_cart.py")).toEqual([14, 9]);
  });
  it("ignores other files", () => {
    expect(failingLines("src/cart.py:3: in total\nother/test_cart.py.bak:4: x", "tests/test_cart.py")).toEqual([]);
  });
});

describe("redSite", () => {
  it("calls a failed assert before the last action a setup failure", () => {
    expect(redSite(fail(14), "tests/test_cart.py", py, "S3")).toEqual({ line: 14, kind: "setup" });
  });
  it("calls a failed assert in the last assert block an outcome failure", () => {
    expect(redSite(fail(16), "tests/test_cart.py", py, "S3")).toEqual({ line: 16, kind: "outcome" });
  });
  it("ignores cleanup after the last assert", () => {
    const src = py.replace("    cart.close()", "    cart.close()\n    assert total(cart) == 3");
    expect(redSite(fail(14), "tests/test_cart.py", src, "S3").kind).toBe("setup");
    expect(redSite(fail(16), "tests/test_cart.py", py, "S3").kind).toBe("outcome");
  });
  it("calls a lone assert an outcome failure", () => {
    expect(redSite(fail(9), "tests/test_cart.py", py, "S2")).toEqual({ line: 9, kind: "outcome" });
  });
  it("reads vitest and jest frames with /work/ paths", () => {
    const js = ["// @scenario:S3", "it('s3', () => {", "  open(cart);", "  expect(total(cart)).toBe(0);", "  add(cart, 'apple');", "  expect(total(cart)).toBe(3);", "});"].join("\n");
    expect(redSite(" ❯ /work/src/cart.test.ts:4:5", "src/cart.test.ts", js, "S3")).toEqual({ line: 4, kind: "setup" });
    expect(redSite("at run (src/cart.test.ts:6:5)", "src/cart.test.ts", js, "S3")).toEqual({ line: 6, kind: "outcome" });
  });
  it("calls a failure in another file or outside the range outside", () => {
    expect(redSite(fail(14, "tests/conftest.py"), "tests/test_cart.py", py, "S3")).toEqual({ line: null, kind: "outside" });
    expect(redSite(fail(2), "tests/test_cart.py", py, "S3")).toEqual({ line: null, kind: "outside" });
    expect(redSite(fail(22), "tests/test_cart.py", py, "S3")).toEqual({ line: null, kind: "outside" });
    expect(redSite("no frames", "tests/test_cart.py", py, "S3")).toEqual({ line: null, kind: "outside" });
  });
  it("calls a raise on a call line an action failure", () => {
    expect(redSite("tests/test_cart.py:15: TypeError", "tests/test_cart.py", py, "S3")).toEqual({ line: 15, kind: "action" });
  });
  it("calls two failing lines in range unknown", () => {
    expect(redSite(`${fail(14)}\n${fail(16)}`, "tests/test_cart.py", py, "S3")).toEqual({ line: null, kind: "unknown" });
  });
  it("does not count comments, headers, decorators or closing tokens as actions", () => {
    const src = ["// @scenario:S3", "it('s3', () => {", "  open(cart);", "  expect(total(cart)).toBe(0);", "  // add", "  });", "  expect(total(cart)).toBe(3);", "});"].join("\n");
    expect(redSite("src/c.test.ts:4:1", "src/c.test.ts", src, "S3").kind).toBe("outcome");
  });
  it("counts assert helpers by name", () => {
    const src = ["# @scenario:S3", "def test_s3():", "    open()", "    assert_total(0)", "    add()", "    check_total(3)"].join("\n");
    expect(redSite("t.py:4: E", "t.py", src, "S3").kind).toBe("setup");
  });
});

describe("isValueMismatch", () => {
  it.each([
    ["AssertionError: assert ['legacy'] == ['cart']", true],
    ["assert 1 != 2", true],
    ["Expected: 3\nReceived: 0", true],
    ["expect(received).toEqual(expected)", true],
    ["left == right", true],
    ["got 1, want 2", true],
    ["ImportError: no module", false],
    ["ModuleNotFoundError: x", false],
    ["NameError: x", false],
    ["SyntaxError: x", false],
    ["IndentationError: x", false],
    ["TypeError: x is not a function", false],
    ["AttributeError: x", false],
    ["ReferenceError: x", false],
    ["Cannot find module './cart'", false],
    ["fixture 'cart' not found", false],
    ["ENOENT: no such file", false],
    ["No such file or directory", false],
    ["AssertionError\nTypeError: x", false],
    ["all good", false],
  ])("%s -> %s", (output, expected) => {
    expect(isValueMismatch(output)).toBe(expected);
  });
});
