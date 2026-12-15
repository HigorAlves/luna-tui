import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { fileCheckResults } from "../check-results.ts";

describe("fileCheckResults", () => {
  it("keeps a pass with its commit and base, and forgets a check once it fails, so it always runs again", async () => {
    const book = fileCheckResults(mkdtempSync(join(tmpdir(), "check-results-")));
    await book.record("t1", { passed: [{ name: "unit", commit: "c1", base: "b1" }, { name: "lint", commit: "c1", base: "b1" }], failed: [] });
    expect(await book.read("t1")).toEqual({ unit: { commit: "c1", base: "b1" }, lint: { commit: "c1", base: "b1" } });
    await book.record("t1", { passed: [], failed: ["unit"] });
    expect(await book.read("t1")).toEqual({ lint: { commit: "c1", base: "b1" } });
    expect(await book.read("other")).toEqual({});
  });
});
