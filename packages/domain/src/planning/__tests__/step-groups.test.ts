import type { Slice } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { groupsOf, groupsView, independent, remaining, type StepGroup } from "../step-groups.ts";

const slice = (touchpoints: string[], needs?: number[], estLoc = 10): Slice => ({ title: "t", est_loc: estLoc, touchpoints, acceptance: [], ...(needs ? { needs } : {}) });
const stepsOf = (groups: StepGroup[]) => groups.map((g) => g.steps);

describe("groupsOf: which steps can be built apart", () => {
  it("makes one group per step when each names its own files and needs nothing", () => {
    expect(groupsOf([slice(["a.ts"], [], 5), slice(["b.ts"], [], 7), slice(["c.ts"], [], 9)])).toEqual([
      { steps: [1], files: ["a.ts"], estLoc: 5, needs: [] },
      { steps: [2], files: ["b.ts"], estLoc: 7, needs: [] },
      { steps: [3], files: ["c.ts"], estLoc: 9, needs: [] },
    ]);
  });

  it("puts a plain chain in one group: B needs only A, and B is the only step that needs A", () => {
    expect(stepsOf(groupsOf([slice(["a.ts"], []), slice(["b.ts"], [1]), slice(["c.ts"], [2]), slice(["x.ts"], [])]))).toEqual([[1, 2, 3], [4]]);
  });

  it("does not join a need that is not a plain chain: it orders the groups, and the group lists the steps it needs", () => {
    const groups = groupsOf([slice(["a.ts"], []), slice(["b.ts"], [1]), slice(["c.ts"], [1]), slice(["d.ts"], [2, 3])]);
    expect(groups).toEqual([
      { steps: [1], files: ["a.ts"], estLoc: 10, needs: [] },
      { steps: [2], files: ["b.ts"], estLoc: 10, needs: [1] },
      { steps: [3], files: ["c.ts"], estLoc: 10, needs: [1] },
      { steps: [4], files: ["d.ts"], estLoc: 10, needs: [2, 3] },
    ]);
  });

  it("makes a foundation step, ten leaves and a last step twelve groups: one ready at first, ten after it, the last at the end", () => {
    const leaves = Array.from({ length: 10 }, (_, i) => slice([`leaf${i}.ts`], [1]));
    const groups = groupsOf([slice(["base.ts"], []), ...leaves, slice(["last.ts"], Array.from({ length: 10 }, (_, i) => i + 2))]);
    expect(groups).toHaveLength(12);
    const done = new Set<number>();
    expect(stepsOf(independent(groups, 20, done))).toEqual([[1]]);
    done.add(1);
    expect(independent(groups, 20, done)).toHaveLength(10);
    expect(independent(groups, 3, done)).toHaveLength(3);
    for (let s = 2; s <= 11; s++) done.add(s);
    expect(stepsOf(independent(groups, 20, done))).toEqual([[12]]);
    done.add(12);
    expect(independent(groups, 20, done)).toEqual([]);
  });

  it("puts steps that share a file in one group, even when neither needs the other", () => {
    expect(stepsOf(groupsOf([slice(["a.ts", "x.ts"], []), slice(["b.ts"], []), slice(["x.ts"], [])]))).toEqual([[1, 3], [2]]);
  });

  it("collapses groups that need each other in a circle after the joins by file", () => {
    // 1 and 4 share a file; 2 and 3 need 1 and 4 needs both: group {1,4} needs 2 and 3, and each of them needs it.
    const groups = groupsOf([slice(["a.ts"], []), slice(["b.ts"], [1]), slice(["c.ts"], [1]), slice(["a.ts"], [2, 3]), slice(["e.ts"], [])]);
    expect(groups.map((g) => [g.steps, g.needs])).toEqual([[[1, 2, 3, 4], []], [[5], []]]);
    // A longer circle, collapsed in more than one round.
    const long = groupsOf([slice(["a.ts"], []), slice(["b.ts"], [1]), slice(["c.ts"], [1]), slice(["d.ts"], [2, 3]), slice(["a.ts"], [4]), slice(["e.ts"], [])]);
    expect(stepsOf(long)).toEqual([[1, 2, 3, 4, 5], [6]]);
  });

  it("reads a path as the same file whatever its case or a leading ./ , and a folder as holding the files under it", () => {
    expect(stepsOf(groupsOf([slice(["src/A.ts"], []), slice(["./src/a.ts"], []), slice(["other/b.ts"], [])]))).toEqual([[1, 2], [3]]);
    expect(stepsOf(groupsOf([slice(["src/ui"], []), slice(["src/ui/cart.tsx"], []), slice(["src/api/x.ts"], [])]))).toEqual([[1, 2], [3]]);
  });

  it("joins every step into one group when a step's files are unknown, a folder (trailing slash) or a glob, and others need it or it needs nothing", () => {
    expect(stepsOf(groupsOf([slice(["a.ts"], []), slice([], []), slice(["b.ts"], [])]))).toEqual([[1, 2, 3]]);
    expect(stepsOf(groupsOf([slice(["a.ts"], []), slice(["src/ui/"], []), slice(["b.ts"], [2])]))).toEqual([[1, 2, 3]]);
    expect(stepsOf(groupsOf([slice(["a.ts"], []), slice(["src/**/*.ts"], []), slice(["b.ts"], [2])]))).toEqual([[1, 2, 3]]);
    expect(stepsOf(groupsOf([slice(["a.ts"], []), slice(["/etc/x"], [])]))).toEqual([[1, 2]]);
  });

  it("makes a last step with unknown files that needs earlier steps and that none needs a group of its own that needs every other step", () => {
    const groups = groupsOf([slice(["a.ts"], []), slice(["b.ts"], []), slice(["c.ts"], [1]), slice(["docs/"], [1, 2, 3])]);
    expect(groups).toEqual([
      { steps: [1, 3], files: ["a.ts", "c.ts"], estLoc: 20, needs: [] },
      { steps: [2], files: ["b.ts"], estLoc: 10, needs: [] },
      { steps: [4], files: ["docs/"], estLoc: 10, needs: [1, 2, 3] },
    ]);
    // Even when it names no file at all and its needs are fewer than the plan: it waits for every other step.
    expect(groupsOf([slice(["a.ts"], []), slice(["b.ts"], []), slice([], [1])]).at(-1)).toMatchObject({ steps: [3], needs: [1, 2] });
    // Another unknown step that is needed still joins everything it can.
    expect(stepsOf(groupsOf([slice(["a.ts"], []), slice(["b.ts"], []), slice(["x/*"], [1]), slice(["c.ts"], [3])]))).toEqual([[1, 2, 3, 4]]);
  });

  it("puts a step with no needs at all in the group of the step before it: a plan from before this is one group", () => {
    expect(stepsOf(groupsOf([slice(["a.ts"]), slice(["b.ts"]), slice(["c.ts"])]))).toEqual([[1, 2, 3]]);
    // A step that says `[]` is a statement; the next one that says nothing follows it.
    expect(stepsOf(groupsOf([slice(["a.ts"], []), slice(["b.ts"], []), slice(["c.ts"])]))).toEqual([[1], [2, 3]]);
  });

  it("treats lockfiles and package manifests as shared: every step touching one is in one group", () => {
    const groups = groupsOf([slice(["pkg-a/package.json"], []), slice(["x.ts"], []), slice(["pkg-b/package.json"], []), slice(["go.sum"], []), slice(["req/requirements-dev.txt"], [])]);
    expect(stepsOf(groups)).toEqual([[1, 3, 4, 5], [2]]);
  });

  it("ignores a need that names a step that is not an earlier one, and survives an empty plan", () => {
    expect(groupsOf([slice(["a.ts"], [1, 5]), slice(["b.ts"], [3])]).map((g) => [g.steps, g.needs])).toEqual([[[1], []], [[2], []]]);
    expect(groupsOf([])).toEqual([]);
  });

  it("orders groups by their first step, with sorted steps and files", () => {
    expect(stepsOf(groupsOf([slice(["a.ts"], []), slice(["b.ts"], []), slice(["a.ts"], [])]))).toEqual([[1, 3], [2]]);
  });
});

describe("groupsOf: properties over random plans", () => {
  // A small deterministic generator: the same seeds every run.
  const rng = (seed: number) => () => ((seed = (seed * 1664525 + 1013904223) % 4294967296) / 4294967296);
  const files = ["a.ts", "b.ts", "c.ts", "d/e.ts", "d/f.ts", "g.ts", "h.ts", "i.ts", "package.json", "src/", "x/*.ts", "pnpm-lock.yaml"];
  const plan = (seed: number): Slice[] => {
    const next = rng(seed);
    const count = 1 + Math.floor(next() * 10);
    return Array.from({ length: count }, (_, i) => {
      const touched = Array.from({ length: 1 + Math.floor(next() * 2) }, () => files[Math.floor(next() * (next() < 0.92 ? 9 : files.length))]!);
      const roll = next();
      const needs = roll < 0.1 ? undefined : Array.from({ length: Math.floor(next() * 3) }, () => 1 + Math.floor(next() * (i + 1)));
      return slice(touched, needs, 1 + Math.floor(next() * 50));
    });
  };
  /** Whether the groups' needs have a circle: no order of the groups lets each come after the groups it needs. */
  const circular = (groups: StepGroup[]): boolean => {
    const groupOf = new Map(groups.flatMap((g, gi) => g.steps.map((s) => [s, gi] as const)));
    const left = new Set(groups.keys());
    for (let progress = true; progress && left.size > 0; ) {
      progress = false;
      for (const gi of [...left]) {
        if (groups[gi]!.needs.every((n) => !left.has(groupOf.get(n)!) || groupOf.get(n) === gi)) {
          left.delete(gi);
          progress = true;
        }
      }
    }
    return left.size > 0;
  };

  it("every step in one group, no plain file in two, a need in the group or listed, no circle, stable, over 200 seeded plans", () => {
    for (let seed = 1; seed <= 200; seed++) {
      const at = `seed ${seed}`;
      const slices = plan(seed);
      const groups = groupsOf(slices);
      expect(groups.flatMap((g) => g.steps).sort((a, b) => a - b), at).toEqual(slices.map((_, i) => i + 1));
      const owner = new Map<string, number>();
      // A last step with unknown files is a group of its own that waits for every other step, so its files cannot be built at the same time as another group's.
      const unknownStep = (s: number) => slices[s - 1]!.touchpoints.length === 0 || slices[s - 1]!.touchpoints.some((f) => f.endsWith("/") || f.includes("*"));
      groups.filter((g) => groups.length === 1 || !g.steps.some(unknownStep)).forEach((g, gi) => g.files.filter((f) => !f.endsWith("/") && !f.includes("*")).forEach((f) => {
        if (owner.has(f)) expect(owner.get(f), `${at}: file ${f}`).toBe(gi);
        owner.set(f, gi);
      }));
      const groupOf = new Map(groups.flatMap((g, gi) => g.steps.map((s) => [s, gi] as const)));
      slices.forEach((s, i) => (s.needs ?? []).filter((n) => n >= 1 && n <= i).forEach((n) => {
        const group = groups[groupOf.get(i + 1)!]!;
        expect(groupOf.get(n) === groupOf.get(i + 1) || group.needs.includes(n), `${at}: step ${i + 1} needs ${n}`).toBe(true);
      }));
      for (const g of groups) {
        expect(g.needs, at).toEqual([...new Set(g.needs)].sort((a, b) => a - b));
        for (const n of g.needs) expect(g.steps.includes(n), `${at}: group ${g.steps} lists its own step ${n}`).toBe(false);
      }
      expect(circular(groups), at).toBe(false);
      expect(groups.map((g) => g.steps[0]), at).toEqual([...groups.map((g) => g.steps[0]!)].sort((a, b) => a - b));
      expect(groups.reduce((sum, g) => sum + g.estLoc, 0), at).toBe(slices.reduce((sum, s) => sum + s.est_loc, 0));
      expect(groupsOf(slices), at).toEqual(groups);
      expect(groupsOf(structuredClone(slices)), at).toEqual(groups);
      // Run to the end by always taking what is ready: every step gets built, and nothing is ready before its needs are done.
      const done = new Set<number>();
      for (let guard = 0; done.size < slices.length && guard < 100; guard++) {
        const ready = independent(groups, 3, done);
        expect(ready.length, `${at}: something is ready (done ${[...done]})`).toBeGreaterThan(0);
        for (const g of ready) {
          g.needs.forEach((n) => expect(done.has(n), `${at}: group ${g.steps} ran before its need ${n}`).toBe(true));
          g.steps.forEach((s) => done.add(s));
        }
      }
      expect(done.size, at).toBe(slices.length);
    }
  });
});

describe("remaining and independent", () => {
  const groups: StepGroup[] = [
    { steps: [1, 2], files: ["a.ts", "b.ts"], estLoc: 40, needs: [] },
    { steps: [3], files: ["c.ts"], estLoc: 10, needs: [1] },
    { steps: [4, 5, 6], files: ["d.ts"], estLoc: 90, needs: [] },
  ];

  it("keeps the groups with undone steps, with their undone steps and the needs not yet done", () => {
    expect(remaining(groups, new Set([1, 3, 4]))).toEqual([
      { steps: [2], files: ["a.ts", "b.ts"], estLoc: 20, needs: [] },
      { steps: [5, 6], files: ["d.ts"], estLoc: 60, needs: [] },
    ]);
    expect(remaining(groups, new Set([2]))[1]).toEqual({ steps: [3], files: ["c.ts"], estLoc: 10, needs: [1] });
    expect(remaining(groups, new Set([1]))[1]).toEqual({ steps: [3], files: ["c.ts"], estLoc: 10, needs: [] });
    expect(remaining(groups, new Set())).toEqual(groups);
    expect(remaining(groups, new Set([1, 2, 3, 4, 5, 6]))).toEqual([]);
  });

  it("does not change what it was given", () => {
    const copy = structuredClone(groups);
    remaining(groups, new Set([1]));
    independent(groups, 2, new Set());
    expect(groups).toEqual(copy);
  });

  it("takes the n largest groups whose needs are done, largest first, ties by more steps then the earlier first step", () => {
    expect(stepsOf(independent(groups, 5, new Set()))).toEqual([[4, 5, 6], [1, 2]]);
    expect(stepsOf(independent(groups, 5, new Set([1])))).toEqual([[4, 5, 6], [1, 2], [3]]);
    expect(stepsOf(independent(groups, 1, new Set([1])))).toEqual([[4, 5, 6]]);
    expect(independent(groups, 0, new Set([1]))).toEqual([]);
    expect(independent([], 3, new Set())).toEqual([]);
    const tied: StepGroup[] = [
      { steps: [1], files: ["a"], estLoc: 5, needs: [] },
      { steps: [2], files: ["b"], estLoc: 5, needs: [] },
      { steps: [3, 4], files: ["c"], estLoc: 5, needs: [] },
    ];
    expect(stepsOf(independent(tied, 3, new Set()))).toEqual([[3, 4], [1], [2]]);
  });

  it("leaves a group whose steps are all done out: there is nothing to run", () => {
    expect(stepsOf(independent(groups, 5, new Set([1, 2, 4, 5, 6])))).toEqual([[3]]);
  });
});

describe("groupsView: what the plan gate shows", () => {
  it("counts the groups, sizes them in steps in group order, and names the largest", () => {
    const groups = groupsOf([slice(["a.ts"], []), slice(["b.ts"], [1]), slice(["c.ts"], []), slice(["d.ts"], [3]), slice(["e.ts"], [])]);
    expect(groupsView(groups)).toEqual({ count: 3, sizes: [2, 2, 1], largest: 2 });
    expect(groupsView([])).toEqual({ count: 0, sizes: [], largest: 0 });
  });
});
