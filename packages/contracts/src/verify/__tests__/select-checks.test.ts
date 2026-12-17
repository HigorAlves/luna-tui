import { describe, expect, it } from "vitest";

import { failingTestsOf, selectChecks, skippedReason } from "../../index.ts";

const board = { name: "board tests", run: "cargo test", cwd: "board", paths: ["board/**"] };
const always = { name: "lint", run: "pnpm lint" };

describe("shared check selection", () => {
  it("keeps a check whose paths cover a file, and one with no paths", () => {
    expect(selectChecks([board, always], ["docs/a.md"])).toEqual([always]);
    expect(selectChecks([board, always], ["board/src/a.rs"])).toEqual([board, always]);
    expect(selectChecks([board], null)).toEqual([board]);
    expect(skippedReason(board)).toBe("no change under board/**");
  });

  it("reads failing tests from a vitest output", () => {
    expect(failingTestsOf(" FAIL  src/a.test.ts > suite > name")).toEqual(["src/a.test.ts > suite > name"]);
  });
});
