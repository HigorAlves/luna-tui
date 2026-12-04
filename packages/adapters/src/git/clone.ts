// A card's workspace: a work folder `W` (what a container sees at /work) and `M`, the machine's own bare git
// directory for the card (packages/adapters/src/git/machine-repo.ts), which no container ever sees. `M` holds the card's branch,
// the only remotes and the push settings copied from the user's repository; the host runs git only there, with
// `W` as the work tree. Whatever a container leaves in `W` (its own `.git` included) is data, never configuration.
import { cpSync, existsSync, mkdirSync, readdirSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { basename, dirname, join } from "node:path";

import { exec, execOrThrow } from "@adapters/process/exec.ts";
import { at, machineGitDir, machineRepoRoot } from "./machine-repo.ts";
import { repoAddsGitlink, branchExists, clearStaleLock, diffText, headCommit, resetWorktree, stackOf, startPoint } from "./worktree.ts";
import { type Workspace } from "@hardness/application/shared";
import { BASE_REF, HOST_GIT, isBranchName } from "@hardness/domain/shared";

const CLONE_TIMEOUT_MS = 300_000;
/** Set in the repository of a fresh workspace, which nothing else sets. */
const FRESH_KEY = "luna.fresh";

/** The `http.*` settings a push may need of a checkout: its proxy, its certificate authorities, its buffers. */
const HTTP_COPIED = new Set(["proxy", "proxyauthmethod", "proxysslcainfo", "sslcainfo", "sslcapath", "sslbackend", "postbuffer", "version", "lowspeedlimit", "lowspeedtime"]);

/** The settings of a repository's config a push needs, and nothing else.
 *  Git lower-cases a key's section and variable (never its subsection), so a key is matched by its parts. */
function isCopied(key: string): boolean {
  const first = key.indexOf(".");
  const last = key.lastIndexOf(".");
  if (first === -1) return false;
  const section = key.slice(0, first);
  const variable = key.slice(last + 1);
  const subsection = last > first ? key.slice(first + 1, last) : null;
  if (section === "remote") return subsection === "origin";
  if (section === "url") return subsection !== null && variable === "insteadof";
  // Never `credential.*`: a helper is a command that git hands the machine's token to.
  // Of `http.*` only how to reach the network: never a header, a cookie, a redirect or a certificate nobody checks.
  if (section === "http") return HTTP_COPIED.has(variable);
  if (section === "user") return true;
  return section === "core" && variable === "sshcommand";
}

/** The local config entries a repository has that a card's repository keeps, as `[key, value]` pairs in file order. `gitArgs` names it: `["-C", repo]` or `["--git-dir=<M>"]`. */
export async function copiedSettings(gitArgs: string[]): Promise<Array<[string, string]>> {
  const out = await exec("git", [...HOST_GIT, ...gitArgs, "config", "--local", "-z", "--list"]);
  if (out.code !== 0) return [];
  const pairs: Array<[string, string]> = [];
  for (const entry of out.stdout.split("\0")) {
    if (!entry) continue;
    const nl = entry.indexOf("\n");
    const key = nl === -1 ? entry : entry.slice(0, nl);
    if (isCopied(key)) pairs.push([key, nl === -1 ? "" : entry.slice(nl + 1)]);
  }
  return pairs;
}

/** Whether `path` is a card's workspace: it has a repository of the machine's. A linked worktree of the user's repository is not. */
export const isClone = (path: string): boolean => existsSync(machineGitDir(path));

const inMachine = (path: string) => ["--git-dir=" + machineGitDir(path)];

/** The objects directory of a repository of the user's (the common one, for a linked worktree). */
const objectsOf = (repoPath: string): Promise<string> => execOrThrow("git", [...HOST_GIT, "-C", repoPath, "rev-parse", "--path-format=absolute", "--git-path", "objects"]);

/**
 * A new repository for the workspace at `path`, with `branch` at `sha`. Its history is borrowed in place from `objects`
 * (the user's repository, or another card's `M`) through alternates: nothing is copied, and the host never writes through
 * them, so the repository holds only the card's own new objects. `origin` is `fallbackOrigin` unless `settingsFrom` names one.
 */
async function seedMachineRepo(path: string, objects: string, sha: string, branch: string, settingsFrom: string[], fallbackOrigin: string): Promise<void> {
  const machine = machineGitDir(path);
  rmSync(machine, { recursive: true, force: true });
  mkdirSync(dirname(machine), { recursive: true });
  await execOrThrow("git", [...HOST_GIT, "init", "--bare", "--quiet", machine]);
  mkdirSync(join(machine, "objects", "info"), { recursive: true });
  writeFileSync(join(machine, "objects", "info", "alternates"), `${objects}\n`);
  const git = (...args: string[]) => execOrThrow("git", [...HOST_GIT, ...inMachine(path), ...args]);
  await git("config", "gc.auto", "0");
  const present = await exec("git", [...HOST_GIT, ...inMachine(path), "cat-file", "-e", `${sha}^{commit}`]);
  if (present.code !== 0) throw new Error(`the commit ${sha.slice(0, 7)} is not in ${objects}`);
  await git("update-ref", `refs/heads/${branch}`, sha);
  await git("symbolic-ref", "HEAD", `refs/heads/${branch}`);
  // What the repository already had is not the card's to lose: it counts as pushed from the start.
  await git("update-ref", "refs/luna/pushed/base", sha);
  // The push settings of the repository the card belongs to; with no remote, origin is the repository itself.
  const settings = await copiedSettings(settingsFrom);
  if (!settings.some(([key]) => key === "remote.origin.url")) await git("config", "remote.origin.url", fallbackOrigin);
  for (const [key, value] of settings) await git("config", "--local", "--add", key, value);
}

/** Puts the branch's files in `path` and the index in step with it. The folder is the card's; the repository is the machine's. */
async function checkoutWork(path: string, branch: string): Promise<void> {
  mkdirSync(path, { recursive: true });
  await execOrThrow("git", [...HOST_GIT, ...at(path), "checkout", "--quiet", "--force", branch]);
}

/**
 * Creates the card's workspace unless it exists: the card's repository, seeded with the branch from origin's default
 * branch after a fetch in the user's repository (its HEAD with no origin), and the work folder checked out from it.
 * An existing workspace is reused and a stale `index.lock` cleared.
 */
export async function ensureClone(repoPath: string, workspace: Workspace, base?: { branch: string }): Promise<void> {
  const machine = machineGitDir(workspace.path);
  if (existsSync(machine)) {
    if (!existsSync(workspace.path)) await checkoutWork(workspace.path, workspace.branch);
    await clearStaleLock(workspace.path);
    return;
  }
  if (base) return ensureStackedClone(repoPath, workspace, base.branch);
  const start = await startPoint(repoPath);
  const sha = await execOrThrow("git", [...HOST_GIT, "-C", repoPath, "rev-parse", "--verify", `${start}^{commit}`]);
  await seedMachineRepo(workspace.path, await objectsOf(repoPath), sha, workspace.branch, ["-C", repoPath], repoPath);
  await checkoutWork(workspace.path, workspace.branch);
}

/**
 * A stacked card's workspace: the parent's branch is fetched from `origin` into the user's repository (never read from another card's
 * repository or folder), the range from its merge base with the default branch holds no gitlink, and the card's repository is seeded at
 * that tip. The tip is recorded as `refs/luna/base` and the name as `luna.baseBranch`: what later diffs and rebases read.
 */
async function ensureStackedClone(repoPath: string, workspace: Workspace, branch: string): Promise<void> {
  if (!isBranchName(branch)) throw new Error(`not a usable branch name: ${JSON.stringify(branch)}`);
  const fetched = await exec("git", [...HOST_GIT, "-C", repoPath, "fetch", "--quiet", "--end-of-options", "origin", `+refs/heads/${branch}:refs/remotes/origin/${branch}`], { timeoutMs: CLONE_TIMEOUT_MS });
  if (fetched.code !== 0) throw new Error(`git fetch origin ${branch} failed: ${(fetched.stderr || fetched.stdout).trim()}`);
  const sha = await execOrThrow("git", [...HOST_GIT, "-C", repoPath, "rev-parse", "--verify", `refs/remotes/origin/${branch}^{commit}`]);
  const start = await startPoint(repoPath);
  if (await repoAddsGitlink(exec, repoPath, start, sha)) throw new Error(`the parent's branch ${branch} adds a nested repository (mode 160000): the card was not started on it`);
  await seedMachineRepo(workspace.path, await objectsOf(repoPath), sha, workspace.branch, ["-C", repoPath], repoPath);
  await execOrThrow("git", [...HOST_GIT, ...inMachine(workspace.path), "update-ref", BASE_REF, sha]);
  await execOrThrow("git", [...HOST_GIT, ...inMachine(workspace.path), "config", "luna.baseBranch", branch]);
  await checkoutWork(workspace.path, workspace.branch);
}

/**
 * Moves a card's linked worktree to a workspace of its own before its next writable run: the same branch at the same
 * commit, uncommitted and untracked work carried over, the worktree removed from the repository, and the repository's
 * local branch deleted only when the card's repository holds the same head. A workspace that is already one (or missing) is left alone.
 */
export async function moveToClone(repoPath: string, workspace: Workspace): Promise<void> {
  const old = workspace.path;
  if (!existsSync(join(old, ".git")) || isClone(old)) return;
  // One-time migration of a worktree made before cards had their own repository: its HEAD is read once, here.
  const head = await execOrThrow("git", [...HOST_GIT, "-C", old, "rev-parse", "HEAD"]); // legacy worktree
  const staging = `${old}.moving`;
  try {
    rmSync(staging, { recursive: true, force: true });
    // Seed under the final path's name: the repository is keyed by the folder it serves.
    await seedMachineRepo(old, await objectsOf(repoPath), head, workspace.branch, ["-C", repoPath], repoPath);
    mkdirSync(staging, { recursive: true });
    // The work tree as the agent left it: every entry but the git link, symlinks kept as links.
    for (const name of readdirSync(old)) {
      if (name !== ".git") cpSync(join(old, name), join(staging, name), { recursive: true, verbatimSymlinks: true, force: true });
    }
    const keep = await exec("git", [...HOST_GIT, "-C", repoPath, "rev-parse", "--verify", "--quiet", `refs/heads/${workspace.branch}`]);
    await execOrThrow("git", [...HOST_GIT, "-C", repoPath, "worktree", "remove", "--force", old]);
    rmSync(old, { recursive: true, force: true });
    renameSync(staging, old);
    // The index in step with the branch, the files as they are: what differs shows as the agent's uncommitted work.
    await execOrThrow("git", [...HOST_GIT, ...at(old), "read-tree", workspace.branch]);
    if (keep.code === 0 && keep.stdout.trim() === head && (await branchExists(repoPath, workspace.branch))) {
      await exec("git", [...HOST_GIT, "-C", repoPath, "branch", "-D", "--", workspace.branch]);
    }

  } catch (error) {
    // A half-made move leaves nothing that could be mistaken for the card's workspace: the repository it made and the staging folder go; the worktree is as it was.
    rmSync(staging, { recursive: true, force: true });
    if (existsSync(join(old, ".git"))) rmSync(machineGitDir(old), { recursive: true, force: true });
    throw error;
  }
}

/** A PR task's workspace at `path`: the PR's head branch fetched from the repository's remote, checked out and tracking `origin/<headRef>`, so a fix lands on the PR's own branch. An existing workspace is reused. */
export async function ensurePrClone(repoPath: string, headRef: string, path: string): Promise<void> {
  if (isClone(path)) {
    if (!existsSync(path)) await checkoutWork(path, headRef);
    await clearStaleLock(path);
    return;
  }
  if (!isBranchName(headRef)) throw new Error(`not a usable branch name: ${JSON.stringify(headRef)}`);
  const fetched = await exec("git", [...HOST_GIT, "-C", repoPath, "fetch", "--quiet", "--end-of-options", "origin", `+refs/heads/${headRef}:refs/remotes/origin/${headRef}`], { timeoutMs: CLONE_TIMEOUT_MS });
  if (fetched.code !== 0) throw new Error(`git fetch origin ${headRef} failed: ${(fetched.stderr || fetched.stdout).trim()}`);
  const sha = await execOrThrow("git", [...HOST_GIT, "-C", repoPath, "rev-parse", "--verify", `refs/remotes/origin/${headRef}^{commit}`]);
  await seedMachineRepo(path, await objectsOf(repoPath), sha, headRef, ["-C", repoPath], repoPath);
  await execOrThrow("git", [...HOST_GIT, ...inMachine(path), "update-ref", `refs/remotes/origin/${headRef}`, sha]);
  await execOrThrow("git", [...HOST_GIT, ...inMachine(path), "branch", "--set-upstream-to", `origin/${headRef}`, headRef]);
  await checkoutWork(path, headRef);
}

/**
 * Brings a PR task's workspace to the PR's head as it is now, before a watching card loops back. The head is fetched exactly as
 * `ensurePrClone` fetches it, into the user's repository; the card's repository (the machine's) gets any objects it lacks, then its
 * branch and `refs/remotes/origin/<headRef>` move to that commit, and the work folder is reset to it, which also follows a force-push.
 * Host git runs only against the card's repository, with the folder as work tree. Commits the machine has not pushed are never reset:
 * the workspace is left as it is and the call throws, so the caller escalates instead of losing work. A workspace that does not exist yet is left to `ensurePrClone`.
 */
export async function syncPrHead(repoPath: string, headRef: string, path: string): Promise<void> {
  if (!isBranchName(headRef)) throw new Error(`not a usable branch name: ${JSON.stringify(headRef)}`);
  if (!isClone(path)) return;
  const fetched = await exec("git", [...HOST_GIT, "-C", repoPath, "fetch", "--quiet", "--end-of-options", "origin", `+refs/heads/${headRef}:refs/remotes/origin/${headRef}`], { timeoutMs: CLONE_TIMEOUT_MS });
  if (fetched.code !== 0) throw new Error(`git fetch origin ${headRef} failed: ${(fetched.stderr || fetched.stdout).trim()}`);
  const sha = await execOrThrow("git", [...HOST_GIT, "-C", repoPath, "rev-parse", "--verify", `refs/remotes/origin/${headRef}^{commit}`]);
  const git = (...args: string[]) => execOrThrow("git", [...HOST_GIT, ...inMachine(path), ...args]);
  const current = await exec("git", [...HOST_GIT, ...inMachine(path), "rev-parse", "--verify", "--quiet", `refs/heads/${headRef}^{commit}`]);
  if (current.code === 0 && current.stdout.trim() === sha) return;
  const unpushed = await unpushedCommits(path);
  if (unpushed.length > 0) throw new Error(`the workspace has ${unpushed.length} commit(s) not pushed (${unpushed[0]!.slice(0, 7)}...); it was not moved to the PR's new head ${sha.slice(0, 7)}`);
  // The commit is in the user's repository, whose objects the card's repository borrows; fetch it only when it does not see it.
  const seen = await exec("git", [...HOST_GIT, ...inMachine(path), "cat-file", "-e", `${sha}^{commit}`]);
  if (seen.code !== 0) {
    const brought = await exec("git", [...HOST_GIT, ...inMachine(path), "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--end-of-options", repoPath, `+refs/remotes/origin/${headRef}:refs/luna/synced`], { timeoutMs: CLONE_TIMEOUT_MS });
    if (brought.code !== 0) throw new Error(`could not bring the PR's head ${sha.slice(0, 7)} into the workspace: ${(brought.stderr || brought.stdout).trim()}`);
    await exec("git", [...HOST_GIT, ...inMachine(path), "update-ref", "-d", "refs/luna/synced"]);
  }
  await git("update-ref", `refs/heads/${headRef}`, sha);
  await git("update-ref", `refs/remotes/origin/${headRef}`, sha);
  // The PR's own commits are on the remote: they are pushed, not the card's to lose.
  await git("update-ref", `refs/luna/pushed/${headRef}`, sha);
  await git("symbolic-ref", "HEAD", `refs/heads/${headRef}`);
  await resetWorktree(path, sha);
}

/**
 * The PR's own change, read by host git instead of GitHub's diff API (which refuses a diff of over 20,000 lines): the base branch is
 * fetched into the user's repository exactly as `ensurePrClone` fetches the head, the card's repository (the machine's) gets any objects
 * it lacks, and the diff runs from the merge base to the card's head. Nothing caps its length. The card's refs and folder are left as
 * they were; the one ref made to bring objects over is deleted. Throws when the base cannot be fetched or has no merge base with the head.
 */
export async function localPrDiff(repoPath: string, baseRef: string, path: string): Promise<string> {
  if (!isBranchName(baseRef)) throw new Error(`not a usable branch name: ${JSON.stringify(baseRef)}`);
  if (!isClone(path)) throw new Error(`the card has no workspace at ${path} yet`);
  const fetched = await exec("git", [...HOST_GIT, "-C", repoPath, "fetch", "--quiet", "--end-of-options", "origin", `+refs/heads/${baseRef}:refs/remotes/origin/${baseRef}`], { timeoutMs: CLONE_TIMEOUT_MS });
  if (fetched.code !== 0) throw new Error(`git fetch origin ${baseRef} failed: ${(fetched.stderr || fetched.stdout).trim()}`);
  const sha = await execOrThrow("git", [...HOST_GIT, "-C", repoPath, "rev-parse", "--verify", `refs/remotes/origin/${baseRef}^{commit}`]);
  const git = (...args: string[]) => exec("git", [...HOST_GIT, ...inMachine(path), ...args], { timeoutMs: CLONE_TIMEOUT_MS });
  if ((await git("cat-file", "-e", `${sha}^{commit}`)).code !== 0) {
    const brought = await git("fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--end-of-options", repoPath, `+refs/remotes/origin/${baseRef}:refs/luna/pr-base`);
    await git("update-ref", "-d", "refs/luna/pr-base");
    if (brought.code !== 0) throw new Error(`could not bring the PR's base ${sha.slice(0, 7)} into the workspace: ${(brought.stderr || brought.stdout).trim()}`);
  }
  const mb = await git("merge-base", sha, "HEAD");
  if (mb.code !== 0 || !/^[0-9a-f]{40,64}$/.test(mb.stdout.trim())) throw new Error(`the PR's head and ${baseRef} have no merge base`);
  return diffText(path, mb.stdout.trim(), "HEAD");
}

/**
 * How many commits the PR gained since `since` that are neither merges nor in the base branch (as the user's repository last fetched it): 0 means everything
 * new came from merging the base. Null when the base ref or the commit is not usable, or git cannot say (a base the card's repository does not hold yet).
 */
export async function ownCommitsSince(repoPath: string, baseRef: string, path: string, since: string): Promise<number | null> {
  if (!isBranchName(baseRef) || !isClone(path) || !/^[0-9a-f]{7,40}$/i.test(since)) return null;
  const base = await exec("git", [...HOST_GIT, "-C", repoPath, "rev-parse", "--verify", "--quiet", `refs/remotes/origin/${baseRef}^{commit}`]);
  const sha = base.stdout.trim();
  if (base.code !== 0 || !/^[0-9a-f]{40,64}$/.test(sha)) return null;
  const counted = await exec("git", [...HOST_GIT, ...inMachine(path), "rev-list", "--count", "--no-merges", `${since}..HEAD`, "--not", sha], { timeoutMs: CLONE_TIMEOUT_MS });
  const n = Number(counted.stdout.trim());
  return counted.code === 0 && Number.isInteger(n) ? n : null;
}

/**
 * Gives the agent a git repository of its own in `W/.git` before a run: the old one is deleted (plain file removal, no git
 * run in it), a shallow clone of the card's branch (depth 50, nothing shared) is made from the card's repository into a
 * folder the machine owns beside the work folder, its remote removed so no host path or setting is left in its config, and
 * its `.git` is moved in. From then on it is the agent's, and the host never reads it. The work tree already equals the
 * branch tip (a retry resets it), so the new index is set to the tip and the agent starts clean.
 */
export async function refreshScratch(path: string, branch: string): Promise<void> {
  if (!isBranchName(branch)) throw new Error(`not a usable branch name: ${JSON.stringify(branch)}`);
  rmSync(join(path, ".git"), { recursive: true, force: true });
  const staging = `${path}.scratch`;
  rmSync(staging, { recursive: true, force: true });
  const cloned = await exec("git", [...HOST_GIT, "clone", "--quiet", "--depth=50", "--no-hardlinks", "--no-checkout", "--single-branch", "--branch", branch, "--", `file://${machineGitDir(path)}`, staging], { timeoutMs: CLONE_TIMEOUT_MS });
  if (cloned.code !== 0) throw new Error(`git clone failed: ${(cloned.stderr || cloned.stdout).trim() || `exit code ${cloned.code}`}`);
  // The folder is the machine's own and brand new: git may run in it.
  await execOrThrow("git", [...HOST_GIT, "-C", staging, "remote", "remove", "origin"]); // scratch staging
  await execOrThrow("git", [...HOST_GIT, "-C", staging, "reset", "--quiet"]); // scratch staging
  renameSync(join(staging, ".git"), join(path, ".git"));
  rmSync(staging, { recursive: true, force: true });
}

/**
 * A throwaway copy of the tracked files of the user's repository at `repoPath`, in the new folder `dest`: what a model that only reads the
 * code is shown. A shallow clone (depth 50, nothing shared) of the branch the repository has checked out, so the history is there and the
 * copy is the commit, never the checkout: no untracked or ignored file (`.env`, keys), no edit not committed, and `origin` removed so no
 * remote URL with a token is left in its config. A failure throws with git's message. The caller removes `dest`.
 */
export async function readCopy(repoPath: string, dest: string): Promise<void> {
  const cloned = await exec("git", [...HOST_GIT, "clone", "--quiet", "--depth=50", "--no-hardlinks", "--single-branch", "--", `file://${repoPath}`, dest], { timeoutMs: CLONE_TIMEOUT_MS });
  if (cloned.code !== 0) throw new Error(`git clone failed: ${(cloned.stderr || cloned.stdout).trim() || `exit code ${cloned.code}`}`);
  // The folder is the machine's own and brand new: git may run in it.
  await execOrThrow("git", [...HOST_GIT, "-C", dest, "remote", "remove", "origin"]); // read copy
}

/** Where the card's repository records the commit it last showed in the user's repository for a branch: a later rewrite may replace that commit and no other. */
const publishedRef = (branch: string): string => `refs/luna/published/${branch}`;

/** The line of git's refusal that says why, else the first one, else the exit code: `git fetch` prints "From <path>" before it says what it refused. */
function refusalOf(out: { code: number; stdout: string; stderr: string }): string {
  const lines = `${out.stderr}\n${out.stdout}`.split("\n").map((l) => l.trim()).filter(Boolean);
  const why = lines.find((l) => /rejected|refusing|fatal|error/i.test(l)) ?? lines[0];
  return why || `git refused (exit code ${out.code})`;
}

/**
 * Shows the card's branch in the user's repository as the same branch name, as a worktree's branch always was, but written by the
 * machine: the user's repository fetches it from the card's. Fast-forward only, so a person's own commits on the same name are
 * never overwritten, with one exception: after the machine rewrote the branch itself (a rebase, a merge round), the update is forced
 * while the repository's branch is still exactly the commit the machine showed last (`refs/luna/published/<branch>` in the card's
 * repository), so nobody's work on it is lost. Whatever git refuses (the branch is checked out there, say) is a note for the caller, never a failure.
 */
export async function publishBranch(repoPath: string, workspacePath: string, branch: string): Promise<{ ok: true } | { ok: false; note: string }> {
  if (!isBranchName(branch)) return { ok: false, note: `not a usable branch name: ${JSON.stringify(branch)}` };
  const fetch = (force: boolean) =>
    exec("git", [...HOST_GIT, "-C", repoPath, "fetch", "--no-tags", "--no-write-fetch-head", "--end-of-options", machineGitDir(workspacePath), `${force ? "+" : ""}refs/heads/${branch}:refs/heads/${branch}`], { timeoutMs: CLONE_TIMEOUT_MS });
  let fetched = await fetch(false);
  if (fetched.code !== 0) {
    const shown = await exec("git", [...HOST_GIT, "-C", repoPath, "rev-parse", "--verify", "--quiet", `refs/heads/${branch}^{commit}`]);
    const published = await exec("git", [...HOST_GIT, ...at(workspacePath), "rev-parse", "--verify", "--quiet", `${publishedRef(branch)}^{commit}`]);
    // The branch is where the machine left it: the machine's own rewrite may replace it. Anything else there is a person's.
    if (shown.code === 0 && published.code === 0 && shown.stdout.trim() === published.stdout.trim()) fetched = await fetch(true);
  }
  if (fetched.code !== 0) {
    const why = refusalOf(fetched);
    return { ok: false, note: `the branch ${branch} was not updated in the repository: ${/non-fast-forward/.test(why) ? "non-fast-forward, the repository's branch has commits the card's lacks" : why}` };
  }
  const tip = await exec("git", [...HOST_GIT, ...at(workspacePath), "rev-parse", "--verify", `refs/heads/${branch}^{commit}`]);
  if (tip.code === 0) await exec("git", [...HOST_GIT, ...at(workspacePath), "update-ref", publishedRef(branch), tip.stdout.trim()]);
  return { ok: true };
}

/** Whether `path` is a fresh workspace (`freshClone`): one a round of Verify or a fix works in, whose commits are the card's only after they are brought back. */
export async function isFreshWorkspace(path: string): Promise<boolean> {
  if (!isClone(path)) return false;
  return (await exec("git", [...HOST_GIT, ...inMachine(path), "config", "--local", "--get", FRESH_KEY])).code === 0;
}

/** The commits in a workspace's repository that the machine has not pushed (nothing under `refs/luna/pushed/*` holds them), newest first. */
export async function unpushedCommits(path: string): Promise<string[]> {
  const out = await exec("git", [...HOST_GIT, ...at(path), "log", "HEAD", "--not", "--glob=refs/luna/pushed/*", "--format=%H"]);
  return out.code === 0 ? out.stdout.split("\n").map((l) => l.trim()).filter(Boolean) : [];
}

/** The helper clones (`<card>.helper-<slice>-<attempt>`) a run of this process holds: the boot sweep leaves them alone. */
export const inUseClones = new Set<string>();

/** Removes a workspace and its repository. */
export function removeClone(path: string): void {
  rmSync(path, { recursive: true, force: true });
  rmSync(machineGitDir(path), { recursive: true, force: true });
}

/** The names, after `<card>.`, of every folder the machine makes beside a card's own, now or in an older version:
 *  `base-<sha>` (kept across rounds), `verify-<run>` (Verify's clone, kept on an escalation; a merge round's and a fix round's carry their label in the run part),
 *  the base clone an older version named inside a Verify clone's name (`verify-<run>.base-<sha>`), a helper's clone and an agent's scratch repository. */
const SIBLING = /^(?:(?:base-[0-9a-f]+|verify-[A-Za-z0-9]+)(?:\.base-[0-9a-f]+)?|helper-\d+-\d+|scratch|moving)$/;
/** The base clone an older version made inside a Verify clone's name: no current code makes it, so one found at boot is never in use. */
const LEGACY_BASE_CLONE = /\.verify-[A-Za-z0-9]+\.base-[0-9a-f]+$/;

/** The folders the machine makes beside a card's own (`SIBLING`), removed with their repositories when the card ends.
 *  Another card's folders, even one whose name starts with this one's, are never touched. */
export async function removeCardSiblings(cardPath: string): Promise<void> {
  const dir = dirname(cardPath);
  const prefix = `${basename(cardPath)}.`;
  let names: string[] = [];
  try {
    names = readdirSync(dir);
  } catch {
    return;
  }
  for (const name of names) {
    if (!name.startsWith(prefix)) continue;
    const rest = name.slice(prefix.length);
    if (SIBLING.test(rest)) removeClone(join(dir, name));
  }
}

/**
 * A new workspace at exactly `sha`, on `branch`, in a new folder: where Verify and fixes run. Its repository is cloned
 * from the card's (both the machine's), so nothing is shared with it, and takes the card's origin and push settings.
 */
export async function freshClone(cardPath: string, sha: string, branch: string, path: string): Promise<void> {
  if (!/^[0-9a-f]{40}$/.test(sha)) throw new Error(`not a commit id: ${JSON.stringify(sha)}`);
  if (!isBranchName(branch)) throw new Error(`not a usable branch name: ${JSON.stringify(branch)}`);
  if (existsSync(path) || existsSync(machineGitDir(path))) throw new Error(`${path} exists already`);
  const card = machineGitDir(cardPath);
  await seedMachineRepo(path, join(card, "objects"), sha, branch, ["--git-dir=" + card], card);
  // The card's base goes with it, so Verify and a fix round diff against the same commit.
  const stack = await stackOf(cardPath);
  if (stack.sha) await execOrThrow("git", [...HOST_GIT, ...inMachine(path), "update-ref", BASE_REF, stack.sha]);
  if (stack.branch) await execOrThrow("git", [...HOST_GIT, ...inMachine(path), "config", "luna.baseBranch", stack.branch]);
  await execOrThrow("git", [...HOST_GIT, ...inMachine(path), "config", "--local", FRESH_KEY, "true"]);
  await checkoutWork(path, branch);
}

/**
 * A read-only workspace of its own for one review pass, at the card's head as it is now: a fresh clone of the card's repository (the
 * PR's head, as `ensurePrClone` seeded it), on `branch`, at `path`. The card's own folder and repository are only read. Passes run at
 * once beside the main reviewer, and each run rebuilds its folder's scratch git, so they cannot share the card's. The caller removes it.
 */
export async function reviewClone(cardPath: string, path: string, branch: string): Promise<void> {
  if (!isClone(cardPath)) throw new Error(`the card has no workspace at ${cardPath} yet`);
  await freshClone(cardPath, await headCommit(cardPath), branch, path);
}

/**
 * Brings the commits made in a fresh workspace back into the card's: only as a fast-forward of the card's branch from `from`
 * (the commit the fresh workspace was made at). The card's branch must still be at `from` and the fresh branch must descend
 * from it; anything else is refused and nothing of the card changes. Both repositories are the machine's.
 */
export async function bringBack(cardPath: string, freshPath: string, branch: string, from: string): Promise<{ ok: true; head: string } | { ok: false; reason: string }> {
  if (!/^[0-9a-f]{40}$/.test(from) || !isBranchName(branch)) return { ok: false, reason: "not a commit id or a branch name" };
  const head = await exec("git", [...HOST_GIT, ...at(freshPath), "rev-parse", "--verify", `refs/heads/${branch}^{commit}`]);
  if (head.code !== 0) return { ok: false, reason: `the fresh workspace has no branch ${branch}` };
  const tip = head.stdout.trim();
  if (tip === from) return { ok: true, head: tip };
  const current = await exec("git", [...HOST_GIT, ...at(cardPath), "rev-parse", "--verify", `refs/heads/${branch}^{commit}`]);
  if (current.code !== 0 || current.stdout.trim() !== from) return { ok: false, reason: `the card's branch is no longer at ${from.slice(0, 7)}` };
  const ref = "refs/luna/brought-back";
  const fetched = await exec("git", [...HOST_GIT, ...at(cardPath), "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--end-of-options", machineGitDir(freshPath), `+refs/heads/${branch}:${ref}`], { timeoutMs: CLONE_TIMEOUT_MS });
  if (fetched.code !== 0) return { ok: false, reason: `fetch from the fresh workspace failed: ${(fetched.stderr || fetched.stdout).trim()}` };
  try {
    if ((await exec("git", [...HOST_GIT, ...at(cardPath), "merge-base", "--is-ancestor", from, tip])).code !== 0) return { ok: false, reason: "the fresh branch does not descend from the commit it was made at" };
    const merged = await exec("git", [...HOST_GIT, ...at(cardPath), "merge", "--ff-only", "--quiet", "--no-verify-signatures", tip]);
    return merged.code === 0 ? { ok: true, head: tip } : { ok: false, reason: `not a fast-forward: ${(merged.stderr || merged.stdout).trim()}` };
  } finally {
    await exec("git", [...HOST_GIT, ...at(cardPath), "update-ref", "-d", ref]);
  }
}

const KEPT_REF = /^refs\/luna\/merge\/[0-9a-f]{40,64}$/;
const STAGING_REF = "refs/luna/kept-merge";

/**
 * Keeps a merge commit of a fresh workspace in the card's repository under `refs/luna/merge/<base>`: the fresh repository's ref is set by the
 * machine, then fetched with every object checked, as `bringBack` fetches. Nothing of the card's branch changes. False when it could not be kept.
 */
export async function keepResolution(cardPath: string, freshPath: string, sha: string, ref: string): Promise<boolean> {
  if (!/^[0-9a-f]{40,64}$/.test(sha) || !KEPT_REF.test(ref)) return false;
  const staged = await exec("git", [...HOST_GIT, ...at(freshPath), "update-ref", STAGING_REF, sha]);
  if (staged.code !== 0) return false;
  try {
    const fetched = await exec("git", [...HOST_GIT, ...at(cardPath), "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--end-of-options", machineGitDir(freshPath), `+${STAGING_REF}:${ref}`], { timeoutMs: CLONE_TIMEOUT_MS });
    return fetched.code === 0;
  } finally {
    await exec("git", [...HOST_GIT, ...at(freshPath), "update-ref", "-d", STAGING_REF]);
  }
}

/** The reverse: the commit `ref` names in the card's repository, brought into the fresh workspace's (never checked out); null when the card has none. */
export async function takeResolution(cardPath: string, freshPath: string, ref: string): Promise<string | null> {
  if (!KEPT_REF.test(ref)) return null;
  const named = await exec("git", [...HOST_GIT, ...at(cardPath), "rev-parse", "--verify", "--quiet", `${ref}^{commit}`]);
  const sha = named.code === 0 ? named.stdout.trim() : "";
  if (!/^[0-9a-f]{40,64}$/.test(sha)) return null;
  const fetched = await exec("git", [...HOST_GIT, ...at(freshPath), "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--end-of-options", machineGitDir(cardPath), `+${ref}:${STAGING_REF}`], { timeoutMs: CLONE_TIMEOUT_MS });
  if (fetched.code !== 0) return null;
  await exec("git", [...HOST_GIT, ...at(freshPath), "update-ref", "-d", STAGING_REF]);
  return sha;
}

/** The fresh workspace Verify runs on, beside the card's as `<card>.verify-<run>`: made at the card's head, brought back as a fast-forward, removed with its repository. */
export const hostFreshWorkspace = {
  async make(cardPath: string, branch: string, runId: string, options?: { reuse?: boolean }): Promise<{ path: string; commit: string }> {
    const path = `${cardPath}.verify-${runId.replace(/[^A-Za-z0-9]/g, "").slice(0, 48)}`;
    // Reused as it is when asked (a resumed run whose container still works in it), and only when it is a clone the machine made.
    if (options?.reuse && existsSync(machineGitDir(path))) {
      const commit = await headCommit(path).catch(() => null);
      if (commit) return { path, commit };
    }
    removeClone(path);
    const commit = await headCommit(cardPath);
    await freshClone(cardPath, commit, branch, path);
    return { path, commit };
  },
  bringBack: (cardPath: string, freshPath: string, branch: string, from: string) => bringBack(cardPath, freshPath, branch, from),
  keepResolution,
  takeResolution,
  async remove(path: string): Promise<void> {
    removeClone(path);
  },
};

/**
 * Where a failing check is asked again on the base: a throwaway workspace at `sha` (the commit the card's change is measured from), beside the
 * card's folder as `<card>.base-<run>`. Made like Verify's fresh one, from the card's own repository, so nothing is shared with it.
 */
export const hostBaselineWorkspace = {
  /** One per base commit, beside the card's folder as `<card>.base-<sha>`: a later round on the same base reuses it, its tracked files put back as
   *  committed and its untracked ones removed, while what is ignored (the install, build output) stays, so the install is skipped (DISC-53: every
   *  round cloned and installed develop again). Removed with the card's workspace when the card ends. `_runId` is kept for the callers' shape. */
  async clone(cardPath: string, branch: string, _runId: string, sha: string): Promise<{ path: string }> {
    const path = `${cardPath}.base-${sha.replace(/[^0-9a-f]/g, "").slice(0, 12)}`;
    if (isClone(path) && (await headCommit(path).catch(() => null)) === sha) {
      const reset = await exec("git", [...HOST_GIT, ...at(path), "reset", "--hard", "--quiet", sha]);
      const cleaned = await exec("git", [...HOST_GIT, ...at(path), "clean", "-fdq"]);
      if (reset.code === 0 && cleaned.code === 0) return { path };
    }
    removeClone(path);
    await freshClone(cardPath, sha, branch, path);
    return { path };
  },
  /** Kept for the card's next round on the same base; the card's end removes it (`releaseWorktree`). */
  async remove(_path: string): Promise<void> {},
};

/**
 * What a crash can leave and nothing else removes, cleared at boot: the scratch folders beside the work folders (`<folder>.scratch`, where an
 * agent's repository is made), a ui-designer helper's clones (`<folder>.helper-<slice>-<attempt>`), a review pass's (`<run>.review`) and the copies of bundles the host was reading (`<state>/repos/in`). Answers what it removed.
 */
export async function removeLeftovers(workspacesDir: string): Promise<string[]> {
  const removed: string[] = [];
  const HELPER_CLONE = /\.(helper-\d+-\d+|review)$/;
  const drop = (path: string) => {
    rmSync(path, { recursive: true, force: true });
    removed.push(path);
  };
  const holding = join(machineRepoRoot(), "in");
  try {
    for (const name of readdirSync(holding)) drop(join(holding, name));
  } catch {
    // none
  }
  try {
    for (const repo of readdirSync(workspacesDir)) {
      for (const name of readdirSync(join(workspacesDir, repo))) {
        const path = join(workspacesDir, repo, name);
        if (name.endsWith(".scratch")) drop(path);
        // A ui-designer helper's clone (and its repository) a crash left; one a run of this process holds is not a leftover.
        else if (HELPER_CLONE.test(name) && !inUseClones.has(path)) {
          removeClone(path);
          removed.push(path);
        } else if (LEGACY_BASE_CLONE.test(name)) {
          // A base clone an older version made under a name no later round would ever find again (gigabytes, one per Verify run).
          removeClone(path);
          removed.push(path);
        }
      }
    }
  } catch {
    // none
  }
  return removed;
}
