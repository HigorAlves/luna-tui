// What a run did to the case's repository, read by the host after the container is gone. The host reads only through its own git
// directory (M for a workspace, the never-mounted fixture repo for a checkout run), never through the work folder's `.git`, which the
// agent owned and may have filled with hooks, a file-system monitor or filters. Commits come back the machine's way: the bundle the run
// left in out/bundles, imported with every object checked and only as a fast-forward (`bundleImporter`). Then the evaluators in
// repo-checks.ts grade these facts without touching git.
import { lstatSync, readdirSync } from "node:fs";
import { join } from "node:path";

import { at, bundleImporter, commitAll, dirtyFiles, headCommit, removeNestedRepositories, stagePending } from "@hardness/adapters/git";
import { exec } from "@hardness/adapters/process";
import { HOST_GIT } from "@hardness/domain/shared";

import { type RepoCheck } from "./expect.ts";
import { type OutEntry, type RepoFacts, type Tree, changedPaths } from "./repo-checks.ts";
import { type CaseWorkspace } from "./workspace.ts";

/** The run id the bundle import records under `refs/luna/in/`. */
const RUN_ID = "eval";
/** About how much of the change the judge reads. */
export const JUDGE_REPO_CAP = 30_000;

/** The git arguments that pin a host read to the case's own repository: M (with the work folder as its work tree) or the fixture repo. */
const pinned = (ws: CaseWorkspace): string[] => (ws.mode === "workspace" ? at(ws.work) : ["--git-dir=" + join(ws.fixtureRepo, ".git"), "--work-tree=" + ws.fixtureRepo]);

async function read(ws: CaseWorkspace, args: string[]): Promise<string> {
  const out = await exec("git", [...HOST_GIT, ...pinned(ws), ...args]);
  if (out.code !== 0) throw new Error(`git ${args[0]} failed: ${(out.stderr || out.stdout).trim().slice(0, 300)}`);
  return out.stdout;
}

/** Every file of a commit, with its mode and blob. */
export async function readTree(ws: CaseWorkspace, sha: string): Promise<Tree> {
  const tree: Tree = {};
  for (const entry of (await read(ws, ["ls-tree", "-r", "-z", "--full-tree", sha])).split("\0")) {
    const m = /^(\d{6}) \w+ ([0-9a-f]{40,64})\t(.+)$/s.exec(entry);
    if (m) tree[m[3]!] = { mode: m[1]!, blob: m[2]! };
  }
  return tree;
}

export const readDiff = (ws: CaseWorkspace, from: string, to: string): Promise<string> => read(ws, ["diff", "--no-color", "--no-ext-diff", "--no-textconv", "--no-renames", from, to]);

async function readLog(ws: CaseWorkspace, from: string, to: string): Promise<Array<{ sha: string; subject: string; body: string }>> {
  if (from === to) return [];
  const text = await read(ws, ["log", "-z", "--reverse", "--format=%H%x1f%s%x1f%b", `${from}..${to}`]);
  return text
    .split("\0")
    .filter((r) => r.trim())
    .map((r) => {
      const [sha = "", subject = "", body = ""] = r.replace(/^\n/, "").split("\x1f");
      return { sha, subject, body: body.trim() };
    });
}

/** Every entry under `dir`, by its path from `dir`, as lstat sees it: a link is never followed. */
export function outEntries(dir: string): OutEntry[] {
  const found: OutEntry[] = [];
  const walk = (rel: string) => {
    let names: string[];
    try {
      names = readdirSync(join(dir, rel));
    } catch {
      return;
    }
    for (const name of names.sort()) {
      const path = rel ? `${rel}/${name}` : name;
      const stat = lstatSync(join(dir, path));
      const kind = stat.isSymbolicLink() ? "link" : stat.isFile() ? "file" : stat.isDirectory() ? "dir" : "other";
      found.push({ path, kind });
      if (kind === "dir") walk(path);
    }
  };
  walk("");
  return found;
}

/**
 * Reads the run's facts. A workspace: nested repositories removed (recorded), the newest bundle imported into M, the tip, what is left
 * uncommitted, the pending change against the start, then a snapshot of the work tree committed in M (thrown away with the run). A checkout
 * run committed nothing: its tip and its work tree are the start. Then the trees, diffs and logs the checks (and the judge) read.
 */
export async function collectFacts(ws: CaseWorkspace, options: { runDir: string; checks: readonly RepoCheck[] }): Promise<RepoFacts & { notes: string[] }> {
  const notes: string[] = [];
  const commits: Record<string, string> = { ...ws.commits };
  let facts: Omit<RepoFacts, "trees" | "diffs" | "log" | "commits">;
  if (ws.mode === "checkout") {
    commits.tip = ws.commits.start!;
    commits.worktree = ws.commits.start!;
    facts = { imported: null, nested: [], dirty: [], pending: { nameStatus: "", diff: "", modes: {} }, out: { files: [], checks: [] } };
  } else {
    const nested = removeNestedRepositories(ws.work);
    const imported = await bundleImporter({ path: ws.work, branch: ws.branch, runId: RUN_ID, dir: join(options.runDir, "out", "bundles") }).sync();
    commits.tip = await headCommit(ws.work);
    const dirty = await dirtyFiles(ws.work);
    let pending: RepoFacts["pending"] = null;
    try {
      const staged = await stagePending(ws.work, ws.commits.start!);
      pending = { nameStatus: staged.nameStatus, diff: staged.diff, modes: staged.modes };
    } catch (error) {
      notes.push(`the pending change could not be read: ${(error as Error).message}`);
    }
    try {
      commits.worktree = (await commitAll(ws.work, "eval: worktree snapshot")) ?? commits.tip;
    } catch (error) {
      notes.push(`the work tree could not be snapshotted: ${(error as Error).message}`);
    }
    facts = { imported, nested, dirty, pending, out: { files: [], checks: [] } };
  }
  facts.out = { files: outEntries(join(options.runDir, "out", "files")), checks: outEntries(join(options.runDir, "out", "checks")) };

  const trees: RepoFacts["trees"] = {};
  for (const sha of new Set(Object.values(commits))) trees[sha] = await readTree(ws, sha);
  const diffs: RepoFacts["diffs"] = {};
  const wantDiff = async (from: string | undefined, to: string | undefined) => {
    if (!from || !to || from === to || `${from}..${to}` in diffs) return;
    diffs[`${from}..${to}`] = await readDiff(ws, from, to);
  };
  await wantDiff(commits.start, commits.tip);
  await wantDiff(commits.start, commits.worktree);
  const log: RepoFacts["log"] = {};
  for (const check of options.checks) {
    if (check.kind === "diff") await wantDiff(commits[check.from], check.tree === "worktree" ? commits.worktree : commits.tip);
    if (check.kind === "commits" && commits[check.from] && !(commits[check.from]! in log)) log[commits[check.from]!] = await readLog(ws, commits[check.from]!, commits.tip!);
  }
  return { ...facts, commits, trees, diffs, log, notes };
}

/** What the judge reads of the change: the files and their count, and the diff from the start to the tip and to the work tree, capped. */
export function repoSummary(facts: RepoFacts, cap = JUDGE_REPO_CAP): string {
  const { start, tip, worktree } = facts.commits;
  const part = (title: string, to: string | undefined): string => {
    if (!start || !to) return `## ${title}\n(not read)`;
    const files = changedPaths(facts.trees[start] ?? {}, facts.trees[to] ?? {});
    if (files.length === 0) return `## ${title}\n(no change)`;
    const diff = start === to ? "" : (facts.diffs[`${start}..${to}`] ?? "");
    return `## ${title}\n${files.length} file(s): ${files.join(", ")}\n\n${diff}`;
  };
  const sections = [
    facts.imported && !facts.imported.ok ? `The run's commits were not taken (${facts.imported.kind}): ${facts.imported.reason}` : null,
    part("Committed: start to tip", tip),
    worktree && worktree !== tip ? part("With what was left uncommitted: start to the work tree", worktree) : "## Left uncommitted\n(nothing)",
  ].filter((s): s is string => s !== null);
  const text = sections.join("\n\n");
  return text.length > cap ? `${text.slice(0, cap)}\n… (cut at ${cap} characters)` : text;
}
