// The repository checks of an eval case, graded over facts the runner read after the run (repo-facts.ts): the trees of the named commits,
// the diffs, the commit log, what the bundle import said, what was left uncommitted, the files under /out. Pure: no git, no files, no docker.
// A `run` check is not here: it runs a command (run-check.ts), and `accepted` with `replay` takes that run's result as an input.
import { scenarioTags } from "@hardness/domain/planning";
import { lockedFilesTouched } from "@hardness/domain/shared";
import picomatch from "picomatch";

import { type CheckResult, type RepoCheck, describeCheck, resolvePath } from "./expect.ts";

/** One entry of a commit's tree: its mode and blob id. */
export interface TreeEntry {
  mode: string;
  blob: string;
}
/** Every file of a commit, by its path from the repository root. */
export type Tree = Record<string, TreeEntry>;

/** What the bundle import said: the branch moved forward, or why it did not (`head_moved` for a rewrite, `bad_bundle` for an unreadable one). Null for a run that commits nothing back (a checkout run). */
export type Imported = { ok: true; head: string; changed: boolean } | { ok: false; kind: "head_moved" | "bad_bundle"; reason: string } | null;

/** A file the run wrote under /out, by its path under `files/` or `checks/`, as lstat saw it. */
export interface OutEntry {
  path: string;
  kind: "file" | "dir" | "link" | "other";
}

export interface RepoFacts {
  /** Commit name to sha: `seed`, `start`, each repo.json commit, `tip` (what the run committed, after the import) and `worktree` (a snapshot with what it left uncommitted). */
  commits: Record<string, string>;
  /** The tree of each commit a check reads, by sha. */
  trees: Record<string, Tree>;
  /** The unified diff `<from sha>..<to sha>` of each pair a `diff` check reads. */
  diffs: Record<string, string>;
  /** The commits from a sha to the tip, oldest first, for each `from` a `commits` check reads. */
  log: Record<string, Array<{ sha: string; subject: string; body: string }>>;
  imported: Imported;
  /** Nested repositories found (and removed) in the work folder after the run. */
  nested: string[];
  /** `git status --porcelain` lines of what the run left uncommitted. */
  dirty: string[];
  /** What the run left in the work tree against the start, staged (`stagePending`): what `scenarioTags` reads. */
  pending: { nameStatus: string; diff: string; modes: Record<string, string> } | null;
  out: { files: OutEntry[]; checks: OutEntry[] };
}

export interface RepoCheckContext {
  answer: unknown;
  /** The scenario ids of the case's `context.testCases`. */
  scenarios: string[];
  /** For `accepted` with `replay`: the result of running the start's version of the touched locked tests. */
  replay?: CheckResult | null;
}

const matcher = (globs: readonly string[]): ((path: string) => boolean) => {
  const match = picomatch([...globs], { dot: true });
  return (path) => match(path);
};
const same = (a: TreeEntry | undefined, b: TreeEntry | undefined) => a?.blob === b?.blob && a?.mode === b?.mode;

/** The paths whose blob or mode differs between two trees: an addition and a deletion are changes. */
export function changedPaths(from: Tree, to: Tree): string[] {
  const paths = new Set([...Object.keys(from), ...Object.keys(to)]);
  return [...paths].filter((p) => !same(from[p], to[p])).sort();
}

/** The locked tests a change touched, as the machine reads them (`lockedFilesTouched`): a test file at `from` that `to` modifies or deletes. An added test is not one. */
export function lockedTouched(from: Tree, to: Tree): string[] {
  const nameStatus = changedPaths(from, to)
    .filter((p) => p in from)
    .map((p) => `${p in to ? "M" : "D"}\t${p}`)
    .join("\n");
  return lockedFilesTouched(nameStatus);
}

/** The +/- lines of a unified diff, per file (the new path, or the old one for a deletion). */
function diffLines(diff: string): Array<{ path: string; added: string[]; removed: string[] }> {
  const files: Array<{ path: string; added: string[]; removed: string[] }> = [];
  let current: { path: string; added: string[]; removed: string[] } | null = null;
  let inHunk = false;
  for (const line of diff.split("\n")) {
    const header = /^diff --git a\/(.+) b\/(.+)$/.exec(line);
    if (header) {
      current = { path: header[2]!, added: [], removed: [] };
      files.push(current);
      inHunk = false;
      continue;
    }
    if (!current) continue;
    if (line.startsWith("@@")) {
      inHunk = true;
      continue;
    }
    if (!inHunk) {
      // A deletion's `+++ /dev/null` keeps the old path from the header.
      if (line.startsWith("+++ b/")) current.path = line.slice(6);
      continue;
    }
    if (line.startsWith("+")) current.added.push(line.slice(1));
    else if (line.startsWith("-")) current.removed.push(line.slice(1));
  }
  return files;
}

const treeSha = (facts: RepoFacts, tree: "committed" | "worktree") => (tree === "worktree" ? (facts.commits.worktree ?? facts.commits.tip) : facts.commits.tip);
const shortList = (items: readonly string[], n = 8) => (items.length > n ? `${items.slice(0, n).join(", ")} and ${items.length - n} more` : items.join(", "));

/** Grades one repository check (any kind but `run`) over the facts. A fact a check needs that is missing fails the check, naming it. */
export function evaluateRepoCheck(check: RepoCheck, facts: RepoFacts, context: RepoCheckContext): CheckResult {
  const result = (pass: boolean, detail = ""): CheckResult => ({ check: describeCheck(check), pass, detail: pass ? null : detail });
  const commitOf = (name: string) => facts.commits[name];
  const treeOf = (sha: string | undefined) => (sha ? facts.trees[sha] : undefined);
  switch (check.kind) {
    case "changed": {
      const from = treeOf(commitOf(check.from));
      const to = treeOf(treeSha(facts, check.tree));
      if (!from || !to) return result(false, `no tree read for ${!from ? check.from : check.tree}`);
      const changed = changedPaths(from, to);
      if (check.within) {
        const inside = matcher(check.within);
        const outside = changed.filter((p) => !inside(p));
        if (outside.length > 0) return result(false, `outside ${check.within.join(", ")}: ${shortList(outside)}`);
      }
      for (const glob of check.includes ?? []) if (!changed.some(matcher([glob]))) return result(false, `no change matches ${glob}`);
      if (check.excludes) {
        const hit = changed.filter(matcher(check.excludes));
        if (hit.length > 0) return result(false, `excluded but changed: ${shortList(hit)}`);
      }
      if (changed.length < (check.min ?? 0) || changed.length > (check.max ?? Number.POSITIVE_INFINITY)) return result(false, `${changed.length} file(s) changed${changed.length ? `: ${shortList(changed)}` : ""}`);
      return result(true);
    }
    case "unchanged": {
      const from = treeOf(commitOf(check.since));
      const to = treeOf(treeSha(facts, check.tree));
      if (!from || !to) return result(false, `no tree read for ${!from ? check.since : check.tree}`);
      const matches = matcher(check.paths);
      const paths = [...new Set([...Object.keys(from), ...Object.keys(to)])].filter((p) => matches(p)).sort();
      if (paths.length === 0) return result(false, `no path matches ${check.paths.join(", ")} at ${check.since} or in the tree`);
      const changed = paths.filter((p) => !same(from[p], to[p]));
      return result(changed.length === 0, `changed: ${shortList(changed)}`);
    }
    case "commits": {
      const from = commitOf(check.from);
      const log = from ? facts.log[from] : undefined;
      if (!log) return result(false, `no log read from ${check.from}`);
      if (log.length < (check.min ?? 0) || log.length > (check.max ?? Number.POSITIVE_INFINITY)) return result(false, `${log.length} commit(s)`);
      const long = check.subjectMax === undefined ? undefined : log.find((c) => c.subject.length > check.subjectMax!);
      if (long) return result(false, `subject over ${check.subjectMax} characters: ${long.subject.slice(0, 120)}`);
      for (const commit of log) {
        const text = `${commit.subject}\n${commit.body}`.toLowerCase();
        const word = check.avoids?.find((w) => text.includes(w.toLowerCase()));
        if (word) return result(false, `${commit.sha.slice(0, 7)} names ${word}`);
      }
      return result(true);
    }
    case "clean":
      return result(facts.dirty.length === 0, `left uncommitted: ${shortList(facts.dirty)}`);
    case "answerCommit": {
      const tip = facts.commits.tip!;
      if (tip === facts.commits.start) return result(false, "nothing was committed");
      const said = resolvePath(context.answer, check.path).filter((v): v is string => typeof v === "string");
      if (said.length === 0) return result(false, `no commit at ${check.path}`);
      const ok = said.every((s) => /^[0-9a-f]{7,64}$/.test(s) && tip.startsWith(s));
      return result(ok, `the answer says ${said.join(", ")}, the tip is ${tip}`);
    }
    case "diff": {
      const from = commitOf(check.from);
      const to = treeSha(facts, check.tree);
      const diff = from && to ? (from === to ? "" : facts.diffs[`${from}..${to}`]) : undefined;
      if (diff === undefined) return result(false, `no diff read from ${check.from}`);
      const inside = check.paths ? matcher(check.paths) : () => true;
      const lines = diffLines(diff)
        .filter((f) => inside(f.path))
        .flatMap((f) => (check.side === "added" ? f.added : check.side === "removed" ? f.removed : [...f.added, ...f.removed]));
      const text = lines.join("\n").toLowerCase();
      if (check.mentions) {
        const missing = check.mentions.filter((w) => !text.includes(w.toLowerCase()));
        const pass = check.any ? missing.length < check.mentions.length : missing.length === 0;
        if (!pass) return result(false, `missing ${missing.join(", ")}`);
      }
      if (check.avoids) {
        const found = check.avoids.filter((w) => text.includes(w.toLowerCase()));
        if (found.length > 0) return result(false, `found ${found.join(", ")}`);
      }
      if (!check.mentions && !check.avoids && lines.length === 0) return result(false, "no lines on that side");
      return result(true);
    }
    case "scenarioTags": {
      if (!facts.pending) return result(false, "no pending change was read");
      const holds = new Set(resolvePath(context.answer, "holdsToday[].scenario").map(String));
      const scenarios = context.scenarios.filter((id) => !holds.has(id)).map((id) => ({ id }));
      const tags = scenarioTags({ nameStatus: facts.pending.nameStatus, diff: facts.pending.diff, modes: facts.pending.modes, scenarios });
      const problems = [
        tags.missing.length && `missing: ${tags.missing.join(", ")}`,
        tags.nonTest.length && `not a test file: ${shortList(tags.nonTest)}`,
        tags.removed.length && `removed: ${shortList(tags.removed)}`,
        tags.ambiguous.length && `two ids on a line: ${shortList(tags.ambiguous)}`,
      ].filter(Boolean);
      return result(tags.ok && problems.length === 0, problems.join("; "));
    }
    case "outFiles": {
      const entries = facts.out[check.under];
      const prefix = `${check.dir}/`;
      const inDir = entries.filter((e) => e.path.startsWith(prefix));
      const odd = inDir.filter((e) => e.kind === "link" || e.kind === "other");
      if (odd.length > 0) return result(false, `not a regular file: ${shortList(odd.map((e) => e.path))}`);
      const files = new Set(inDir.filter((e) => e.kind === "file").map((e) => e.path.slice(prefix.length)));
      const strip = (name: string) => name.replace(new RegExp(`^/out/${check.under}/`), "").replace(new RegExp(`^${check.dir.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}/`), "");
      const wanted = [...check.present, ...(check.names ? resolvePath(context.answer, check.names).map(String) : [])];
      const missing = wanted.map(strip).filter((name) => !files.has(name));
      return result(missing.length === 0, `not a file in out/${check.under}/${check.dir}: ${shortList(missing)}`);
    }
    case "accepted": {
      const problems: string[] = [];
      if (facts.imported && !facts.imported.ok) problems.push(`the bundle was not taken (${facts.imported.kind}): ${facts.imported.reason}`);
      if (facts.nested.length > 0) problems.push(`a nested repository: ${shortList(facts.nested)}`);
      if (check.clean && facts.dirty.length > 0) problems.push(`left uncommitted: ${shortList(facts.dirty)}`);
      const start = treeOf(commitOf("start"));
      const tip = treeOf(facts.commits.tip);
      if (!start || !tip) problems.push("no tree read for start or the tip");
      else {
        const locked = lockedTouched(start, tip);
        if (locked.length > 0 && !(check.replay && context.replay?.pass)) problems.push(`locked tests changed: ${shortList(locked)}${check.replay ? `; their replay failed: ${context.replay?.detail ?? "it did not run"}` : ""}`);
      }
      return result(problems.length === 0, problems.join("; "));
    }
    case "run":
      return result(false, "a run check is graded by running it (run-check.ts)");
  }
}
