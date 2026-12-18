// Task worktrees on the host. Each task gets its own branch and checkout; the agent works
// there through a bind mount, and the machine commits on the host.
import { existsSync, lstatSync, readFileSync, realpathSync, rmSync, statSync } from "node:fs";

import { basename, dirname, join, resolve } from "node:path";

import { branchLinkOf, jiraBranch, slug } from "@hardness/domain/jira";
import { DEFAULT_JIRA_BRANCH } from "@hardness/domain/projects";
import { rustTestRegions } from "@hardness/domain/verify";
import { addedLinesOf, formattingOnly, removedLinesOf } from "@hardness/domain/build";
import { exec, execOrThrow } from "@adapters/process/exec.ts";
import { slugOfRemote } from "@hardness/domain/github";
import { BASE_REF, HOST_GIT, isBranchName } from "@hardness/domain/shared";
import { assertNoNestedRepository, at, isUnderWorkspaces, machineGitDir } from "./machine-repo.ts";
import { type GitExec, type RebaseOptions, type RebaseResult, type Workspace } from "@hardness/application/shared";

export { slugOfRemote };

export { slug };

/** Branch and checkout path for a task, in the `<dir>/<repo>/<branch>` layout. A
 *  Jira-linked task takes the repo's `jira.branch` pattern (`{type}/{key}` by default, so
 *  `bug/PLAT-123`); every other task `task/<id8>-<slug>`. The checkout folder is the branch
 *  with `/` as `-`, so `bug/PLAT-123` lives in `<repo>/bug-PLAT-123`. */
export function workspaceFor(
  task: { id: string; title: string; route?: string; jira?: import("@hardness/contracts").JiraLink | null; source?: import("@hardness/contracts").TaskSource | null; card?: { splitFrom?: string; splitPart?: { n: number } } | null },
  repoPath: string,
  worktreesDir: string,
  jiraPattern?: string,
): Workspace {
  // A part of a split: the branch is built from ids alone, never a word of the title a model wrote.
  const part = task.card?.splitFrom && task.card.splitPart ? `task/${task.id.slice(0, 8)}-part-${task.card.splitPart.n}-of-${task.card.splitFrom.slice(0, 8)}` : null;
  if (part) return { branch: part, path: join(worktreesDir, basename(repoPath), part.replaceAll("/", "-")) };
  const linked = jiraBranch({ id: task.id, title: task.title, route: task.route ?? "feature", jira: task.jira ?? null, source: task.source ?? null }, jiraPattern);
  const branch = linked ?? `task/${task.id.slice(0, 8)}-${slug(task.title)}`;
  return { branch, path: join(worktreesDir, basename(repoPath), branch.replaceAll("/", "-")) };
}

/**
 * The workspace the pipeline owns for a task that has none yet: `workspaceFor`, except that a
 * linked task whose pattern names a branch the repo already has (an older task on the same
 * issue, or a person's) gets the task id appended, so no two tasks ever share a branch. A
 * pattern with `{id}` or `{slug}` already tells tasks apart and is left alone.
 */
export async function ownedWorkspace(task: Parameters<typeof workspaceFor>[0], repoPath: string, worktreesDir: string, jiraPattern: string = DEFAULT_JIRA_BRANCH): Promise<Workspace> {
  const plain = workspaceFor(task, repoPath, worktreesDir, jiraPattern);
  const linked = branchLinkOf({ jira: task.jira ?? null, source: task.source ?? null }) !== null;
  if (!linked || jiraPattern.includes("{id}") || jiraPattern.includes("{slug}")) return plain;
  if (!(await branchExists(repoPath, plain.branch))) return plain;
  return workspaceFor(task, repoPath, worktreesDir, `${jiraPattern}-{id}`);
}

/** The repo's default branch: what `origin/HEAD` points at, else the branch the checkout is on; null when neither is known. */
export async function defaultBranch(repoPath: string): Promise<string | null> {
  const head = await exec("git", [...HOST_GIT, "-C", repoPath, "symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"]);
  if (head.code === 0) return head.stdout.trim().replace(/^refs\/remotes\/origin\//, "") || null;
  const current = await exec("git", [...HOST_GIT, "-C", repoPath, "symbolic-ref", "--quiet", "--short", "HEAD"]);
  return current.code === 0 ? current.stdout.trim() || null : null;
}

const FETCH_TIMEOUT = 60_000;

/** The config key of the parent's branch name, beside `BASE_REF` (the stacked card's base commit): only the host writes either. */
const BASE_KEY = "luna.baseBranch";

/** What the card's repository records of its stack: the base commit and the parent's branch name (null for a card that never had one, or that left its stack). */
export async function stackOf(path: string): Promise<{ sha: string | null; branch: string | null }> {
  const sha = await exec("git", [...HOST_GIT, ...at(path), "rev-parse", "--verify", "--quiet", `${BASE_REF}^{commit}`]);
  const branch = await exec("git", [...HOST_GIT, ...at(path), "config", "--local", "--get", BASE_KEY]);
  const name = branch.code === 0 ? branch.stdout.trim() : "";
  return { sha: sha.code === 0 && /^[0-9a-f]{40,64}$/.test(sha.stdout.trim()) ? sha.stdout.trim() : null, branch: isBranchName(name) ? name : null };
}

const hasGitlink = (raw: { code: number; stdout: string }): boolean => raw.code !== 0 || /^:\d{6} 160000 /m.test(raw.stdout);

/** Whether the change from `from` to `to` (from their merge base) adds or changes a gitlink (mode 160000) in the user's repository: a nested repository a stack must not carry in. Unreadable counts as yes. */
export async function repoAddsGitlink(run: GitExec, repoPath: string, from: string, to: string): Promise<boolean> {
  const mb = await run("git", [...HOST_GIT, "-C", repoPath, "merge-base", from, to]);
  const since = mb.code === 0 && mb.stdout.trim() ? mb.stdout.trim() : from;
  return hasGitlink(await run("git", [...HOST_GIT, "-C", repoPath, "diff", "--raw", "--no-renames", since, to]));
}

/** The same in a card's own repository (`from` and `to` are refs or commits there). */
async function workspaceAddsGitlink(run: GitExec, path: string, from: string, to: string): Promise<boolean> {
  const mb = await run("git", [...HOST_GIT, ...at(path), "merge-base", from, to]);
  const since = mb.code === 0 && mb.stdout.trim() ? mb.stdout.trim() : from;
  return hasGitlink(await run("git", [...HOST_GIT, ...at(path), "diff", "--raw", "--no-renames", since, to]));
}

const failed = (stage: string, out: { code: number; stdout: string; stderr: string }): RebaseResult => ({ ok: false, error: `${stage} failed: ${(out.stderr || out.stdout).trim() || `exit code ${out.code}`}`, conflicts: [] });

const conflictsOf = (out: { stdout: string }): string[] => out.stdout.split("\n").map((l) => l.trim()).filter(Boolean);

/** The files git refused to touch because the work tree has them changed ("Your local changes to the following files would be overwritten by …"), one per tab-indented line. */
function overwrittenIn(said: string): string[] {
  const at = said.search(/local changes to the following files would be overwritten/i);
  if (at < 0) return [];
  const files: string[] = [];
  for (const line of said.slice(at).split("\n").slice(1)) {
    if (!/^\t\S/.test(line)) break;
    files.push(line.trim());
  }
  return files;
}

async function defaultTarget(defaultBranchOf: (repoPath: string) => Promise<string | null>, repoPath: string): Promise<string | RebaseResult> {
  const base = await defaultBranchOf(repoPath);
  return !base || !isBranchName(base) ? { ok: false, error: `no usable default branch: ${JSON.stringify(base ?? null)}`, conflicts: [] } : base;
}

/** The rebase of a card that is, or was, stacked: `--onto <onto> refs/luna/base` replays only the card's own commits; aborted when it stops (the folder is left as it was), with the files in conflict. Its commits are unsigned, as every commit the machine makes is. */
/** A stopped rebase, carried on while every file in conflict is one `parentWins` gives to the parent: that side is kept (or the file removed, when the
 *  parent removed it) and the rebase continues; a commit left empty is dropped. Any other conflict, or any other stop, is aborted as before. */
export async function settleRebase(run: GitExec, worktreePath: string, first: { code: number; stdout: string; stderr: string }, options: RebaseOptions): Promise<{ ok: true; resolved: string[] } | { ok: false; error: string; conflicts: string[] }> {
  const git = (...args: string[]) => run("git", [...HOST_GIT, ...at(worktreePath), ...args]);
  const resolved = new Set<string>();
  let refreshed = false;
  let step = first;
  for (let n = 0; step.code !== 0 && n < 200; n++) {
    const unmerged = conflictsOf(await git("diff", "--name-only", "--diff-filter=U"));
    const said = `${step.stdout}\n${step.stderr}`;
    if (unmerged.length === 0 && /nothing to commit|is now empty|empty commit|--allow-empty/i.test(said)) {
      step = await git("-c", "core.editor=true", "rebase", "--skip");
      continue;
    }
    // A pick refused over files git says would be overwritten, with nothing in conflict: on a workspace behind Docker Desktop's file share a
    // file's stat can change with its content untouched, and git trusts the stat (DISC-53, pick 9 of 24). The index is refreshed and the pick
    // tried again, once; refused again, those files are what the rebase stopped on, so a stage's merge round on a fresh clone can answer it.
    const overwritten = unmerged.length === 0 ? overwrittenIn(said) : [];
    if (overwritten.length > 0) {
      if (!refreshed) {
        refreshed = true;
        await git("update-index", "-q", "--refresh");
        step = await git("-c", "core.editor=true", "-c", "commit.gpgsign=false", "rebase", "--continue");
        continue;
      }
      await git("rebase", "--abort");
      return { ok: false, error: said.trim(), conflicts: overwritten };
    }
    if (!options.parentWins || unmerged.length === 0 || !unmerged.every(options.parentWins)) {
      await git("rebase", "--abort");
      return { ok: false, error: said.trim() || `exit code ${step.code}`, conflicts: unmerged };
    }
    for (const path of unmerged) {
      // Stage 2 is the side being rebased onto: the parent's. Absent, the parent removed the file.
      if ((await git("cat-file", "-e", `:2:${path}`)).code === 0) {
        await git("checkout", "--ours", "--", path);
        await git("add", "--", path);
      } else await git("rm", "--quiet", "--", path);
      resolved.add(path);
    }
    step = await git("-c", "core.editor=true", "-c", "commit.gpgsign=false", "rebase", "--continue");
  }
  if (step.code !== 0) {
    await git("rebase", "--abort");
    return { ok: false, error: `${step.stdout}\n${step.stderr}`.trim() || `exit code ${step.code}`, conflicts: [] };
  }
  return { ok: true, resolved: [...resolved] };
}

/** `git merge` of the fetched base into the card's branch, for a rebase whose replay stopped: aborted, with the files in conflict, when the final results conflict too. */
async function mergeBaseInstead(run: GitExec, worktreePath: string, ref: string, label: string): Promise<{ ok: true } | { ok: false; conflicts: string[] }> {
  const git = (...args: string[]) => run("git", [...HOST_GIT, ...at(worktreePath), ...args]);
  const merged = await git("-c", "commit.gpgsign=false", "merge", "--no-ff", "--no-verify", "-m", `Merge ${label} into the branch`, ref);
  if (merged.code === 0) return { ok: true };
  const conflicts = conflictsOf(await git("diff", "--name-only", "--diff-filter=U"));
  await git("merge", "--abort");
  return { ok: false, conflicts };
}

/**
 * The card's own commits onto `onto`: replayed after `refs/luna/base`, and when the replay stops on a conflict, or the branch already holds a
 * merge since its base, `onto` is merged into the branch instead (`mergeFallback`, on by default). A replay drops a merge commit, so one that
 * resolved a conflict (a merge round) would bring that conflict back on every later move; a merge keeps it.
 */
async function replayOwn(run: GitExec, worktreePath: string, onto: string, label: string, options: RebaseOptions = {}): Promise<RebaseResult> {
  const useMerge = options.mergeFallback !== false;
  let settledConflicts: string[] = [];
  const merges = useMerge ? await run("git", [...HOST_GIT, ...at(worktreePath), "rev-list", "--merges", "--max-count=1", `${BASE_REF}..HEAD`]) : null;
  if (!merges || merges.code !== 0 || merges.stdout.trim() === "") {
    const rebased = await run("git", [...HOST_GIT, ...at(worktreePath), "-c", "commit.gpgsign=false", "rebase", "--empty=drop", "--onto", onto, BASE_REF]);
    const settled = await settleRebase(run, worktreePath, rebased, options);
    if (settled.ok) return { ok: true, onto: label, ...(settled.resolved.length ? { resolved: settled.resolved } : {}) };
    // Only the files the replay named can be a conflict the card does not really have: a merge compares final results and says.
    if (!useMerge || settled.conflicts.length === 0) return settled;
    settledConflicts = settled.conflicts;
  }
  const instead = await mergeBaseInstead(run, worktreePath, onto, label);
  if (instead.ok) return { ok: true, onto: label, merged: true };
  // A merge refused before it started (the same files said to be overwritten) names nothing: the replay's files stand.
  return { ok: false, error: `merging ${label} into the branch stopped on a conflict`, conflicts: instead.conflicts.length > 0 ? instead.conflicts : settledConflicts };
}

/** The refusal a nested repository in the folder gets: a failed result, never a thrown error. */
function nestedRefusal(worktreePath: string): RebaseResult | null {
  try {
    assertNoNestedRepository(worktreePath);
    return null;
  } catch (error) {
    return { ok: false, error: (error as Error).message, conflicts: [] };
  }
}

/**
 * Rebases the task's worktree onto its base, once, and never pushes (the caller does). A rebase that stops is aborted
 * (the worktree is left as it was) and reports the files in conflict.
 * - A stacked card (`luna.baseBranch` recorded): the parent's branch is fetched from `origin`, a range that adds a
 *   gitlink is refused, `rebase --onto origin/<branch> refs/luna/base` replays only the card's own commits, and the recorded base moves to the new tip.
 * - A card that left its stack (a base commit and no branch): onto `origin/<default branch>` as below, and the recorded base moves there.
 * - A card with neither: onto `origin/<default branch>`, nothing recorded.
 */
export async function rebaseOntoBase(
  run: GitExec,
  worktreePath: string,
  repoPath: string,
  defaultBranchOf: (repoPath: string) => Promise<string | null> = defaultBranch,
  options: RebaseOptions = {},
): Promise<RebaseResult> {
  const recorded = await stackOf(worktreePath);
  if (recorded.sha && recorded.branch) {
    const nested = nestedRefusal(worktreePath);
    if (nested) return nested;
    const b = recorded.branch;
    const fetched = await run("git", [...HOST_GIT, ...at(worktreePath), "fetch", "--quiet", "--end-of-options", "origin", `+refs/heads/${b}:refs/remotes/origin/${b}`], { timeoutMs: FETCH_TIMEOUT });
    if (fetched.code !== 0) return failed("git fetch", fetched);
    const tip = await run("git", [...HOST_GIT, ...at(worktreePath), "rev-parse", "--verify", `refs/remotes/origin/${b}^{commit}`]);
    if (tip.code !== 0) return failed("reading the parent's branch", tip);
    if (await workspaceAddsGitlink(run, worktreePath, recorded.sha, tip.stdout.trim())) return { ok: false, error: "the parent's branch adds a nested repository (mode 160000): nothing was rebased", conflicts: [] };
    const result = await replayOwn(run, worktreePath, `refs/remotes/origin/${b}`, `origin/${b}`, options);
    if (result.ok) await run("git", [...HOST_GIT, ...at(worktreePath), "update-ref", BASE_REF, tip.stdout.trim()]);
    return result;
  }
  const base = await defaultTarget(defaultBranchOf, repoPath);
  if (typeof base !== "string") return base;
  // `--end-of-options`: whatever the name, it is a ref, never an option.
  const fetched = await run("git", [...HOST_GIT, ...at(worktreePath), "fetch", "--quiet", "--end-of-options", "origin", base], { timeoutMs: FETCH_TIMEOUT });
  if (fetched.code !== 0) return failed("git fetch", fetched);
  const rebased = await run("git", [...HOST_GIT, ...at(worktreePath), ...(recorded.sha ? ["-c", "commit.gpgsign=false"] : []), "rebase", "--empty=drop", `origin/${base}`]);
  const settled = await settleRebase(run, worktreePath, rebased, options);
  let merged = false;
  if (!settled.ok) {
    // The replay stopped. Only the files the replay named can be a conflict the card does not really have: a merge says.
    if (settled.conflicts.length === 0 || options.mergeFallback === false) return settled;
    const instead = await mergeBaseInstead(run, worktreePath, `origin/${base}`, `origin/${base}`);
    if (!instead.ok) return { ...settled, conflicts: instead.conflicts.length > 0 ? instead.conflicts : settled.conflicts };
    merged = true;
  }
  if (recorded.sha) {
    const tip = await run("git", [...HOST_GIT, ...at(worktreePath), "rev-parse", "--verify", `origin/${base}^{commit}`]);
    if (tip.code === 0) await run("git", [...HOST_GIT, ...at(worktreePath), "update-ref", BASE_REF, tip.stdout.trim()]);
  }
  return { ok: true, onto: `origin/${base}`, ...(settled.ok && settled.resolved.length ? { resolved: settled.resolved } : {}), ...(merged ? { merged: true as const } : {}) };
}

/**
 * Fetches the base's tip (the parent's branch for a stacked card, else the default branch) and says whether merging it into the branch's HEAD
 * conflicts: `git merge-tree --write-tree` on the card's own repository, which writes objects and touches no ref, no index and no file. Null when
 * the tip cannot be had or git cannot say. A branch that already holds the tip does not conflict.
 */
export async function probeBaseConflict(
  run: GitExec,
  worktreePath: string,
  repoPath: string,
  defaultBranchOf: (repoPath: string) => Promise<string | null> = defaultBranch,
): Promise<{ tip: string; name: string; conflicts: boolean } | null> {
  const git = (...args: string[]) => run("git", [...HOST_GIT, ...at(worktreePath), ...args]);
  const recorded = await stackOf(worktreePath);
  const name = recorded.branch ?? (await defaultBranchOf(repoPath));
  if (!name || !isBranchName(name)) return null;
  const fetched = await run("git", [...HOST_GIT, ...at(worktreePath), "fetch", "--quiet", "--end-of-options", "origin", `+refs/heads/${name}:refs/remotes/origin/${name}`], { timeoutMs: FETCH_TIMEOUT });
  if (fetched.code !== 0) return null;
  const tip = (await git("rev-parse", "--verify", `refs/remotes/origin/${name}^{commit}`)).stdout.trim();
  if (!/^[0-9a-f]{40,64}$/.test(tip)) return null;
  if ((await git("merge-base", "--is-ancestor", tip, "HEAD")).code === 0) return { tip, name, conflicts: false };
  // Exit 0: merged cleanly; 1: files conflict (the merged tree is written either way); anything else: git could not say.
  const merged = await git("merge-tree", "--write-tree", "HEAD", tip);
  if (merged.code !== 0 && merged.code !== 1) return null;
  return { tip, name, conflicts: merged.code === 1 };
}

/**
 * The commits after `since` (a head the machine read, the one a merged PR carried) replayed onto `origin/<base>`, once, never pushed: `rebase --onto`
 * leaves out everything up to `since`, which the base already holds as the PR's squash. A replay that stops on a conflict is aborted, and the base is
 * merged into the branch instead (a merge compares final results, as in `rebaseOntoBase`); when that stops too, the worktree is left as it was.
 */
export async function replayAfter(run: GitExec, worktreePath: string, since: string, base: string, options: RebaseOptions = {}): Promise<RebaseResult> {
  if (!isBranchName(base)) return { ok: false, error: `no usable default branch: ${JSON.stringify(base)}`, conflicts: [] };
  if (!/^[0-9a-f]{40,64}$/.test(since)) return { ok: false, error: "the merged head is not a commit sha", conflicts: [] };
  const git = (...args: string[]) => run("git", [...HOST_GIT, ...at(worktreePath), ...args]);
  const fetched = await run("git", [...HOST_GIT, ...at(worktreePath), "fetch", "--quiet", "--end-of-options", "origin", `+refs/heads/${base}:refs/remotes/origin/${base}`], { timeoutMs: FETCH_TIMEOUT });
  if (fetched.code !== 0) return failed("git fetch", fetched);
  const onto = `refs/remotes/origin/${base}`;
  const rebased = await git("-c", "commit.gpgsign=false", "rebase", "--empty=drop", "--onto", onto, since);
  const settled = await settleRebase(run, worktreePath, rebased, options);
  if (settled.ok) return { ok: true, onto: `origin/${base}`, ...(settled.resolved.length ? { resolved: settled.resolved } : {}) };
  if (settled.conflicts.length === 0 || options.mergeFallback === false) return settled;
  const instead = await mergeBaseInstead(run, worktreePath, onto, `origin/${base}`);
  if (!instead.ok) return { ...settled, conflicts: instead.conflicts.length > 0 ? instead.conflicts : settled.conflicts };
  return { ok: true, onto: `origin/${base}`, merged: true };
}

/** The same function, under the name every caller before the stack used. */
export const rebaseOntoDefault = rebaseOntoBase;

/**
 * The card's parent merged: only the card's own commits (those after `refs/luna/base`) are replayed onto `origin/<default branch>`, the recorded
 * base moves to that commit and the parent's branch name is forgotten. A rebase that stops is aborted and nothing recorded changes.
 */
export async function unstack(
  run: GitExec,
  worktreePath: string,
  repoPath: string,
  defaultBranchOf: (repoPath: string) => Promise<string | null> = defaultBranch,
): Promise<RebaseResult> {
  const recorded = await stackOf(worktreePath);
  if (!recorded.sha) return { ok: false, error: "the card has no recorded base", conflicts: [] };
  const nested = nestedRefusal(worktreePath);
  if (nested) return nested;
  const base = await defaultTarget(defaultBranchOf, repoPath);
  if (typeof base !== "string") return base;
  const fetched = await run("git", [...HOST_GIT, ...at(worktreePath), "fetch", "--quiet", "--end-of-options", "origin", base], { timeoutMs: FETCH_TIMEOUT });
  if (fetched.code !== 0) return failed("git fetch", fetched);
  const tip = await run("git", [...HOST_GIT, ...at(worktreePath), "rev-parse", "--verify", `origin/${base}^{commit}`]);
  if (tip.code !== 0) return failed("reading the default branch", tip);
  const result = await replayOwn(run, worktreePath, `origin/${base}`, `origin/${base}`);
  if (result.ok) {
    await run("git", [...HOST_GIT, ...at(worktreePath), "update-ref", BASE_REF, tip.stdout.trim()]);
    await run("git", [...HOST_GIT, ...at(worktreePath), "config", "--local", "--unset", BASE_KEY]);
  }
  return result;
}

/** Whether `refs/heads/<branch>` exists in the repo. */
export async function branchExists(repoPath: string, branch: string): Promise<boolean> {
  return (await exec("git", [...HOST_GIT, "-C", repoPath, "show-ref", "--verify", "--quiet", `refs/heads/${branch}`])).code === 0;
}

/** A lock older than this was left by a git that died, not one that is running. */
const STALE_LOCK_MS = 60_000;
const FETCH_TIMEOUT_MS = 60_000;

/**
 * Creates the worktree on a new branch, unless it already exists. The branch starts from
 * origin's default branch after a fetch (your checkout may be days behind it); with no
 * origin, from the repo's HEAD. A registration whose directory went missing is pruned first,
 * and an index.lock a killed git left in an existing worktree is cleared.
 */
export async function ensureWorktree(repoPath: string, workspace: Workspace): Promise<void> {
  if (existsSync(join(workspace.path, ".git"))) {
    await clearStaleLock(workspace.path);
    return;
  }
  await exec("git", [...HOST_GIT, "-C", repoPath, "worktree", "prune"]);
  const branchExists =
    (await exec("git", [...HOST_GIT, "-C", repoPath, "rev-parse", "--verify", "--quiet", workspace.branch]))
      .code === 0;
  const args = branchExists
    ? ["worktree", "add", workspace.path, workspace.branch]
    : ["worktree", "add", "-b", workspace.branch, workspace.path, await startPoint(repoPath)];
  await execOrThrow("git", [...HOST_GIT, "-C", repoPath, ...args]);
}

/** The read-only checkout the jira_intake pack reads a repo through: `<dir>/<repo>/jira-intake`. */
export const INTAKE_CHECKOUT = "jira-intake";
export function intakeCheckoutPath(repoPath: string, worktreesDir: string): string {
  return join(worktreesDir, basename(repoPath), INTAKE_CHECKOUT);
}

/** The read-only checkout the code graph is built from: `<dir>/<repo>/graph`. */
export const GRAPH_CHECKOUT = "graph";
/** The clean checkout a repo's graph is built from, keyed by the graph store's slug: two repos with one basename never share it. */
export function graphCheckoutPath(slug: string, worktreesDir: string): string {
  return join(worktreesDir, slug, GRAPH_CHECKOUT);
}

/** The commit `origin/<default>` points at after a fetch (the repo's HEAD without an origin). */
export async function defaultHead(repoPath: string): Promise<string> {
  return execOrThrow("git", [...HOST_GIT, "-C", repoPath, "rev-parse", await startPoint(repoPath)]);
}

/** Whether `ancestor` is an ancestor of (or the same commit as) `descendant`; false when either is unknown. */
export async function isAncestor(repoPath: string, ancestor: string, descendant: string): Promise<boolean> {
  return (await exec("git", [...HOST_GIT, "-C", repoPath, "merge-base", "--is-ancestor", ancestor, descendant])).code === 0;
}

/** The default branch as the repo last saw it (`origin/HEAD`, else HEAD); no fetch, so it is cheap to ask per card. */
async function lastKnownDefault(repoPath: string): Promise<string> {
  const head = await exec("git", [...HOST_GIT, "-C", repoPath, "symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"]);
  return head.code === 0 ? head.stdout.trim().replace(/^refs\/remotes\//, "") : "HEAD";
}

/** The paths of `paths` that exist on the repository's default branch (`origin/HEAD`, read in the user's checkout, never a card's folder):
 *  the repo's own files, as opposed to ones only a card's branch has. With no known default branch, every path counts as the repo's. */
export async function onDefaultBranch(repoPath: string, paths: readonly string[]): Promise<Set<string>> {
  const ref = await lastKnownDefault(repoPath);
  if (ref === "HEAD") return new Set(paths);
  const found = new Set<string>();
  for (const path of paths) {
    if ((await exec("git", [...HOST_GIT, "-C", repoPath, "cat-file", "-e", `${ref}:${path}`])).code === 0) found.add(path);
  }
  return found;
}

/** How many commits the default branch has that `commit` lacks; null when either is unknown. */
export async function commitsBehind(repoPath: string, commit: string): Promise<number | null> {
  if (!/^[0-9a-f]{7,40}$/.test(commit)) return null;
  const out = await exec("git", [...HOST_GIT, "-C", repoPath, "rev-list", "--count", `${commit}..${await lastKnownDefault(repoPath)}`]);
  const n = Number.parseInt(out.stdout.trim(), 10);
  return out.code === 0 && Number.isFinite(n) ? n : null;
}

/** The first of `paths` that exists at the default branch, as text; null when none does. Reads the object database, never the checkout. */
export async function defaultBranchFile(repoPath: string, paths: string[], maxBytes = 262_144): Promise<string | null> {
  const ref = await lastKnownDefault(repoPath);
  for (const path of paths) {
    const out = await exec("git", [...HOST_GIT, "-C", repoPath, "show", `${ref}:${path}`]);
    if (out.code === 0 && out.stdout.length <= maxBytes) return out.stdout;
  }
  return null;
}

/** The default branch's commit as the repo last saw it: `origin/HEAD`, else `main`, else `master`; null when none exists. It never answers HEAD,
 *  because HEAD is the branch the user has checked out, which is not the repo's own. No fetch. */
export async function defaultBranchCommit(repoPath: string): Promise<{ ref: string; commit: string } | null> {
  const refs: string[] = [];
  const head = await exec("git", [...HOST_GIT, "-C", repoPath, "symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"]);
  if (head.code === 0 && head.stdout.trim()) refs.push(head.stdout.trim());
  refs.push("refs/heads/main", "refs/heads/master");
  for (const ref of refs) {
    const out = await exec("git", [...HOST_GIT, "-C", repoPath, "rev-parse", "--verify", "--quiet", `${ref}^{commit}`]);
    if (out.code === 0 && out.stdout.trim()) return { ref, commit: out.stdout.trim() };
  }
  return null;
}

/** What `path` is at `commit`, read from the object database and never the checkout. A link, a submodule and a file over `maxBytes` are `other`. */
export async function blobAt(repoPath: string, commit: string, path: string, maxBytes: number): Promise<{ kind: "file"; text: string } | { kind: "absent" } | { kind: "tree" } | { kind: "other" }> {
  const listed = await exec("git", [...HOST_GIT, "-C", repoPath, "ls-tree", "-l", commit, "--", path]);
  if (listed.code !== 0) throw new Error(`git ls-tree failed for ${commit}`);
  const line = listed.stdout.split("\n")[0];
  if (!line) return { kind: "absent" };
  const match = /^(\d+) (\w+) ([0-9a-f]+) +(-|\d+)\t/.exec(line);
  if (!match) return { kind: "other" };
  if (match[1] === "040000") return { kind: "tree" };
  if (match[1] !== "100644" && match[1] !== "100755") return { kind: "other" };
  if (Number(match[4]) > maxBytes) return { kind: "other" };
  const blob = await exec("git", [...HOST_GIT, "-C", repoPath, "cat-file", "blob", match[3]!]);
  if (blob.code !== 0) throw new Error(`git cat-file failed for ${match[3]}`);
  return { kind: "file", text: blob.stdout };
}

/**
 * A clean, detached checkout of the default branch at `path`, fresh for every run: created from
 * `origin/<default>` after a fetch (the repo's own HEAD without an origin) when missing, else
 * fetched and reset hard to it with untracked files removed. Whatever sits half-edited in the
 * live checkout never reaches a pack that reads through this. Answers `path`.
 */
export async function ensureCleanCheckout(repoPath: string, path: string): Promise<string> {
  const ref = await startPoint(repoPath);
  const sha = await execOrThrow("git", [...HOST_GIT, "-C", repoPath, "rev-parse", ref]);
  if (!existsSync(join(path, ".git"))) {
    await exec("git", [...HOST_GIT, "-C", repoPath, "worktree", "prune"]);
    await execOrThrow("git", [...HOST_GIT, "-C", repoPath, "worktree", "add", "--detach", path, sha]);
    return path;
  }
  await clearStaleLock(path);
  // A read-only checkout (a linked worktree of the repo that no container can write): not a card's workspace.
  await execOrThrow("git", [...HOST_GIT, "-C", path, "reset", "--hard", "--quiet", sha]); // read-only checkout
  await execOrThrow("git", [...HOST_GIT, "-C", path, "clean", "-fd", "--quiet"]); // read-only checkout
  return path;
}

/**
 * HEAD of a read-only checkout the machine itself made with `ensureCleanCheckout` (the graph's and the Jira intake's), read from the
 * repository that registered it: `git worktree list` in `repoPath` names each linked checkout and its HEAD from the repository's own
 * administrative files, which no container can write. The checkout's own `.git` file is never opened and nothing in the folder is followed:
 * a folder that is a link, or is not a checkout the repository registered, is refused. A card's workspace is not read here (`headCommit`).
 */
export async function checkoutHead(repoPath: string, path: string): Promise<string> {
  const target = resolve(path);
  const info = lstatSync(target);
  if (info.isSymbolicLink() || !info.isDirectory()) throw new Error(`${target} is not a checkout the machine made`);
  const canonical = join(realpathSync(dirname(target)), basename(target));
  const listed = await execOrThrow("git", [...HOST_GIT, "-C", repoPath, "worktree", "list", "--porcelain"]);
  for (const block of listed.split(/\n\n+/)) {
    const lines = block.split("\n");
    if (lines[0] !== `worktree ${canonical}`) continue;
    const head = /^HEAD ([0-9a-f]{40,64})$/m.exec(block)?.[1];
    if (head) return head;
  }
  throw new Error(`${target} is not a checkout the repository registered`);
}

/** `origin/<default>` freshly fetched when the repo has an origin; HEAD otherwise. */
export async function startPoint(repoPath: string): Promise<string> {
  const head = await exec("git", [...HOST_GIT, "-C", repoPath, "symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"]);
  if (head.code !== 0) return "HEAD";
  const ref = head.stdout.trim().replace(/^refs\/remotes\//, "");
  const fetched = await exec("git", [...HOST_GIT, "-C", repoPath, "fetch", "--quiet", "origin"], { timeoutMs: FETCH_TIMEOUT_MS });
  if (fetched.code !== 0) console.warn(`git fetch origin failed in ${repoPath}; basing on the last fetched ${ref}`);
  return ref;
}

export async function clearStaleLock(worktreePath: string): Promise<void> {
  // No git runs here. A card's workspace has its index in the machine's repository; a read-only checkout (a linked worktree
  // the machine made) names its git dir in its `.git` file.
  let lock = join(machineGitDir(worktreePath), "index.lock");
  if (!existsSync(machineGitDir(worktreePath))) {
    try {
      const pointer = /^gitdir: (.+)$/m.exec(readFileSync(join(worktreePath, ".git"), "utf8"));
      if (!pointer) return;
      lock = join(pointer[1]!.trim(), "index.lock");
    } catch {
      return;
    }
  }
  try {
    if (Date.now() - statSync(lock).mtimeMs > STALE_LOCK_MS) rmSync(lock, { force: true });
  } catch {
    // no lock, or gone already
  }
}

/**
 * Discards whatever a run left uncommitted, back to `ref` (defaults to the current HEAD).
 * Used before a retry, so an aborted, timed out or crashed attempt never hands the next one
 * a half-edited worktree with no explanation — and, with an explicit `ref`, to undo a commit
 * that should never have landed (e.g. one that touched a locked test file).
 */
export async function resetWorktree(path: string, ref = "HEAD"): Promise<void> {
  assertNoNestedRepository(path);
  await execOrThrow("git", [...HOST_GIT, ...at(path), "reset", "--hard", "--quiet", ref]);
  await execOrThrow("git", [...HOST_GIT, ...at(path), "clean", "-fd", "--quiet"]);
}

/** Removes a task's workspace from disk: a clone is deleted, a linked worktree is removed from its repository (its branch and commits stay). */
export async function removeWorktree(repoPath: string, worktreePath: string): Promise<void> {
  if (existsSync(machineGitDir(worktreePath))) {
    rmSync(worktreePath, { recursive: true, force: true });
    rmSync(machineGitDir(worktreePath), { recursive: true, force: true });
    return;
  }
  await execOrThrow("git", [...HOST_GIT, "-C", repoPath, "worktree", "remove", "--force", worktreePath]);
}

/** `user.name` and `user.email` as git resolves them for `repoPath`, or null if either is unset. */
export async function gitIdentity(repoPath: string): Promise<{ name: string; email: string } | null> {
  const read = async (key: string) => (await exec("git", [...HOST_GIT, "-C", repoPath, "config", key])).stdout.trim();
  const [name, email] = await Promise.all([read("user.name"), read("user.email")]);
  return name && email ? { name, email } : null;
}

/** The repo's shared git dir, which the worktree's `.git` file points into. */
export function commonGitDir(repoPath: string): Promise<string> {
  return execOrThrow("git", [...HOST_GIT, "-C", repoPath, "rev-parse", "--path-format=absolute", "--git-common-dir"]);
}

/** The commit the task branch forked from: the merge base of the worktree's HEAD and the
 *  repo's own HEAD (which may have moved on since). Null when either side is not a repo. */
export async function branchBase(worktreePath: string, repoPath: string, run: GitExec = exec): Promise<string | null> {
  // A stacked card is diffed against where it left its parent's branch: its own change only.
  const stacked = await run("git", [...HOST_GIT, ...at(worktreePath), "merge-base", "HEAD", BASE_REF]);
  if (stacked.code === 0 && stacked.stdout.trim()) return stacked.stdout.trim();
  const repoHead = await run("git", [...HOST_GIT, "-C", repoPath, "rev-parse", "HEAD"]);
  if (repoHead.code !== 0) return null;
  const head = repoHead.stdout.trim();
  // The tips the card may have left: the repo's HEAD, and its remote's tip for the same branch (or the remote's HEAD). A user whose branch
  // is behind its remote would otherwise move the base back to their own HEAD, and every commit of the remote since would read as the
  // card's (DISC-53: develop was 19 behind origin, and Verify reviewed someone else's terraform as this task's).
  const branch = await run("git", [...HOST_GIT, "-C", repoPath, "symbolic-ref", "--quiet", "--short", "HEAD"]);
  const remoteRefs = [...(branch.code === 0 && branch.stdout.trim() ? [`refs/remotes/origin/${branch.stdout.trim()}`] : []), "refs/remotes/origin/HEAD"];
  let upstream: string | null = null;
  for (const ref of remoteRefs) {
    const found = await run("git", [...HOST_GIT, "-C", repoPath, "rev-parse", "--verify", "--quiet", `${ref}^{commit}`]);
    if (found.code === 0 && found.stdout.trim()) {
      upstream = found.stdout.trim();
      break;
    }
  }
  const bases: string[] = [];
  for (const tip of [...new Set([head, ...(upstream ? [upstream] : [])])]) {
    // A clone shares no objects with the repo: when the repo moved on, bring the tip over (a read of the repo, never a write to it).
    if ((await run("git", [...HOST_GIT, ...at(worktreePath), "cat-file", "-e", `${tip}^{commit}`])).code !== 0) {
      await run("git", [...HOST_GIT, ...at(worktreePath), "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--end-of-options", repoPath, tip], { timeoutMs: FETCH_TIMEOUT_MS });
    }
    const merged = await run("git", [...HOST_GIT, ...at(worktreePath), "merge-base", "HEAD", tip]);
    if (merged.code === 0 && merged.stdout.trim()) bases.push(merged.stdout.trim());
  }
  if (bases.length === 0) return null;
  // The newest of them is where the card left: the other is its ancestor.
  let base = bases[0]!;
  for (const other of bases.slice(1)) {
    if (other === base) continue;
    const older = await run("git", [...HOST_GIT, ...at(worktreePath), "merge-base", "--is-ancestor", base, other]);
    if (older.code === 0) base = other;
  }
  return base;
}

/**
 * Where a card's scope is measured from: `start` (the commit its first implementing run began on), moved forward to the branch's base
 * when the branch holds it: the machine's own base ref as it is; else `branchBase` (the merge-base with the repository's HEAD) when it descends
 * from `start` and is in HEAD.
 * A person who merges the default branch into the card's branch brings its commits in: measured from `start`, every file of theirs reads as the
 * card's (PR #213: about 130 paths, two scope reds, an escalation). The base is a commit of the repository's or the machine's own ref, never
 * one the card made, so moving to it cannot hide the card's own change.
 */
/** `start` with `base` merged in, as a commit (never on a branch) the scope is measured from; null when `start` is not in HEAD's history or is
 *  already below `base` (a rebase, or nothing merged), or when git cannot make it. A file both sides changed keeps git's merge of it, markers
 *  and all, so the card's resolution of it is measured as the card's: it is. */
async function mergedStart(worktreePath: string, start: string, base: string): Promise<string | null> {
  const git = (...args: string[]) => exec("git", [...HOST_GIT, ...at(worktreePath), ...args]);
  if ((await git("merge-base", "--is-ancestor", start, "HEAD")).code !== 0) return null;
  if ((await git("merge-base", "--is-ancestor", start, base)).code === 0) return null;
  // `merge-tree --write-tree` prints the merged tree first, and exits 1 when files conflict; the tree is written either way.
  const tree = (await git("merge-tree", "--write-tree", start, base)).stdout.split("\n")[0]?.trim() ?? "";
  if (!/^[0-9a-f]{40,64}$/.test(tree)) return null;
  const made = await git("commit-tree", tree, "-p", start, "-p", base, "-m", "luna: the card's start with its base merged in (scope)");
  const sha = made.stdout.trim();
  return made.code === 0 && /^[0-9a-f]{40,64}$/.test(sha) ? sha : null;
}

export async function scopeStartOf(worktreePath: string, repoPath: string, start: string): Promise<string> {
  if (!/^[0-9a-f]{7,64}$/.test(start)) return start;
  // The machine's own base ref, when the branch holds it: only the machine writes it (a cut, a rebase, a merge round), so it needs no tie to
  // `start`. A card that started on a parent's tip which was then squash-merged (PR #214) has a start that is in no default-branch history.
  const own = await exec("git", [...HOST_GIT, ...at(worktreePath), "rev-parse", "--verify", "--quiet", `${BASE_REF}^{commit}`]);
  const ownSha = own.code === 0 ? own.stdout.trim() : "";
  if (/^[0-9a-f]{40,64}$/.test(ownSha) && ownSha !== start && (await exec("git", [...HOST_GIT, ...at(worktreePath), "merge-base", "--is-ancestor", ownSha, "HEAD"])).code === 0) {
    // The base was merged into the branch, not rebased onto: `start` is still in the branch's history and is not below the base. Measured from
    // the base, everything the card added before `start` reads as new (DISC-53: the tests commit's scenario tests read as "changed after the tests
    // commit"). The scope starts at the card's start with the base merged in, so only the card's own change since then is measured.
    const merged = await mergedStart(worktreePath, start, ownSha);
    return merged ?? ownSha;
  }
  const base = await branchBase(worktreePath, repoPath);
  if (!base || base === start) return start;
  const descends = await exec("git", [...HOST_GIT, ...at(worktreePath), "merge-base", "--is-ancestor", start, base]);
  const inHead = await exec("git", [...HOST_GIT, ...at(worktreePath), "merge-base", "--is-ancestor", base, "HEAD"]);
  return descends.code === 0 && inHead.code === 0 ? base : start;
}

/**
 * The card is to follow `parent`'s branch from now on: its name is recorded, and for a card that was cut from the default branch also where its own
 * commits start (the merge base with it), so `rebaseOntoBase` replays those alone onto the parent. Moves no commit.
 */
export async function adoptParent(
  run: GitExec,
  worktreePath: string,
  repoPath: string,
  parent: string,
  defaultBranchOf: (repoPath: string) => Promise<string | null> = defaultBranch,
): Promise<RebaseResult> {
  if (!isBranchName(parent)) return { ok: false, error: `not a usable branch name: ${JSON.stringify(parent)}`, conflicts: [] };
  const git = (...args: string[]) => run("git", [...HOST_GIT, ...at(worktreePath), ...args]);
  if (!(await stackOf(worktreePath)).sha) {
    const base = await defaultTarget(defaultBranchOf, repoPath);
    if (typeof base !== "string") return base;
    const fetched = await run("git", [...HOST_GIT, ...at(worktreePath), "fetch", "--quiet", "--end-of-options", "origin", `+refs/heads/${base}:refs/remotes/origin/${base}`], { timeoutMs: FETCH_TIMEOUT });
    if (fetched.code !== 0) return failed("git fetch", fetched);
    const mergeBase = await git("merge-base", "HEAD", `origin/${base}`);
    if (mergeBase.code !== 0 || !/^[0-9a-f]{40,64}$/.test(mergeBase.stdout.trim())) return failed("reading the merge base", mergeBase);
    const recorded = await git("update-ref", BASE_REF, mergeBase.stdout.trim());
    if (recorded.code !== 0) return failed("recording the base", recorded);
  }
  const named = await git("config", "--local", BASE_KEY, parent);
  if (named.code !== 0) return failed("recording the parent's branch", named);
  return { ok: true, onto: `origin/${parent}` };
}

/** The commit the regression sweep asks a failing check on: the card's start (its first run's input commit) as its scope reads it, else the
 *  branch's base. `branchBase` alone follows the branch the person has checked out: one cut from an older default branch put the base below
 *  fixes the card started on, and the card's sweep was blamed for failures the base only lacked the fix for (DISCOVER-301). */
export async function sweepBaseOf(worktreePath: string, repoPath: string, start: string | undefined): Promise<string | null> {
  if (start && /^[0-9a-f]{7,64}$/.test(start)) return scopeStartOf(worktreePath, repoPath, start);
  return branchBase(worktreePath, repoPath);
}

/** The card is no longer stacked: the name of the parent's branch it followed is dropped, as `unstack` drops it (its base ref stays). */
export async function leaveStack(run: GitExec, worktreePath: string): Promise<void> {
  await run("git", [...HOST_GIT, ...at(worktreePath), "config", "--local", "--unset", BASE_KEY]);
}

/** The files the branch changed since it forked from the repo, worktree-relative; null when
 *  the base is unknown, so a caller runs every check rather than none. */
export async function changedPaths(worktreePath: string, repoPath: string): Promise<string[] | null> {
  const base = await branchBase(worktreePath, repoPath);
  if (!base) return null;
  const out = await exec("git", [...HOST_GIT, ...at(worktreePath), "diff", "--name-only", `${base}..HEAD`]);
  if (out.code !== 0) return null;
  return out.stdout.split("\n").map((line) => line.trim()).filter(Boolean);
}

/** The files changed since `since` (a commit id the machine read), worktree-relative, for a delta check. Null when unknown: a ref that is not a commit id, a failed diff,
 *  or an empty delta, so a caller runs every check. Nothing changed is never a reason to run nothing. */
export async function changedSince(run: GitExec, worktreePath: string, since: string): Promise<string[] | null> {
  if (!/^[0-9a-f]{40,64}$/.test(since)) return null;
  const out = await run("git", [...HOST_GIT, ...at(worktreePath), "diff", "--name-only", `${since}..HEAD`]);
  if (out.code !== 0) return null;
  const names = out.stdout.split("\n").map((line) => line.trim()).filter(Boolean);
  return names.length > 0 ? names : null;
}

/** Lines added and removed on the branch since `base`, from `git diff --shortstat`. */
export async function diffShortstat(path: string, base: string): Promise<{ added: number; removed: number }> {
  const out = await execOrThrow("git", [...HOST_GIT, ...at(path), "diff", "--shortstat", `${base}..HEAD`]);
  const added = Number(/(\d+) insertion/.exec(out)?.[1] ?? 0);
  const removed = Number(/(\d+) deletion/.exec(out)?.[1] ?? 0);
  return { added, removed };
}

/** The branch's diff against `since` (the card's start) or, with none, the repo's current HEAD base; null when the base is unknown. */
export async function branchDiffStat(worktreePath: string, repoPath: string | null, since?: string): Promise<{ added: number; removed: number } | null> {
  if (!repoPath) return null;
  const base = since ?? (await branchBase(worktreePath, repoPath));
  return base ? diffShortstat(worktreePath, base) : null;
}

/** HEAD of the user's own repository (a checkout run reads it directly). */
export function repoHead(repoPath: string): Promise<string> {
  return execOrThrow("git", [...HOST_GIT, "-C", repoPath, "rev-parse", "HEAD"]);
}

/** The id of each lockfile (by its fixed name) in the tree of `commit` in the card's repository: what the commit holds, never a file in the folder. */
export async function lockfilesAt(path: string, commit: string, names: readonly string[]): Promise<Record<string, string>> {
  const found: Record<string, string> = {};
  if (!/^[0-9a-f]{40,64}$/.test(commit)) return found;
  for (const name of names) {
    const out = await exec("git", [...HOST_GIT, ...at(path), "rev-parse", "--verify", "--quiet", `${commit}:${name}`]);
    if (out.code === 0 && out.stdout.trim()) found[name] = out.stdout.trim();
  }
  return found;
}

/** The lockfiles below the root of `commit`'s tree in a card's repository (`board/Cargo.lock` → its blob id), at most 20: git's tree, never the
 *  folder, so nothing a container wrote counts, and never under a `node_modules` or `vendor` folder (a dependency's own lockfile). */
export async function nestedLockfilesAt(path: string, commit: string, names: readonly string[]): Promise<Record<string, string>> {
  const found: Record<string, string> = {};
  if (!/^[0-9a-f]{40,64}$/.test(commit)) return found;
  const out = await exec("git", [...HOST_GIT, ...at(path), "ls-tree", "-r", "-z", "--full-tree", commit]);
  if (out.code !== 0) return found;
  const wanted = new Set(names);
  for (const entry of out.stdout.split("\0")) {
    // `<mode> blob <sha>\t<path>`
    const tab = entry.indexOf("\t");
    if (tab === -1) continue;
    const [, type, sha] = entry.slice(0, tab).split(" ");
    const file = entry.slice(tab + 1);
    if (type !== "blob" || !sha || !file.includes("/")) continue;
    const parts = file.split("/");
    if (!wanted.has(parts.at(-1)!) || parts.some((p) => p === "node_modules" || p === "vendor")) continue;
    found[file] = sha;
    if (Object.keys(found).length >= 20) break;
  }
  return found;
}

/** The blob id of each named file in the tree of `commit` in the USER's own repository (its own git directory, as `repoHead` reads it): what the commit holds, never a file in a folder. */
export async function blobsAtRepo(repoPath: string, commit: string, names: readonly string[]): Promise<Record<string, string>> {
  const found: Record<string, string> = {};
  if (!/^[0-9a-f]{40,64}$/.test(commit)) return found;
  for (const name of names) {
    const out = await exec("git", [...HOST_GIT, "-C", repoPath, "rev-parse", "--verify", "--quiet", `${commit}:${name}`]);
    if (out.code === 0 && out.stdout.trim()) found[name] = out.stdout.trim();
  }
  return found;
}

export function headCommit(path: string): Promise<string> {
  return execOrThrow("git", [...HOST_GIT, ...at(path), "rev-parse", "HEAD"]);
}

/** `git diff --name-status <from> <to>` in `path`, for checking what a commit touched. */
export function diffNameStatus(path: string, from: string, to: string): Promise<string> {
  return execOrThrow("git", [...HOST_GIT, ...at(path), "diff", "--name-status", from, to]);
}

/** Each commit of `<from>..<to>`, oldest first, with the files it touched (`--no-renames`: a rename lists both paths, so a locked file moved away still shows). `-z` keeps a non-ASCII path as it is (git C-quotes it otherwise, and a lock on it would never match). */
export async function commitFiles(path: string, from: string, to: string): Promise<{ sha: string; files: string[] }[]> {
  const out = await execOrThrow("git", [...HOST_GIT, ...at(path), "log", "-z", "--reverse", "--format=%x01%H", "--name-only", "--no-renames", `${from}..${to}`]);
  return out
    .split("\x01")
    .filter((block) => block.trim())
    .map((block) => {
      // `sha NUL \n file NUL file NUL ...`: the newline after the format's NUL belongs to the first file's entry, not to its name.
      const [sha = "", first = "", ...rest] = block.split("\0");
      return { sha: sha.trim(), files: [first.replace(/^\n/, ""), ...rest].filter((f) => f !== "") };
    });
}

/** `git diff <from> <to>` in `path`: the unified diff, for reading what a change added. */
export function diffText(path: string, from: string, to: string): Promise<string> {
  return execOrThrow("git", [...HOST_GIT, ...at(path), "diff", "--no-color", "--no-ext-diff", from, to]);
}

/** The diff from `since` to `to` (default HEAD) in `path`: what a PR gained after a commit a review read. Null when `since` is not a hash of this repo or not an ancestor of `to` (a force-push rewrote it), so the caller falls back to the whole diff. */
export async function diffSince(path: string, since: string, to = "HEAD"): Promise<string | null> {
  if (!/^[0-9a-f]{7,40}$/i.test(since)) return null;
  if ((await exec("git", [...HOST_GIT, ...at(path), "merge-base", "--is-ancestor", since, to])).code !== 0) return null;
  return diffText(path, since, to);
}

/** A file as it was at `rev` in `path`'s workspace, read by the host; null when the commit or the file is unknown, or the file is over 1 MB. */
export async function fileAtRev(path: string, rev: string, file: string): Promise<string | null> {
  if (!/^[0-9a-f]{7,40}$/i.test(rev) || file.startsWith("-") || file.includes("\0")) return null;
  const shown = await exec("git", [...HOST_GIT, ...at(path), "show", `${rev}:${file}`]);
  return shown.code === 0 && shown.stdout.length <= 1_000_000 ? shown.stdout : null;
}

/** Undoes one commit with a new commit on top (never rewrites history a person may have fetched). */
export async function revertCommit(path: string, sha: string): Promise<void> {
  assertNoNestedRepository(path);
  await execOrThrow("git", [...HOST_GIT, ...at(path), "-c", "commit.gpgsign=false", "revert", "--no-edit", sha]);
}

/** Puts `files` back as they are at `ref`, leaving HEAD alone (undo with resetWorktree). A path that is not at `ref` (a new file) has nothing to go back to: it stays. */
export async function restoreFiles(path: string, ref: string, files: string[]): Promise<void> {
  assertNoNestedRepository(path);
  if (files.length === 0) return;
  const present = (await execOrThrow("git", [...HOST_GIT, ...at(path), "ls-tree", "-r", "--name-only", "-z", ref, "--", ...files])).split("\0").filter(Boolean);
  if (present.length === 0) return;
  await execOrThrow("git", [...HOST_GIT, ...at(path), "checkout", ref, "--", ...present]);
}

/** What files nobody ignored may weigh together before the machine will stage them: 200 MiB. A package manager's store, a build's output or a download in a folder the repo does not ignore is
 *  far past it, and staging it would put gigabytes into a commit, a diff and a bundle. */
export const UNTRACKED_LIMIT = 200 * 1024 * 1024;
const UNTRACKED_FILES_MAX = 300_000;

/** Fails, before anything is staged, when the untracked files the repo does not ignore weigh more than `limit`, naming the folders that hold the weight and what to do about them. */
export async function refuseHugeUntracked(path: string, limit: number = UNTRACKED_LIMIT): Promise<void> {
  const listed = await execOrThrow("git", [...HOST_GIT, ...at(path), "ls-files", "--others", "--exclude-standard", "-z"]);
  if (listed === "") return;
  const files = listed.split("\0").filter((f) => f !== "");
  const byTop = new Map<string, number>();
  let total = 0;
  for (const [i, file] of files.entries()) {
    if (i >= UNTRACKED_FILES_MAX) {
      throw new Error(`more than ${UNTRACKED_FILES_MAX} untracked files that nothing ignores; nothing was staged. Add the folder that holds them to the repository's .gitignore.`);
    }
    let size = 0;
    try {
      size = lstatSync(join(path, file)).size;
    } catch {
      // gone since the listing
    }
    total += size;
    const top = file.split("/")[0]!;
    byTop.set(top, (byTop.get(top) ?? 0) + size);
    if (total > limit * 8) break;
  }
  if (total <= limit) return;
  const mib = (n: number) => `${Math.round(n / (1024 * 1024))} MiB`;
  const biggest = [...byTop].sort((a, b) => b[1] - a[1]).slice(0, 3).map(([name, size]) => `${name} (${mib(size)})`).join(", ");
  throw new Error(`the untracked files that nothing ignores weigh over ${mib(limit)}, mostly ${biggest}; nothing was staged. Add that folder to the repository's .gitignore, or point the tool's cache outside the work folder.`);
}

/**
 * Commits everything the agent changed. Returns the new commit, or null when nothing changed.
 * Commits are not signed: signing needs your passphrase, which a background run cannot ask for.
 */
export async function commitAll(path: string, message: string, options: { untrackedLimit?: number } = {}): Promise<string | null> {
  assertNoNestedRepository(path);
  await refuseHugeUntracked(path, options.untrackedLimit);
  await execOrThrow("git", [...HOST_GIT, ...at(path), "add", "-A"]);
  await refuseGitlinks(path, "HEAD");
  const staged = await exec("git", [...HOST_GIT, ...at(path), "diff", "--cached", "--quiet"]);
  if (staged.code === 0) return null;
  await execOrThrow("git", [...HOST_GIT, ...at(path), "-c", "commit.gpgsign=false", "commit", "-q", "-m", message]);
  return headCommit(path);
}

/** Fails, with the index put back to HEAD, when what is staged against `base` holds a gitlink (mode 160000): a nested repository the walk of the folder should have caught. */
export async function refuseGitlinks(path: string, base: string): Promise<void> {
  const raw = await execOrThrow("git", [...HOST_GIT, ...at(path), "diff", "--cached", "--raw", "--no-renames", base]);
  if (!/^:\d{6} 160000 /m.test(raw)) return;
  await exec("git", [...HOST_GIT, ...at(path), "read-tree", "HEAD"]);
  throw new Error("a nested repository (mode 160000) was staged; nothing was committed");
}

/** The new mode of each path in `git diff --raw` output (`:100644 120000 abc def A\tpath`), keyed by the new path. */
function modesOf(raw: string): Record<string, string> {
  const modes: Record<string, string> = {};
  for (const line of raw.split("\n")) {
    const m = /^:\d+ (\d+) \S+ \S+ [A-Z]\d*\t(?:[^\t]+\t)?(.+)$/.exec(line);
    if (m) modes[m[2]!] = m[1]!;
  }
  return modes;
}

/** The `.rs` files a name-status lists, as they are after the change (added or changed, by the new path) or before it (changed, by the old path). */
function rustFilesOf(nameStatus: string, side: "after" | "before"): string[] {
  const rows = nameStatus.split("\n").map((l) => l.split("\t")).filter(([status = ""]) => (side === "after" ? /^[AMCR]/ : /^[MCR]/).test(status));
  return rows.map((cols) => (side === "after" ? cols[cols.length - 1] : cols[1]) ?? "").filter((f) => f.endsWith(".rs"));
}

/** The `#[cfg(test)]` line ranges of each of `files` as it is at `rev` (`""` is the index). A file over 1 MB or unreadable has none. */
async function rustRegionsOf(path: string, files: readonly string[], rev: string): Promise<Record<string, Array<[number, number]>>> {
  const regions: Record<string, Array<[number, number]>> = {};
  for (const file of files) {
    const shown = await exec("git", [...HOST_GIT, ...at(path), "show", `${rev}:${file}`]);
    if (shown.code !== 0 || shown.stdout.length > 1_000_000) continue;
    const found = rustTestRegions(shown.stdout);
    if (found.length > 0) regions[file] = found;
  }
  return regions;
}

/** Stages everything a stage left in the worktree (new files too) and reads what that adds to `base`, the commit the run started from: the name-status, the unified diff and each path's new mode. */
export async function stagePending(path: string, base: string, options: { untrackedLimit?: number } = {}): Promise<{ nameStatus: string; diff: string; modes: Record<string, string>; testRegions: Record<string, Array<[number, number]>>; testRegionsBefore: Record<string, Array<[number, number]>> }> {
  assertNoNestedRepository(path);
  await refuseHugeUntracked(path, options.untrackedLimit);
  await execOrThrow("git", [...HOST_GIT, ...at(path), "add", "-A"]);
  await refuseGitlinks(path, base);
  const [nameStatus, diff, raw] = await Promise.all([
    execOrThrow("git", [...HOST_GIT, ...at(path), "diff", "--cached", "--name-status", base]),
    execOrThrow("git", [...HOST_GIT, ...at(path), "diff", "--cached", "--no-color", "--no-ext-diff", base]),
    execOrThrow("git", [...HOST_GIT, ...at(path), "diff", "--cached", "--raw", base]),
  ]);
  return { nameStatus, diff, modes: modesOf(raw), testRegions: await rustRegionsOf(path, rustFilesOf(nameStatus, "after"), ""), testRegionsBefore: await rustRegionsOf(path, rustFilesOf(nameStatus, "before"), base) };
}

/** The change a commit made, with what a rebase moves left out (blob ids on `index` lines, hunk line numbers): two commits with the same text here
 *  are the same change, as `git patch-id` would say. Null when `rev` is unknown. */
async function changeOf(path: string, rev: string): Promise<string | null> {
  const out = await exec("git", [...HOST_GIT, ...at(path), "show", "--no-color", "--no-ext-diff", "--format=", rev]);
  if (out.code !== 0) return null;
  return out.stdout.split("\n").filter((l) => !l.startsWith("index ")).map((l) => (l.startsWith("@@") ? "@@" : l)).join("\n");
}

/** The one commit in `base..HEAD` of `path` with the same change as `sha`: the copy a rebase replayed (the machine's own move onto the latest default
 *  branch). Null when `sha` or `base` is not a sha, `sha` is unknown, or no commit or several match. */
export async function rebasedCopy(path: string, sha: string, base: string): Promise<string | null> {
  if (!/^[0-9a-f]{7,64}$/.test(sha) || !/^[0-9a-f]{7,64}$/.test(base)) return null;
  const want = await changeOf(path, sha);
  if (want === null || want.trim() === "") return null;
  const listed = await exec("git", [...HOST_GIT, ...at(path), "rev-list", "--no-merges", `${base}..HEAD`]);
  if (listed.code !== 0) return null;
  const matches: string[] = [];
  for (const commit of listed.stdout.split("\n").map((l) => l.trim()).filter(Boolean)) {
    if ((await changeOf(path, commit)) === want) matches.push(commit);
  }
  return matches.length === 1 ? matches[0]! : null;
}

/** The card's anchor read from its branch: its tests commit (`test(<id8>): scenarios`) and that commit's parent, the card's start. Records of
 *  either can be stale after the machine replays the card (DISCOVER-300), so the branch decides; a record is only a hint among several such
 *  commits (the one with its change, else the newest). Null when the branch holds none: no tests step yet, or a person's rewrite dropped it. */
export async function cardAnchor(path: string, id8: string, hint: string | null): Promise<{ testsCommit: string; start: string } | null> {
  if (!/^[0-9a-f]{8}$/.test(id8)) return null;
  const log = await exec("git", [...HOST_GIT, ...at(path), "log", "-n", "500", "--format=%H%x00%P%x00%s", "HEAD"]);
  if (log.code !== 0) return null;
  const subject = `test(${id8}): scenarios`;
  const found = log.stdout.split("\n").map((l) => l.split("\0")).filter((p) => p.length === 3 && p[2] === subject && p[1]!.split(" ").length === 1).map((p) => ({ sha: p[0]!, parent: p[1]! }));
  if (found.length === 0) return null;
  const valid = (s: string | null): s is string => s !== null && /^[0-9a-f]{7,64}$/.test(s);
  let pick = valid(hint) ? found.find((f) => f.sha.startsWith(hint)) : undefined;
  if (!pick && found.length > 1 && valid(hint)) {
    const want = await changeOf(path, hint);
    if (want) for (const f of found) if ((await changeOf(path, f.sha)) === want) { pick = f; break; }
  }
  pick ??= found[0]!;
  return { testsCommit: pick.sha, start: pick.parent };
}

/** What the commit `sha` changed, only when it is an ancestor of HEAD (the machine's own tests commit, never one found by its subject); null otherwise. */
export async function readCommitDiff(path: string, sha: string): Promise<{ nameStatus: string; diff: string; modes: Record<string, string>; testRegions: Record<string, Array<[number, number]>>; testRegionsBefore: Record<string, Array<[number, number]>>; parent: string } | null> {
  if (!/^[0-9a-f]{7,64}$/.test(sha)) return null;
  if ((await exec("git", [...HOST_GIT, ...at(path), "merge-base", "--is-ancestor", sha, "HEAD"])).code !== 0) return null;
  const [nameStatus, diff, raw, parent] = await Promise.all([
    execOrThrow("git", [...HOST_GIT, ...at(path), "show", "--name-status", "--format=", sha]),
    execOrThrow("git", [...HOST_GIT, ...at(path), "show", "--no-color", "--no-ext-diff", "--format=", sha]),
    execOrThrow("git", [...HOST_GIT, ...at(path), "show", "--raw", "--format=", sha]),
    execOrThrow("git", [...HOST_GIT, ...at(path), "rev-parse", `${sha}^`]).catch(() => ""),
  ]);
  return { nameStatus, diff, modes: modesOf(raw), testRegions: await rustRegionsOf(path, rustFilesOf(nameStatus, "after"), sha), testRegionsBefore: parent ? await rustRegionsOf(path, rustFilesOf(nameStatus, "before"), parent) : {}, parent };
}

/** The files of `sha` (the tests commit) changed since only in formatting: the repo's formatter reflowed them, and nothing they say changed. */
export async function reformattedSince(path: string, sha: string): Promise<string[]> {
  if (!/^[0-9a-f]{7,64}$/.test(sha)) return [];
  const files = (await exec("git", [...HOST_GIT, ...at(path), "show", "--name-only", "--format=", sha])).stdout.split("\n").map((l) => l.trim()).filter(Boolean);
  if (files.length === 0) return [];
  const diff = await exec("git", [...HOST_GIT, ...at(path), "diff", "--no-color", "--no-ext-diff", sha, "HEAD", "--", ...files]);
  if (diff.code !== 0 || !diff.stdout.trim()) return [];
  const added = addedLinesOf(diff.stdout);
  const removed = removedLinesOf(diff.stdout);
  const touched = [...new Set([...added, ...removed].map((l) => l.path))];
  return [...formattingOnly(touched, added, removed)];
}

/** The branch the worktree is on (`HEAD` when detached). */
export function currentBranch(path: string): Promise<string> {
  return execOrThrow("git", [...HOST_GIT, ...at(path), "rev-parse", "--abbrev-ref", "HEAD"]);
}

/** The commits between `sinceSha` and HEAD (`git log <sha>..HEAD`), newest first, each with its files' names and added and removed line counts (`--numstat`); never a diff, never selected by a date the agent could set. At most 100 commits, 200 files a commit and 300 characters of path; anything that is not a sha gives nothing. */
export async function commitsSince(path: string, sinceSha: string): Promise<Array<{ sha: string; files: Array<{ path: string; added: number; removed: number }> }>> {
  if (!/^[0-9a-f]{7,64}$/.test(sinceSha)) return [];
  const out = await exec("git", [...HOST_GIT, ...at(path), "log", `${sinceSha}..HEAD`, "-n", "100", "--numstat", "--format=commit %H"]);
  if (out.code !== 0) return [];
  const commits: Array<{ sha: string; files: Array<{ path: string; added: number; removed: number }> }> = [];
  for (const line of out.stdout.split("\n")) {
    if (line.startsWith("commit ")) {
      commits.push({ sha: line.slice(7).trim(), files: [] });
    } else if (line.trim() && commits.length > 0) {
      const [added, removed, ...name] = line.split("\t");
      const files = commits.at(-1)!.files;
      // A binary file counts "-": no line numbers to give.
      if (files.length < 200) files.push({ path: name.join("\t").slice(0, 300), added: Number(added) || 0, removed: Number(removed) || 0 });
    }
  }
  return commits;
}

/** What the worktree has uncommitted or untracked, one `git status --porcelain` line each: `XY path`, the path from the fourth character.
 *  The first line keeps its leading space (` M path`): `execOrThrow` trims its output, which would turn it into `M path` and cut a letter off the path. */
export async function dirtyFiles(path: string): Promise<string[]> {
  assertNoNestedRepository(path);
  const result = await exec("git", [...HOST_GIT, ...at(path), "status", "--porcelain"]);
  if (result.code !== 0) throw new Error(`git status failed: ${(result.stderr || result.stdout).trim()}`);
  const status = result.stdout.trimEnd();
  return status === "" ? [] : status.split("\n");
}

/** What git says of the checkout's `origin`: `slug` is `owner/name`, or null when git says it has none (exit 2, no such remote) or it is not on GitHub; null
 *  itself when git could not say (it failed, or could not run), which is no answer about the remote. */
export async function originAnswer(cwd: string): Promise<{ slug: string | null } | null> {
  // A card's workspace answers from the machine's repository; a repository's own path from itself; a folder under the workspaces
  // directory with no repository of the machine's is nobody's to ask, so it fails closed (git there would read the folder's own `.git`).
  const pinned = existsSync(machineGitDir(cwd));
  if (!pinned && isUnderWorkspaces(cwd)) return { slug: null };
  const url = await exec("git", [...HOST_GIT, ...(pinned ? at(cwd) : ["-C", cwd]), "remote", "get-url", "origin"]).catch(() => null);
  if (!url) return null;
  if (url.code === 0) return { slug: slugOfRemote(url.stdout.trim()) };
  return url.code === 2 ? { slug: null } : null;
}

/** `owner/name` of the checkout's `origin` remote, or null when it has none or it is not on GitHub. */
export async function originSlugOf(cwd: string): Promise<string | null> {
  return (await originAnswer(cwd))?.slug ?? null;
}


/** A PR task's checkout: `<dir>/<repo>/pr-<number>-<head slug>`, beside the task worktrees. */
export function prWorktreePath(repoPath: string, worktreesDir: string, number: number, headRef: string): string {
  return join(worktreesDir, basename(repoPath), `pr-${number}-${slug(headRef)}`);
}

/**
 * A person retargeted a stacked card's PR to the default branch by hand (its parent is gone): nothing is replayed. The recorded base moves to
 * the merge base of the branch and `origin/<default branch>` and the parent's branch name is forgotten, so the card's diffs are what the PR now shows.
 */
export async function forgetBase(
  run: GitExec,
  worktreePath: string,
  repoPath: string,
  defaultBranchOf: (repoPath: string) => Promise<string | null> = defaultBranch,
): Promise<RebaseResult> {
  const recorded = await stackOf(worktreePath);
  if (!recorded.sha) return { ok: false, error: "the card has no recorded base", conflicts: [] };
  const nested = nestedRefusal(worktreePath);
  if (nested) return nested;
  const base = await defaultTarget(defaultBranchOf, repoPath);
  if (typeof base !== "string") return base;
  const fetched = await run("git", [...HOST_GIT, ...at(worktreePath), "fetch", "--quiet", "--end-of-options", "origin", base], { timeoutMs: FETCH_TIMEOUT });
  if (fetched.code !== 0) return failed("git fetch", fetched);
  const mergeBase = await run("git", [...HOST_GIT, ...at(worktreePath), "merge-base", "HEAD", `origin/${base}`]);
  if (mergeBase.code !== 0 || !/^[0-9a-f]{40,64}$/.test(mergeBase.stdout.trim())) return failed("reading the merge base", mergeBase);
  await run("git", [...HOST_GIT, ...at(worktreePath), "update-ref", BASE_REF, mergeBase.stdout.trim()]);
  await run("git", [...HOST_GIT, ...at(worktreePath), "config", "--local", "--unset", BASE_KEY]);
  return { ok: true, onto: `origin/${base}` };
}
