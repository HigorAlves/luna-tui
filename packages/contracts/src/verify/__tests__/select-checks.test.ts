import { describe, expect, it } from "vitest";

import { failingTestsOf, selectChecks, skippedReason } from "../../index.ts";

const board = { name: "board tests", run: "cargo test", cwd: "board", paths: ["board/**"] };
const machine = { name: "machine tests", run: "pnpm test", cwd: "machine", paths: ["machine/**", "contracts/**"] };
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

  it("keeps a check whose paths the change touches, and one with no paths always", () => {
    expect(selectChecks([board, machine, always], ["board/src/ui.rs"])).toEqual([board, always]);
    expect(selectChecks([board, machine, always], ["contracts/src/stage.ts", "docs/api.md"])).toEqual([machine, always]);
  });

  it("runs everything when the change is unknown, so an empty diff never skips a check by accident", () => {
    expect(selectChecks([board, machine, always], null)).toEqual([board, machine, always]);
  });

  it("matches a glob the way .gitignore readers expect: ** spans directories, * stays inside one", () => {
    const deep = { name: "d", run: "x", paths: ["src/**/*.test.ts"] };
    const shallow = { name: "s", run: "x", paths: ["src/*.ts"] };
    expect(selectChecks([deep, shallow], ["src/a/b/c.test.ts"])).toEqual([deep]);
    expect(selectChecks([deep, shallow], ["src/c.ts"])).toEqual([shallow]);
  });
});
