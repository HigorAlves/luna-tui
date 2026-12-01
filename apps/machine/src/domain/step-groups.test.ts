import type { Slice } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { groupsOf, groupsView, independent, remaining, type StepGroup } from "./step-groups.ts";

const slice = (touchpoints: string[], needs?: number[], estLoc = 10): Slice => ({ title: "t", est_loc: estLoc, touchpoints, acceptance: [], ...(needs ? { needs } : {}) });

describe("groupsOf: which steps can be built apart", () => {
  it("makes one group per step when each names its own files and needs nothing", () => {
    const groups = groupsOf([slice(["a.ts"], [], 5), slice(["b.ts"], [], 7), slice(["c.ts"], [], 9)]);
    expect(groups).toEqual([
      { steps: [1], files: ["a.ts"], estLoc: 5 },
      { steps: [2], files: ["b.ts"], estLoc: 7 },
      { steps: [3], files: ["c.ts"], estLoc: 9 },
    ]);
  });

  it("puts a step with the one it needs in one group, and carries the need through a chain", () => {
    const groups = groupsOf([slice(["a.ts"], []), slice(["b.ts"], [1]), slice(["c.ts"], []), slice(["d.ts"], [2])]);
    expect(groups.map((g) => g.steps)).toEqual([[1, 2, 4], [3]]);
    expect(groups[0]!.files).toEqual(["a.ts", "b.ts", "d.ts"]);
  });

  it("puts steps that share a file in one group, even when neither needs the other", () => {
    expect(groupsOf([slice(["a.ts", "x.ts"], []), slice(["b.ts"], []), slice(["x.ts"], [])]).map((g) => g.steps)).toEqual([[1, 3], [2]]);
  });

  it("reads a path as the same file whatever its case or a leading ./ , and a folder as holding the files under it", () => {
    expect(groupsOf([slice(["src/A.ts"], []), slice(["./src/a.ts"], []), slice(["other/b.ts"], [])]).map((g) => g.steps)).toEqual([[1, 2], [3]]);
    expect(groupsOf([slice(["src/ui"], []), slice(["src/ui/cart.tsx"], []), slice(["src/api/x.ts"], [])]).map((g) => g.steps)).toEqual([[1, 2], [3]]);
  });

  it("joins every step into one group when a step's files are unknown, a folder (trailing slash) or a glob", () => {
    expect(groupsOf([slice(["a.ts"], []), slice([], []), slice(["b.ts"], [])]).map((g) => g.steps)).toEqual([[1, 2, 3]]);
    expect(groupsOf([slice(["a.ts"], []), slice(["src/ui/"], []), slice(["b.ts"], [])]).map((g) => g.steps)).toEqual([[1, 2, 3]]);
    expect(groupsOf([slice(["a.ts"], []), slice(["src/**/*.ts"], []), slice(["b.ts"], [])]).map((g) => g.steps)).toEqual([[1, 2, 3]]);
    expect(groupsOf([slice(["a.ts"], []), slice(["/etc/x"], [])]).map((g) => g.steps)).toEqual([[1, 2]]);
  });

  it("puts a step with no needs at all in the group of the step before it: a plan from before this is one group", () => {
    expect(groupsOf([slice(["a.ts"]), slice(["b.ts"]), slice(["c.ts"])]).map((g) => g.steps)).toEqual([[1, 2, 3]]);
    // A step that says `[]` is a statement; the next one that says nothing follows it.
    expect(groupsOf([slice(["a.ts"], []), slice(["b.ts"], []), slice(["c.ts"])]).map((g) => g.steps)).toEqual([[1], [2, 3]]);
  });

  it("treats lockfiles and package manifests as shared: every step touching one is in one group", () => {
    const groups = groupsOf([slice(["pkg-a/package.json"], []), slice(["x.ts"], []), slice(["pkg-b/package.json"], []), slice(["go.sum"], []), slice(["req/requirements-dev.txt"], [])]);
    expect(groups.map((g) => g.steps)).toEqual([[1, 3, 4, 5], [2]]);
  });

  it("ignores a need that names a step that is not an earlier one, and survives an empty plan", () => {
    expect(groupsOf([slice(["a.ts"], [1, 5]), slice(["b.ts"], [3])]).map((g) => g.steps)).toEqual([[1], [2]]);
    expect(groupsOf([])).toEqual([]);
  });

  it("orders groups by their first step, with sorted steps and files", () => {
    const groups = groupsOf([slice(["a.ts"], []), slice(["b.ts"], []), slice(["a.ts"], [])]);
    expect(groups.map((g) => g.steps)).toEqual([[1, 3], [2]]);
  });
});

describe("groupsOf: properties over random plans", () => {
  // A small deterministic generator: the same seeds every run.
  const rng = (seed: number) => () => ((seed = (seed * 1664525 + 1013904223) % 4294967296) / 4294967296);
  const files = ["a.ts", "b.ts", "c.ts", "d/e.ts", "d/f.ts", "g.ts", "package.json", "src/", "x/*.ts", "pnpm-lock.yaml"];
  const plan = (seed: number): Slice[] => {
    const next = rng(seed);
    const count = 1 + Math.floor(next() * 9);
    return Array.from({ length: count }, (_, i) => {
      const touched = Array.from({ length: Math.floor(next() * 3) }, () => files[Math.floor(next() * (next() < 0.8 ? 7 : files.length))]!);
      const roll = next();
      const needs = roll < 0.3 ? undefined : Array.from({ length: Math.floor(next() * 3) }, () => 1 + Math.floor(next() * (i + 1)));
      return slice(touched, needs, 1 + Math.floor(next() * 50));
    });
  };

  for (let seed = 1; seed <= 150; seed++) {
    it(`seed ${seed}: every step in exactly one group, no file in two groups, a needed step in the same group, stable`, () => {
      const slices = plan(seed);
      const groups = groupsOf(slices);
      const stepsSeen = groups.flatMap((g) => g.steps).sort((a, b) => a - b);
      expect(stepsSeen).toEqual(slices.map((_, i) => i + 1));
      const owner = new Map<string, number>();
      groups.forEach((g, gi) => g.files.forEach((f) => {
        const key = f.toLowerCase();
        if (owner.has(key)) expect(owner.get(key), `file ${f}`).toBe(gi);
        owner.set(key, gi);
      }));
      const groupOf = new Map(groups.flatMap((g, gi) => g.steps.map((s) => [s, gi] as const)));
      slices.forEach((s, i) => (s.needs ?? []).filter((n) => n >= 1 && n <= i).forEach((n) => expect(groupOf.get(n), `step ${i + 1} needs ${n}`).toBe(groupOf.get(i + 1))));
      expect(groups.map((g) => g.steps[0])).toEqual([...groups.map((g) => g.steps[0]!)].sort((a, b) => a - b));
      expect(groups.reduce((sum, g) => sum + g.estLoc, 0)).toBe(slices.reduce((sum, s) => sum + s.est_loc, 0));
      expect(groupsOf(slices)).toEqual(groups);
      expect(groupsOf(structuredClone(slices))).toEqual(groups);
    });
  }
});

describe("remaining and independent", () => {
  const groups: StepGroup[] = [
    { steps: [1, 2], files: ["a.ts", "b.ts"], estLoc: 40 },
    { steps: [3], files: ["c.ts"], estLoc: 10 },
    { steps: [4, 5, 6], files: ["d.ts"], estLoc: 90 },
  ];

  it("keeps the groups with undone steps, with their undone steps only", () => {
    expect(remaining(groups, new Set([1, 3, 4]))).toEqual([
      { steps: [2], files: ["a.ts", "b.ts"], estLoc: 20 },
      { steps: [5, 6], files: ["d.ts"], estLoc: 60 },
    ]);
    expect(remaining(groups, new Set())).toEqual(groups);
    expect(remaining(groups, new Set([1, 2, 3, 4, 5, 6]))).toEqual([]);
  });

  it("does not change what it was given", () => {
    const copy = structuredClone(groups);
    remaining(groups, new Set([1]));
    independent(groups, 2);
    expect(groups).toEqual(copy);
  });

  it("takes the n largest groups, largest first, ties by the earlier first step; fewer than n when fewer are left", () => {
    expect(independent(groups, 2).map((g) => g.steps)).toEqual([[4, 5, 6], [1, 2]]);
    expect(independent(groups, 9).map((g) => g.steps)).toEqual([[4, 5, 6], [1, 2], [3]]);
    expect(independent(groups, 0)).toEqual([]);
    expect(independent([], 3)).toEqual([]);
    const tied: StepGroup[] = [{ steps: [1], files: ["a"], estLoc: 5 }, { steps: [2], files: ["b"], estLoc: 5 }, { steps: [3, 4], files: ["c"], estLoc: 5 }];
    expect(independent(tied, 3).map((g) => g.steps)).toEqual([[3, 4], [1], [2]]);
  });
});

describe("groupsView: what the plan gate shows", () => {
  it("counts the groups, sizes them in steps in group order, and names the largest", () => {
    const groups = groupsOf([slice(["a.ts"], []), slice(["b.ts"], [1]), slice(["c.ts"], []), slice(["d.ts"], [2, 3]), slice(["e.ts"], [])]);
    expect(groupsView(groups)).toEqual({ count: 2, sizes: [4, 1], largest: 4 });
    const apart = groupsOf([slice(["a.ts"], []), slice(["b.ts"], [1]), slice(["c.ts"], []), slice(["d.ts"], [3]), slice(["e.ts"], [])]);
    expect(groupsView(apart)).toEqual({ count: 3, sizes: [2, 2, 1], largest: 2 });
    expect(groupsView([])).toEqual({ count: 0, sizes: [], largest: 0 });
  });
});
