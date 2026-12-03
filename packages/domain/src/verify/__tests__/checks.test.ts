import { describe, expect, it } from "vitest";

import { checkCommand, reachOf, selectChecks } from "../checks.ts";

const board = { name: "board tests", run: "cargo test", cwd: "board", paths: ["board/**"] };
const machine = { name: "machine tests", run: "pnpm test", cwd: "machine", paths: ["machine/**", "contracts/**"] };
const always = { name: "lint", run: "pnpm lint" };

describe("selectChecks", () => {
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

describe("checkCommand", () => {
  it("runs the line through sh in its cwd, so a check can be any shell line a person would type", () => {
    expect(checkCommand(board)).toEqual({ name: "board tests", cmd: "cargo test (in board)", argv: ["sh", "-c", "cd 'board' && cargo test"], secrets: [] });
    expect(checkCommand(always)).toEqual({ name: "lint", cmd: "pnpm lint", argv: ["sh", "-c", "pnpm lint"], secrets: [] });
  });
});

describe("checkCommand and secrets", () => {
  it("carries the names a check declares, and none for a check that declares none", () => {
    expect(checkCommand({ name: "t", run: "x", secrets: ["DB_URL"] }).secrets).toEqual(["DB_URL"]);
    expect(checkCommand({ name: "t", run: "x" }).secrets).toEqual([]);
  });
});

describe("reachOf", () => {
  it("is the changed files and the files the graph names for them", () => {
    expect(reachOf(["web/a.ts"], ["api/b.ts"])).toEqual(["web/a.ts", "api/b.ts"]);
    expect(reachOf(["README.md", "web/a.test.ts"], ["api/b.ts"])).toEqual(["README.md", "web/a.test.ts", "api/b.ts"]);
  });

  it("is the changed files alone when every one is documentation: the graph ties a README to every source file that mentions it", () => {
    expect(reachOf([".github/README.md"], ["machine/src/application/repo-docs.ts"])).toEqual([".github/README.md"]);
    expect(reachOf(["docs/a.md", "docs/guide/b.mdx"], ["web/a.ts"])).toEqual(["docs/a.md", "docs/guide/b.mdx"]);
  });

  it("is unknown (null) when the change is unknown, and the impact of an empty change is kept as given", () => {
    expect(reachOf(null, ["web/a.ts"])).toBeNull();
    expect(reachOf([], ["web/a.ts"])).toEqual(["web/a.ts"]);
  });
});
