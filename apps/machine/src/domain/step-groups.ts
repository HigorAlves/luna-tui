// Which steps of a plan can be built apart (RFC 0014). Pure: slices in, groups out.
//
// Two steps are in one group when one needs the other, when they share a file, or when either's files are not
// known (none named, or a path that is not a plain file: a glob, an absolute path, a folder written with a
// trailing slash). A folder written without one is read as a file that holds every path under it. Lockfiles and
// package manifests are one shared file for every step that touches one. A step with no `needs` at all (a plan
// from before the planner said) belongs to the group of the step before it, so such a plan is one group.
import { isPlainRepoPath, type Slice } from "@hardness/contracts";

import { installReads } from "./env-hash.ts";

/** Steps built together. `steps` are 1-based and ascending; `files` are the paths the steps name; `estLoc` their estimated size. */
export interface StepGroup {
  steps: number[];
  files: string[];
  estLoc: number;
}

/** A path as compared: no leading `./`, no trailing slash on a plain path, case folded (a checkout may ignore case). */
const keyOf = (path: string): string => path.replace(/^(\.\/)+/, "").toLowerCase();

/** Not a path the machine can treat as one file: a folder with a trailing slash, `.`, or anything `isPlainRepoPath` refuses. */
const unknownPath = (path: string): boolean => !isPlainRepoPath(path) || path.endsWith("/") || keyOf(path) === "." || keyOf(path) === "";

/** `inner` is `outer` or lies under it as a folder. */
const within = (inner: string, outer: string): boolean => inner === outer || inner.startsWith(`${outer}/`);

class Sets {
  private readonly parent: number[];
  constructor(size: number) {
    this.parent = Array.from({ length: size }, (_, i) => i);
  }
  find(i: number): number {
    let root = i;
    while (this.parent[root] !== root) root = this.parent[root]!;
    for (let at = i; this.parent[at] !== root; ) {
      const up = this.parent[at]!;
      this.parent[at] = root;
      at = up;
    }
    return root;
  }
  union(a: number, b: number): void {
    const [x, y] = [this.find(a), this.find(b)];
    // The lower index stays the root, so a group is named by its first step.
    if (x !== y) this.parent[Math.max(x, y)] = Math.min(x, y);
  }
}

/** The groups of a plan's steps, ordered by their first step. Every step is in exactly one group and no file is in two. */
export function groupsOf(slices: Slice[]): StepGroup[] {
  const count = slices.length;
  const sets = new Sets(count);
  const keys = slices.map((s) => [...new Set(s.touchpoints.filter((p) => !unknownPath(p)).map(keyOf))]);
  const unknown = slices.map((s) => s.touchpoints.length === 0 || s.touchpoints.some(unknownPath));

  slices.forEach((slice, i) => {
    // Needs: earlier steps only; anything else is no need (the plan check names it).
    for (const n of slice.needs ?? []) if (Number.isInteger(n) && n >= 1 && n <= i) sets.union(i, n - 1);
    // No statement at all: with the step before.
    if (slice.needs === undefined && i > 0) sets.union(i, i - 1);
  });

  const firstUnknown = unknown.indexOf(true);
  // Steps whose files are unknown may touch anything: they join every step.
  if (firstUnknown >= 0) for (let i = 0; i < count; i++) sets.union(i, firstUnknown);

  // Shared files: the same path, a folder and what lies under it, and every manifest or lockfile as one.
  const holder = new Map<string, number>();
  let manifest = -1;
  keys.forEach((paths, i) => {
    for (const path of paths) {
      if (installReads(path)) {
        if (manifest >= 0) sets.union(i, manifest);
        else manifest = i;
      }
      const seen = holder.get(path);
      if (seen !== undefined) sets.union(i, seen);
      else holder.set(path, i);
    }
  });
  // A bare folder and the files under it: compare each held path with every other as a prefix.
  const held = [...holder.entries()];
  for (const [outer, owner] of held) for (const [inner, other] of held) if (outer !== inner && within(inner, outer)) sets.union(owner, other);

  const byRoot = new Map<number, StepGroup>();
  slices.forEach((slice, i) => {
    const root = sets.find(i);
    const group = byRoot.get(root) ?? { steps: [], files: [], estLoc: 0 };
    group.steps.push(i + 1);
    for (const path of slice.touchpoints) if (!group.files.includes(path)) group.files.push(path);
    group.estLoc += slice.est_loc;
    byRoot.set(root, group);
  });
  return [...byRoot.values()].sort((a, b) => a.steps[0]! - b.steps[0]!).map((g) => ({ ...g, files: [...g.files].sort() }));
}

/** What the plan gate shows of the groups: how many, each one's size in steps (in group order) and the most steps in one. */
export function groupsView(groups: StepGroup[]): { count: number; sizes: number[]; largest: number } {
  const sizes = groups.map((g) => g.steps.length);
  return { count: groups.length, sizes, largest: Math.max(0, ...sizes) };
}

/** The groups that still have steps not in `doneSteps`, each with its undone steps only; its size scales with the share of its steps left. */
export function remaining(groups: StepGroup[], doneSteps: ReadonlySet<number>): StepGroup[] {
  return groups.flatMap((group) => {
    const steps = group.steps.filter((s) => !doneSteps.has(s));
    if (steps.length === 0) return [];
    if (steps.length === group.steps.length) return [{ steps: [...group.steps], files: [...group.files], estLoc: group.estLoc }];
    return [{ steps, files: [...group.files], estLoc: Math.round((group.estLoc * steps.length) / group.steps.length) }];
  });
}

/** Up to `n` groups to run at once: the largest first (by size, then by steps, then by the earlier first step), so the longest job starts first. */
export function independent(groups: StepGroup[], n: number): StepGroup[] {
  if (!(n >= 1)) return [];
  return [...groups]
    .sort((a, b) => b.estLoc - a.estLoc || b.steps.length - a.steps.length || a.steps[0]! - b.steps[0]!)
    .slice(0, Math.floor(n))
    .map((g) => ({ steps: [...g.steps], files: [...g.files], estLoc: g.estLoc }));
}
