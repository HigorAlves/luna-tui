// Which steps of a plan can be built apart, and in what order (RFC 0014). Pure: slices in, groups out.
//
// Two steps are in one group when they share a file, when either's files are not known, when a step says nothing
// about `needs` (it follows the step before it, so a plan from before the planner said is one group), or when they are
// a plain chain: B needs only A, and B is the only step that needs A. Any other need does not join groups, it orders
// them: a group lists the steps outside it that its steps need. Groups that need each other in a circle are one group.
//
// Files: a path is a plain file when `isPlainRepoPath` says so and it has no trailing slash. A folder written without
// a slash is read as a file that holds every path under it. Lockfiles and package manifests count as one shared file
// for every step that touches one. Case and a leading `./` do not tell two paths apart.
//
// Unknown files (none named, a glob, a folder with a slash, an absolute path) may touch anything, so such a step joins
// every step, with one exception: a step that needs earlier steps and that none needs (a last "docs and whole-branch
// checks" step) is a group of its own that needs every other step.
import { isPlainRepoPath, type Slice } from "@hardness/contracts";

import { installReads } from "@domain/shared/env-hash.ts";

/** Steps built together. `steps` are 1-based and ascending; `files` the paths the steps name; `estLoc` their estimated size;
 *  `needs` the 1-based steps outside the group that its steps need, ascending: the group waits for them. */
export interface StepGroup {
  steps: number[];
  files: string[];
  estLoc: number;
  needs: number[];
}

/** A path as compared: no leading `./`, case folded (a checkout may ignore case). */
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

/** The groups of a plan's steps, ordered by their first step. Every step is in exactly one group, no plain file is in two groups
 *  that can run together, and no groups wait for each other in a circle. */
export function groupsOf(slices: Slice[]): StepGroup[] {
  const count = slices.length;
  const sets = new Sets(count);
  // The earlier steps each step needs (0-based): anything else the planner wrote is no need.
  const needed = slices.map((slice, i) => [...new Set((slice.needs ?? []).filter((n) => Number.isInteger(n) && n >= 1 && n <= i).map((n) => n - 1))]);
  const unknown = slices.map((s) => s.touchpoints.length === 0 || s.touchpoints.some(unknownPath));
  const neededBy = (of: number): number[] => needed.flatMap((list, i) => (list.includes(of) ? [i] : []));
  // A last step with unknown files: it needs earlier steps and none needs it. It is left out of every join and waits for the rest.
  const tail = slices.map((_, i) => unknown[i]! && needed[i]!.length > 0 && neededBy(i).length === 0);
  const apart = (i: number): boolean => tail[i]!;

  slices.forEach((slice, i) => {
    if (apart(i)) return;
    // No statement at all: with the step before.
    if (slice.needs === undefined && i > 0 && !apart(i - 1)) sets.union(i, i - 1);
    // A plain chain: this step needs only A, and nobody else (the last steps that wait for everything aside) needs A.
    const [only] = needed[i]!;
    if (needed[i]!.length === 1 && only !== undefined && !apart(only)) {
      const others = neededBy(only).filter((j) => !apart(j));
      if (others.length === 1) sets.union(i, only);
    }
  });

  // Steps whose files are unknown may touch anything: they join every step that is not a last step on its own.
  const firstUnknown = unknown.findIndex((is, i) => is && !apart(i));
  if (firstUnknown >= 0) for (let i = 0; i < count; i++) if (!apart(i)) sets.union(i, firstUnknown);

  // Shared files: the same path, a folder and what lies under it, and every manifest or lockfile as one.
  const holder = new Map<string, number>();
  let manifest = -1;
  slices.forEach((slice, i) => {
    if (apart(i)) return;
    for (const path of new Set(slice.touchpoints.filter((p) => !unknownPath(p)).map(keyOf))) {
      if (installReads(path)) {
        if (manifest >= 0) sets.union(i, manifest);
        else manifest = i;
      }
      const seen = holder.get(path);
      if (seen !== undefined) sets.union(i, seen);
      else holder.set(path, i);
    }
  });
  const held = [...holder.entries()];
  for (const [outer, owner] of held) for (const [inner, other] of held) if (outer !== inner && within(inner, outer)) sets.union(owner, other);

  // What each step waits for: the steps it needs; a last step on its own waits for every other step.
  const waits = slices.map((_, i) => (apart(i) ? slices.map((_, j) => j).filter((j) => j !== i) : needed[i]!));
  // Groups that wait for each other in a circle are one group, until there is no circle.
  for (let merged = true; merged; ) {
    merged = false;
    const roots = [...new Set(slices.map((_, i) => sets.find(i)))];
    const edges = new Map<number, Set<number>>(roots.map((r) => [r, new Set<number>()]));
    waits.forEach((list, i) => list.forEach((j) => sets.find(i) !== sets.find(j) && edges.get(sets.find(i))!.add(sets.find(j))));
    // Reachability by walking: plans have a handful of groups, not thousands.
    const reaches = (from: number, to: number): boolean => {
      const seen = new Set<number>([from]);
      const queue = [from];
      for (let at = queue.pop(); at !== undefined; at = queue.pop()) {
        for (const next of edges.get(at) ?? []) {
          if (next === to) return true;
          if (!seen.has(next)) (seen.add(next), queue.push(next));
        }
      }
      return false;
    };
    for (const a of roots) for (const b of roots) if (a < b && sets.find(a) === a && sets.find(b) === b && reaches(a, b) && reaches(b, a)) (sets.union(a, b), (merged = true));
  }

  const byRoot = new Map<number, StepGroup>();
  slices.forEach((slice, i) => {
    const root = sets.find(i);
    const group = byRoot.get(root) ?? { steps: [], files: [], estLoc: 0, needs: [] };
    group.steps.push(i + 1);
    for (const path of slice.touchpoints) if (!group.files.includes(path)) group.files.push(path);
    group.estLoc += slice.est_loc;
    for (const j of waits[i]!) if (sets.find(j) !== root && !group.needs.includes(j + 1)) group.needs.push(j + 1);
    byRoot.set(root, group);
  });
  return [...byRoot.values()]
    .sort((a, b) => a.steps[0]! - b.steps[0]!)
    .map((g) => ({ ...g, files: [...g.files].sort(), needs: [...g.needs].sort((a, b) => a - b) }));
}

/** What the plan gate shows of the groups: how many, each one's size in steps (in group order) and the most steps in one. */
export function groupsView(groups: StepGroup[]): { count: number; sizes: number[]; largest: number } {
  const sizes = groups.map((g) => g.steps.length);
  return { count: groups.length, sizes, largest: Math.max(0, ...sizes) };
}

/** The groups that still have steps not in `doneSteps`, each with its undone steps and the steps it needs that are not done; its size scales with the share of its steps left. */
export function remaining(groups: StepGroup[], doneSteps: ReadonlySet<number>): StepGroup[] {
  return groups.flatMap((group) => {
    const steps = group.steps.filter((s) => !doneSteps.has(s));
    if (steps.length === 0) return [];
    const needs = group.needs.filter((s) => !doneSteps.has(s));
    const estLoc = steps.length === group.steps.length ? group.estLoc : Math.round((group.estLoc * steps.length) / group.steps.length);
    return [{ steps, files: [...group.files], estLoc, needs }];
  });
}

/** Up to `n` groups to run at once: those with a step not done and every need done, the largest first (by size, then by steps, then by the earlier first step), so the longest job starts first. */
export function independent(groups: StepGroup[], n: number, doneSteps: ReadonlySet<number>): StepGroup[] {
  if (!(n >= 1)) return [];
  return groups
    .filter((g) => g.steps.some((s) => !doneSteps.has(s)) && g.needs.every((s) => doneSteps.has(s)))
    .sort((a, b) => b.estLoc - a.estLoc || b.steps.length - a.steps.length || a.steps[0]! - b.steps[0]!)
    .slice(0, Math.floor(n))
    .map((g) => ({ steps: [...g.steps], files: [...g.files], estLoc: g.estLoc, needs: [...g.needs] }));
}
