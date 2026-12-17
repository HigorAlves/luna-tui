import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { describe, expect, it } from "vitest";

import type { ReviewContext } from "@hardness/contracts";

import { reviewRadiusOf } from "../pr-review.ts";

const graphDir = () => {
  const dir = mkdtempSync(join(tmpdir(), "radius-"));
  mkdirSync(join(dir, "graphify-out"));
  const nodes = [
    { id: "a", source_file: "src/a.ts" },
    { id: "b", source_file: "src/b.ts" },
    { id: "c", source_file: "src/c.ts" },
  ];
  // b and c import a.
  const links = [
    { source: "b", target: "a" },
    { source: "c", target: "a" },
  ];
  writeFileSync(join(dir, "graphify-out", "graph.json"), JSON.stringify({ nodes, links }));
  return dir;
};

const review = (paths: string[]) => ({ files: paths.map((path) => ({ path, additions: 1, deletions: 0 })) }) as ReviewContext;

describe("the blast radius of a pull request", () => {
  it("lists the files that depend on the changed files, as Verify does", async () => {
    const radius = reviewRadiusOf({ currentDir: () => graphDir() });
    expect(await radius("/repo", review(["src/a.ts"]))).toEqual(["src/b.ts", "src/c.ts"]);
  });

  it("is empty without a graph, a repository path or a readable graph", async () => {
    expect(await reviewRadiusOf({ currentDir: () => null })("/repo", review(["src/a.ts"]))).toEqual([]);
    expect(await reviewRadiusOf({ currentDir: () => graphDir() })(null, review(["src/a.ts"]))).toEqual([]);
    expect(await reviewRadiusOf({ currentDir: () => mkdtempSync(join(tmpdir(), "empty-")) })("/repo", review(["src/a.ts"]))).toEqual([]);
  });
});
