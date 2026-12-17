import { execFileSync } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { describe, expect, it } from "vitest";

import { bringBack, copiedSettings, ensureClone, ensurePrClone, freshClone, hostBaselineWorkspace, inUseClones, isClone, isFreshWorkspace, localPrDiff, moveToClone, ownCommitsSince, publishBranch, readCopy, removeCardSiblings, removeClone, removeLeftovers, reviewClone, syncPrHead, unpushedCommits } from "../clone.ts";
import { configureMachineRepos, machineGitDir, machineRepoRoot } from "../machine-repo.ts";
import { gitTemplate } from "./git-template.ts";
import { branchBase, changedPaths, commitAll, ensureWorktree, nestedLockfilesAt, removeWorktree, scopeStartOf, workspaceFor } from "../worktree.ts";

const base = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"];
/** git in a repository of the user's. */
const git = (cwd: string, ...args: string[]) => execFileSync("git", ["-C", cwd, ...base, ...args], { encoding: "utf8" }).trim();
/** git on a card's workspace, the way the host runs it. */
const wgit = (path: string, ...args: string[]) => execFileSync("git", ["--git-dir=" + machineGitDir(path), "--work-tree=" + path, "-C", path, ...base, ...args], { encoding: "utf8" }).trim();

const plain = gitTemplate((root) => {
  const repo = join(root, "repo");
  mkdirSync(repo);
  git(repo, "init", "-q", "-b", "main");
  writeFileSync(join(repo, "a.txt"), "a\n");
  git(repo, "add", "-A");
  git(repo, "commit", "-q", "-m", "init");
});
const remoted = gitTemplate(
  (root) => {
    const repo = join(root, "repo");
    mkdirSync(repo);
    git(repo, "init", "-q", "-b", "main");
    writeFileSync(join(repo, "a.txt"), "a\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "init");
    const remote = join(root, "remote.git");
    execFileSync("git", ["init", "-q", "--bare", "-b", "main", remote]);
    git(repo, "remote", "add", "origin", remote);
    git(repo, "push", "-q", "origin", "main");
  },
  { origin: true },
);
/** The remote template, and `feat/pr` on the remote with `pr.txt`: it is not a branch of the user's repository. */
const prRemoted = gitTemplate(
  (root) => {
    const repo = join(root, "repo");
    mkdirSync(repo);
    git(repo, "init", "-q", "-b", "main");
    writeFileSync(join(repo, "a.txt"), "a\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "init");
    const remote = join(root, "remote.git");
    execFileSync("git", ["init", "-q", "--bare", "-b", "main", remote]);
    git(repo, "remote", "add", "origin", remote);
    git(repo, "push", "-q", "origin", "main");
    git(repo, "checkout", "-q", "-b", "feat/pr");
    writeFileSync(join(repo, "pr.txt"), "pr\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "pr");
    git(repo, "push", "-q", "origin", "feat/pr");
    git(repo, "checkout", "-q", "main");
    git(repo, "branch", "-q", "-D", "feat/pr");
  },
  { origin: true },
);

/** A repository with one commit on `main`, and where its cards' workspaces go. */
function repository(prefix: string): { root: string; repo: string; dir: string } {
  const root = plain.copy(prefix);
  return { root, repo: join(root, "repo"), dir: join(root, "cards") };
}

/** The same with a bare remote as origin. */
function withRemote(prefix: string) {
  const root = remoted.copy(prefix);
  return { root, repo: join(root, "repo"), dir: join(root, "cards"), remote: join(root, "remote.git") };
}

/** The remote has `feat/pr` too, one commit of `pr.txt` on `main`; the user's repository holds only `main`. */
function withPrBranch(prefix: string) {
  const root = prRemoted.copy(prefix);
  return { root, repo: join(root, "repo"), dir: join(root, "cards"), remote: join(root, "remote.git") };
}

/** A path that holds nothing, for a call that refuses its arguments before it runs git. */
const bare = (prefix: string) => realpathSync(mkdtempSync(join(tmpdir(), prefix)));

const task = { id: "11111111-2222-3333-4444-555555555555", title: "Fix it" } as never;

describe("a card's workspace is a folder and a repository of the machine's", () => {
  it("starts the card's branch at the repository's head, with the files checked out and no .git of its own in the folder", async () => {
    const { repo, dir } = repository("clone-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    expect(wgit(workspace.path, "rev-parse", "--abbrev-ref", "HEAD")).toBe(workspace.branch);
    expect(wgit(workspace.path, "rev-parse", "HEAD")).toBe(git(repo, "rev-parse", "HEAD"));
    expect(readFileSync(join(workspace.path, "a.txt"), "utf8")).toBe("a\n");
    expect(existsSync(join(workspace.path, ".git"))).toBe(false);
    expect(machineGitDir(workspace.path).startsWith(workspace.path)).toBe(false);
    expect(isClone(workspace.path)).toBe(true);
  });

  it("shares nothing with the user's repository: a commit leaves its branches, worktrees and objects as they were, and there is no alternates file", async () => {
    const { repo, dir } = repository("clone-");
    const before = { refs: git(repo, "for-each-ref"), objects: git(repo, "count-objects", "-v"), worktrees: git(repo, "worktree", "list") };
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    writeFileSync(join(workspace.path, "b.txt"), "b\n");
    expect(await commitAll(workspace.path, "feat: b")).toMatch(/^[0-9a-f]{40}$/);
    expect({ refs: git(repo, "for-each-ref"), objects: git(repo, "count-objects", "-v"), worktrees: git(repo, "worktree", "list") }).toEqual(before);
    // History is borrowed in place from the user's repository (read through, never written); the card's own objects are its own.
    expect(readFileSync(join(machineGitDir(workspace.path), "objects", "info", "alternates"), "utf8").trim()).toBe(join(repo, ".git", "objects"));
    expect(git(machineGitDir(workspace.path), "count-objects", "-v")).toMatch(/count: [1-9]|in-pack: 0/);
  });

  it("is made once: a second call keeps the workspace and what was committed in it, and a lost folder is checked out again", async () => {
    const { repo, dir } = repository("clone-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    writeFileSync(join(workspace.path, "b.txt"), "b\n");
    const sha = await commitAll(workspace.path, "feat: b");
    await ensureClone(repo, workspace);
    expect(wgit(workspace.path, "rev-parse", "HEAD")).toBe(sha);
    removeFolderOnly(workspace.path);
    await ensureClone(repo, workspace);
    expect(readFileSync(join(workspace.path, "b.txt"), "utf8")).toBe("b\n");
  });

  it("has origin at the repository's remote and push url, with the settings a push needs and nothing else of its config", async () => {
    const { repo, dir, root, remote } = withRemote("clone-");
    git(repo, "remote", "set-url", "--push", "origin", `${remote}-push`);
    git(repo, "config", "credential.helper", "store");
    git(repo, "config", "credential.https://github.com.helper", "!evil");
    git(repo, "config", "core.sshCommand", "ssh -i k");
    git(repo, "config", "url.https://x/.insteadOf", "x:");
    git(repo, "config", "core.fsmonitor", "touch /tmp/never");
    git(repo, "config", "alias.st", "status");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    expect(wgit(workspace.path, "remote", "get-url", "origin")).toBe(remote);
    expect(wgit(workspace.path, "remote", "get-url", "--push", "origin")).toBe(`${remote}-push`);
    // A helper is a command that is handed the machine's token: a card's repository names none.
    expect((await copiedSettings(["-C", repo])).map(([k]) => k).filter((k) => k.startsWith("credential"))).toEqual([]);
    expect(wgit(workspace.path, "config", "--local", "--list")).not.toMatch(/credential/);
    expect(wgit(workspace.path, "config", "--local", "core.sshCommand")).toBe("ssh -i k");
    expect(wgit(workspace.path, "config", "--local", "url.https://x/.insteadOf")).toBe("x:");
    expect((await copiedSettings(["-C", repo])).map(([k]) => k)).not.toContain("core.fsmonitor");
    expect(wgit(workspace.path, "config", "--local", "--list")).not.toMatch(/fsmonitor|alias/);
    expect(root).toBeTruthy();
  });

  it("uses the repository's path as origin when it has no remote", async () => {
    const { repo, dir } = repository("clone-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    expect(wgit(workspace.path, "remote", "get-url", "origin")).toBe(repo);
  });

  it("answers the card's own fork point when the user's branch is behind its remote, not where the local branch stands (DISC-53: develop was 19 behind origin)", async () => {
    const { repo, dir, remote } = withRemote("clone-");
    const old = git(repo, "rev-parse", "HEAD");
    // Someone else moves origin/main on; the user fetches but never pulls.
    const other = join(dir, "..", "other");
    execFileSync("git", ["clone", "-q", remote, other]);
    writeFileSync(join(other, "infra.tfvars"), "x = 1\n");
    git(other, "add", "-A");
    git(other, "commit", "-q", "-m", "chore: someone else's change");
    git(other, "push", "-q", "origin", "main");
    git(repo, "fetch", "-q", "origin");
    const upstream = git(repo, "rev-parse", "refs/remotes/origin/main");
    // The card was cut from the remote's tip, and adds its own commit.
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    wgit(workspace.path, "fetch", "-q", remote, "main");
    wgit(workspace.path, "reset", "-q", "--hard", upstream);
    writeFileSync(join(workspace.path, "b.txt"), "b\n");
    await commitAll(workspace.path, "feat: b");
    expect(git(repo, "rev-parse", "HEAD")).toBe(old);
    expect(await branchBase(workspace.path, repo)).toBe(upstream);
    expect(await changedPaths(workspace.path, repo)).toEqual(["b.txt"]);
  });

  it("answers branchBase and changedPaths as a worktree did, even after the repository moved on", async () => {
    const { repo, dir } = repository("clone-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    const fork = git(repo, "rev-parse", "HEAD");
    writeFileSync(join(workspace.path, "b.txt"), "b\n");
    await commitAll(workspace.path, "feat: b");
    writeFileSync(join(repo, "c.txt"), "c\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "later");
    expect(await branchBase(workspace.path, repo)).toBe(fork);
    expect(await changedPaths(workspace.path, repo)).toEqual(["b.txt"]);
  });
});

function removeFolderOnly(path: string): void {
  execFileSync("rm", ["-rf", path]);
}

describe("a card in flight moves from a linked worktree to a workspace of its own", () => {
  it("keeps the branch, its commits and the uncommitted and untracked work; the worktree and the repository's branch go", async () => {
    const { repo, dir } = repository("move-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureWorktree(repo, workspace);
    writeFileSync(join(workspace.path, "b.txt"), "b\n");
    git(workspace.path, "add", "-A");
    git(workspace.path, "commit", "-q", "-m", "feat: b");
    const sha = git(workspace.path, "rev-parse", "HEAD");
    writeFileSync(join(workspace.path, "a.txt"), "edited\n");
    writeFileSync(join(workspace.path, "new.txt"), "untracked\n");
    expect(isClone(workspace.path)).toBe(false);
    await moveToClone(repo, workspace);
    expect(isClone(workspace.path)).toBe(true);
    expect(existsSync(join(workspace.path, ".git"))).toBe(false);
    expect(wgit(workspace.path, "rev-parse", "--abbrev-ref", "HEAD")).toBe(workspace.branch);
    expect(wgit(workspace.path, "rev-parse", "HEAD")).toBe(sha);
    expect(wgit(workspace.path, "status", "--porcelain").split("\n").sort()).toEqual(["?? new.txt", "M a.txt"]);
    expect(git(repo, "worktree", "list").split("\n")).toHaveLength(1);
    expect(git(repo, "branch", "--list", workspace.branch)).toBe("");
  });

  it("keeps the repository's branch when it holds commits the workspace does not", async () => {
    const { repo, dir } = repository("move-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureWorktree(repo, workspace);
    writeFileSync(join(workspace.path, "b.txt"), "b\n");
    git(workspace.path, "add", "-A");
    git(workspace.path, "commit", "-q", "-m", "feat: b");
    git(workspace.path, "checkout", "-q", "--detach", "HEAD~1");
    await moveToClone(repo, workspace);
    expect(git(repo, "branch", "--list", workspace.branch)).toContain(workspace.branch);
  });

  it("does nothing to a workspace that already is one", async () => {
    const { repo, dir } = repository("move-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    const head = wgit(workspace.path, "rev-parse", "HEAD");
    writeFileSync(join(workspace.path, "w.txt"), "w\n");
    await moveToClone(repo, workspace);
    expect(wgit(workspace.path, "rev-parse", "HEAD")).toBe(head);
    expect(existsSync(join(workspace.path, "w.txt"))).toBe(true);
  });
});

describe("a PR task's workspace", () => {
  it("is at the PR's head fetched from the remote, tracking it, and pushes go to that remote branch", async () => {
    const { repo, dir, remote } = withPrBranch("pr-");
    const head = git(remote, "rev-parse", "feat/pr");
    const path = join(dir, "pr-clone");
    await ensurePrClone(repo, "feat/pr", path);
    expect(isClone(path)).toBe(true);
    expect(wgit(path, "rev-parse", "HEAD")).toBe(head);
    expect(wgit(path, "rev-parse", "--abbrev-ref", "HEAD")).toBe("feat/pr");
    expect(wgit(path, "rev-parse", "--abbrev-ref", "@{u}")).toBe("origin/feat/pr");
    writeFileSync(join(path, "fix.txt"), "fix\n");
    await commitAll(path, "fix");
    wgit(path, "push", "-q");
    expect(git(remote, "rev-parse", "feat/pr")).toBe(wgit(path, "rev-parse", "HEAD"));
    expect(git(repo, "branch", "--list", "feat/pr")).toBe("");
  });

  it("refuses a head ref shaped like an option", async () => {
    const dir = bare("pr-");
    await expect(ensurePrClone(join(dir, "repo"), "--upload-pack=x", join(dir, "p"))).rejects.toThrow(/branch/);
  });

  it("gives a review pass a clone of its own at the PR's head, not the default branch, and leaves the card's alone", async () => {
    const { repo, dir, remote } = withPrBranch("pr-review-");
    const head = git(remote, "rev-parse", "feat/pr");
    const card = join(dir, "pr-clone");
    await ensurePrClone(repo, "feat/pr", card);
    const pass = join(dir, "pass.review");
    await reviewClone(card, pass, "luna-review/review_security");
    expect(wgit(pass, "rev-parse", "HEAD")).toBe(head);
    expect(existsSync(join(pass, "pr.txt"))).toBe(true);
    expect(wgit(card, "rev-parse", "--abbrev-ref", "HEAD")).toBe("feat/pr");
    expect(wgit(card, "rev-parse", "HEAD")).toBe(head);
    removeClone(pass);
    expect(existsSync(pass)).toBe(false);
  });

  it("refuses a review clone of a card that has no workspace yet", async () => {
    const dir = bare("pr-review-none-");
    await expect(reviewClone(join(dir, "missing"), join(dir, "p.review"), "luna-review/x")).rejects.toThrow(/workspace/);
  });
});

describe("syncing a PR workspace to the PR's current head", () => {
  /** A PR branch on the remote with one commit, and a PR workspace on it; `push(file)` makes another clone-side commit on the remote branch. */
  async function pr() {
    const r = withPrBranch("sync-");
    const path = join(r.dir, "pr-clone");
    await ensurePrClone(r.repo, "feat/pr", path);
    const author = join(r.root, "author");
    execFileSync("git", ["clone", "-q", "-b", "feat/pr", r.remote, author]);
    return { ...r, path, author };
  }

  it("moves the branch, the remote ref and the files to a head the author pushed on top", async () => {
    const { repo, path, author, remote } = await pr();
    writeFileSync(join(author, "more.txt"), "more\n");
    git(author, "add", "-A");
    git(author, "commit", "-q", "-m", "more");
    git(author, "push", "-q", "origin", "feat/pr");
    await syncPrHead(repo, "feat/pr", path);
    const head = git(remote, "rev-parse", "feat/pr");
    expect(wgit(path, "rev-parse", "HEAD")).toBe(head);
    expect(wgit(path, "rev-parse", "refs/remotes/origin/feat/pr")).toBe(head);
    expect(existsSync(join(path, "more.txt"))).toBe(true);
    expect(await unpushedCommits(path)).toEqual([]);
  });

  it("follows a force-push to a head that does not descend from the old one, and drops stray files", async () => {
    const { repo, path, author, remote } = await pr();
    writeFileSync(join(path, "stray.txt"), "stray\n");
    git(author, "reset", "-q", "--hard", "HEAD~1");
    writeFileSync(join(author, "other.txt"), "other\n");
    git(author, "add", "-A");
    git(author, "commit", "-q", "-m", "rewritten");
    git(author, "push", "-q", "--force", "origin", "feat/pr");
    await syncPrHead(repo, "feat/pr", path);
    expect(wgit(path, "rev-parse", "HEAD")).toBe(git(remote, "rev-parse", "feat/pr"));
    expect(existsSync(join(path, "other.txt"))).toBe(true);
    expect(existsSync(join(path, "pr.txt"))).toBe(false);
    expect(existsSync(join(path, "stray.txt"))).toBe(false);
    expect(await unpushedCommits(path)).toEqual([]);
  });

  it("leaves a workspace with commits the machine has not pushed exactly as it is, and says so", async () => {
    const { repo, path, author } = await pr();
    writeFileSync(join(path, "mine.txt"), "mine\n");
    const mine = await commitAll(path, "mine");
    writeFileSync(join(author, "more.txt"), "more\n");
    git(author, "add", "-A");
    git(author, "commit", "-q", "-m", "more");
    git(author, "push", "-q", "origin", "feat/pr");
    await expect(syncPrHead(repo, "feat/pr", path)).rejects.toThrow(/not pushed/);
    expect(wgit(path, "rev-parse", "HEAD")).toBe(mine);
    expect(existsSync(join(path, "mine.txt"))).toBe(true);
  });

  it("does nothing when the head has not moved", async () => {
    const { repo, path } = await pr();
    const before = wgit(path, "rev-parse", "HEAD");
    await syncPrHead(repo, "feat/pr", path);
    expect(wgit(path, "rev-parse", "HEAD")).toBe(before);
  });
});

describe("what was pushed, and removing a workspace", () => {
  it("lists the commits the machine has not pushed, by what it recorded itself, and removes the folder and its repository", async () => {
    const { repo, dir } = repository("rm-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    expect(await unpushedCommits(workspace.path)).toEqual([]);
    writeFileSync(join(workspace.path, "b.txt"), "b\n");
    const sha = await commitAll(workspace.path, "feat: b");
    expect(await unpushedCommits(workspace.path)).toEqual([sha]);
    wgit(workspace.path, "update-ref", `refs/luna/pushed/${workspace.branch}`, "HEAD");
    expect(await unpushedCommits(workspace.path)).toEqual([]);
    writeFileSync(join(workspace.path, "c.txt"), "c\n");
    const second = await commitAll(workspace.path, "feat: c");
    expect(await unpushedCommits(workspace.path)).toEqual([second]);
    await removeWorktree(repo, workspace.path);
    expect(existsSync(workspace.path)).toBe(false);
    expect(existsSync(machineGitDir(workspace.path))).toBe(false);
  });

  it("does not take a ref a container could write as proof that a commit was pushed", async () => {
    const { repo, dir } = repository("rm-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    writeFileSync(join(workspace.path, "b.txt"), "b\n");
    const sha = await commitAll(workspace.path, "feat: b");
    // What a container can do to its own folder: plant a repository whose refs say everything was pushed.
    execFileSync("git", ["init", "-q", workspace.path]);
    git(workspace.path, "commit", "--allow-empty", "-q", "-m", "planted");
    git(workspace.path, "update-ref", "refs/luna/pushed/anything", "HEAD");
    expect(await unpushedCommits(workspace.path)).toContain(sha);
    removeClone(workspace.path);
  });
});

describe("a fresh workspace for Verify and fixes", () => {
  const card = async () => {
    const { repo, root, dir, remote } = withRemote("fresh-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    writeFileSync(join(workspace.path, "b.txt"), "b\n");
    const sha = (await commitAll(workspace.path, "feat: b"))!;
    return { repo, root, remote, workspace, sha };
  };

  it("is a new folder at exactly that commit, on the card's branch, with the card's remote, its own repository and nothing shared", async () => {
    const { root, remote, workspace, sha } = await card();
    writeFileSync(join(workspace.path, "later.txt"), "x\n");
    await commitAll(workspace.path, "feat: later");
    const path = join(root, "verify-clone");
    await freshClone(workspace.path, sha, workspace.branch, path);
    expect(wgit(path, "rev-parse", "HEAD")).toBe(sha);
    expect(wgit(path, "rev-parse", "--abbrev-ref", "HEAD")).toBe(workspace.branch);
    expect(wgit(path, "remote", "get-url", "origin")).toBe(remote);
    expect(machineGitDir(path)).not.toBe(machineGitDir(workspace.path));
    expect(readFileSync(join(machineGitDir(path), "objects", "info", "alternates"), "utf8").trim()).toBe(join(machineGitDir(workspace.path), "objects"));
    expect(existsSync(join(path, "later.txt"))).toBe(false);
    expect(existsSync(join(path, ".git"))).toBe(false);
  });

  it("makes a workspace at the base beside the card's, one per base commit, without the card's change; it outlives the round and goes with the card's siblings", async () => {
    const { workspace, sha } = await card();
    const base = wgit(workspace.path, "rev-parse", `${sha}~1`);
    const made = await hostBaselineWorkspace.clone(workspace.path, workspace.branch, "run-1-base", base);
    expect(made.path).toBe(`${workspace.path}.base-${base.slice(0, 12)}`);
    expect(wgit(made.path, "rev-parse", "HEAD")).toBe(base);
    expect(existsSync(join(made.path, "b.txt"))).toBe(false);
    await hostBaselineWorkspace.remove(made.path);
    expect(existsSync(made.path)).toBe(true);
    await removeCardSiblings(workspace.path);
    expect(existsSync(made.path)).toBe(false);
    expect(existsSync(machineGitDir(made.path))).toBe(false);
  });

  it("refuses a revision that is not a full commit id", async () => {
    const root = bare("fresh-sha-");
    await expect(freshClone(join(root, "card"), "HEAD", "task/x", join(root, "v"))).rejects.toThrow(/commit/);
  });

  it("brings back what was committed there only as a fast-forward of the card's branch, with the files", async () => {
    const { root, workspace, sha } = await card();
    const path = join(root, "verify-clone");
    await freshClone(workspace.path, sha, workspace.branch, path);
    writeFileSync(join(path, "t.test.ts"), "t\n");
    const added = (await commitAll(path, "test: more"))!;
    expect(await bringBack(workspace.path, path, workspace.branch, sha)).toEqual({ ok: true, head: added });
    expect(wgit(workspace.path, "rev-parse", "HEAD")).toBe(added);
    expect(existsSync(join(workspace.path, "t.test.ts"))).toBe(true);
  });

  it("brings nothing back when the card moved on, or when the fresh history was rewritten, and nothing when there is nothing", async () => {
    const { root, workspace, sha } = await card();
    const path = join(root, "verify-clone");
    await freshClone(workspace.path, sha, workspace.branch, path);
    wgit(path, "reset", "-q", "--hard", "HEAD~1");
    writeFileSync(join(path, "other.txt"), "o\n");
    await commitAll(path, "rewrite");
    const before = wgit(workspace.path, "rev-parse", "HEAD");
    expect(await bringBack(workspace.path, path, workspace.branch, sha)).toMatchObject({ ok: false });
    expect(wgit(workspace.path, "rev-parse", "HEAD")).toBe(before);
    const same = join(root, "same");
    await freshClone(workspace.path, sha, workspace.branch, same);
    expect(await bringBack(workspace.path, same, workspace.branch, sha)).toEqual({ ok: true, head: sha });
    writeFileSync(join(workspace.path, "moved.txt"), "m\n");
    await commitAll(workspace.path, "card moved");
    expect(await bringBack(workspace.path, path, workspace.branch, sha)).toMatchObject({ ok: false, reason: expect.stringContaining("no longer") });
  });
});

describe("the card's branch in the user's repository", () => {
  it("shows up there as the same branch, written by the machine, and follows each commit", async () => {
    const { repo, dir } = repository("publish-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    expect(git(repo, "branch", "--list", workspace.branch)).toBe("");
    expect(await publishBranch(repo, workspace.path, workspace.branch)).toEqual({ ok: true });
    expect(git(repo, "rev-parse", workspace.branch)).toBe(wgit(workspace.path, "rev-parse", "HEAD"));
    writeFileSync(join(workspace.path, "b.txt"), "b\n");
    const sha = await commitAll(workspace.path, "feat: b");
    expect(await publishBranch(repo, workspace.path, workspace.branch)).toEqual({ ok: true });
    expect(git(repo, "rev-parse", workspace.branch)).toBe(sha);
    expect(git(repo, "show", `${workspace.branch}:b.txt`)).toBe("b");
  });

  it("is a note, never a failure, when git refuses: the branch is checked out there, or has moved on without the card's commits", async () => {
    const { repo, dir } = repository("publish-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    writeFileSync(join(workspace.path, "b.txt"), "b\n");
    await commitAll(workspace.path, "feat: b");
    git(repo, "checkout", "-q", "-b", workspace.branch);
    const checkedOut = await publishBranch(repo, workspace.path, workspace.branch);
    expect(checkedOut).toMatchObject({ ok: false, note: expect.stringContaining(workspace.branch) });
    git(repo, "checkout", "-q", "main");
    writeFileSync(join(repo, "c.txt"), "c\n");
    git(repo, "checkout", "-q", workspace.branch);
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "a person's own commit on the same branch");
    git(repo, "checkout", "-q", "main");
    const mine = git(repo, "rev-parse", workspace.branch);
    expect(await publishBranch(repo, workspace.path, workspace.branch)).toMatchObject({ ok: false });
    expect(git(repo, "rev-parse", workspace.branch)).toBe(mine);
  });

  it("refuses a name shaped like an option", async () => {
    const root = bare("publish-");
    expect(await publishBranch(join(root, "repo"), join(root, "card"), "--upload-pack=x")).toMatchObject({ ok: false });
  });

  it("says why it refused: a branch with commits the card's lacks is a non-fast-forward, and the reason is never empty", async () => {
    const { repo, dir } = repository("publish-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    writeFileSync(join(repo, "c.txt"), "c\n");
    git(repo, "checkout", "-q", "-b", workspace.branch);
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "a person's own commit on the same branch");
    git(repo, "checkout", "-q", "main");
    const refused = await publishBranch(repo, workspace.path, workspace.branch);
    expect(refused).toMatchObject({ ok: false });
    if (refused.ok) throw new Error("unreachable");
    expect(refused.note).toMatch(/non-fast-forward/);
    expect(refused.note).not.toMatch(/: $/);
  });

  it("follows a branch the machine itself rewrote, but only while the repository's branch is still what it published", async () => {
    const { repo, dir } = repository("publish-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    writeFileSync(join(workspace.path, "b.txt"), "b\n");
    await commitAll(workspace.path, "feat: b");
    expect(await publishBranch(repo, workspace.path, workspace.branch)).toEqual({ ok: true });
    // A rebase or an amend rewrites the card's branch: the old tip is no ancestor of the new one.
    wgit(workspace.path, "reset", "-q", "--hard", "HEAD~1");
    writeFileSync(join(workspace.path, "b.txt"), "rewritten\n");
    const rewritten = (await commitAll(workspace.path, "feat: b, again"))!;
    expect(await publishBranch(repo, workspace.path, workspace.branch)).toEqual({ ok: true });
    expect(git(repo, "rev-parse", workspace.branch)).toBe(rewritten);
    // A person commits on the branch in the repository: that is theirs, and a rewrite no longer overwrites it.
    git(repo, "checkout", "-q", workspace.branch);
    writeFileSync(join(repo, "mine.txt"), "mine\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "mine");
    git(repo, "checkout", "-q", "main");
    const mine = git(repo, "rev-parse", workspace.branch);
    wgit(workspace.path, "reset", "-q", "--hard", "HEAD~1");
    writeFileSync(join(workspace.path, "b.txt"), "rewritten twice\n");
    await commitAll(workspace.path, "feat: b, once more");
    expect(await publishBranch(repo, workspace.path, workspace.branch)).toMatchObject({ ok: false });
    expect(git(repo, "rev-parse", workspace.branch)).toBe(mine);
  });
});

describe("telling a card's own workspace from a fresh one", () => {
  it("marks a fresh workspace, so what runs in it is never shown in the user's repository as the card's branch", async () => {
    const { root, repo, dir } = repository("fresh-mark-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    const sha = wgit(workspace.path, "rev-parse", "HEAD");
    const path = join(root, "verify-clone");
    await freshClone(workspace.path, sha, workspace.branch, path);
    expect(await isFreshWorkspace(path)).toBe(true);
    expect(await isFreshWorkspace(workspace.path)).toBe(false);
  });
});

describe("what a card's workspace leaves behind", () => {
  // Root reads a file whose mode is 000, so the move never fails as root. Stage and check containers run as a non-root user (hostUser()), so this holds in a card as in CI.
  it("removes a failed move's repository, so no half-made workspace is left to be mistaken for the card's", async () => {
    const { repo, dir } = repository("move-fail-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureWorktree(repo, workspace);
    writeFileSync(join(workspace.path, "secret.txt"), "x\n");
    chmodSync(join(workspace.path, "secret.txt"), 0o000);
    try {
      await expect(moveToClone(repo, workspace)).rejects.toThrow();
    } finally {
      chmodSync(join(workspace.path, "secret.txt"), 0o600);
    }
    expect(existsSync(machineGitDir(workspace.path))).toBe(false);
    expect(existsSync(`${workspace.path}.moving`)).toBe(false);
    expect(isClone(workspace.path)).toBe(false);
    // The worktree is untouched, so the move can be tried again.
    expect(git(repo, "worktree", "list")).toContain(workspace.path);
  });

  it("removes at boot the scratch folders and the bundle copies a crash left, and nothing else", async () => {
    const { repo, dir, root } = repository("left-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    const stateRoot = join(root, "state-repos");
    configureMachineRepos(stateRoot);
    mkdirSync(join(stateRoot, "in"), { recursive: true });
    writeFileSync(join(stateRoot, "in", "old.bundle"), "x");
    mkdirSync(`${workspace.path}.scratch`, { recursive: true });
    writeFileSync(join(`${workspace.path}.scratch`, "f"), "x");
    mkdirSync(`${workspace.path}.verify-run-1`, { recursive: true });
    const removed = await removeLeftovers(dir);
    expect(removed.sort()).toEqual([join(stateRoot, "in", "old.bundle"), `${workspace.path}.scratch`].sort());
    expect(existsSync(workspace.path)).toBe(true);
    expect(existsSync(`${workspace.path}.verify-run-1`)).toBe(true);
    expect(machineRepoRoot()).toBe(stateRoot);
  });
});

describe("removeLeftovers: a helper's clones (L7-7)", () => {
  it("removes a leftover <card>.helper-<slice>-<attempt> clone and its repository, never one a run of this process holds, never the card's own", async () => {
    const { repo, dir, root } = repository("left-helper-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    configureMachineRepos(join(root, "state-repos"));
    const leftover = `${workspace.path}.helper-2-1`;
    const live = `${workspace.path}.helper-3-1`;
    for (const path of [leftover, live]) {
      mkdirSync(path, { recursive: true });
      writeFileSync(join(path, "f"), "x");
      mkdirSync(machineGitDir(path), { recursive: true });
    }
    inUseClones.add(live);
    try {
      const removed = await removeLeftovers(dir);
      expect(removed).toEqual([leftover]);
    } finally {
      inUseClones.delete(live);
    }
    expect(existsSync(leftover)).toBe(false);
    expect(existsSync(machineGitDir(leftover))).toBe(false);
    expect(existsSync(live)).toBe(true);
    expect(existsSync(machineGitDir(live))).toBe(true);
    expect(existsSync(workspace.path)).toBe(true);
  });
});

describe("nestedLockfilesAt", () => {
  it("lists the lockfiles below the root of the card's commit by path and blob: never the folder, never a dependency's own", async () => {
    const { repo, dir } = repository("nested-locks-");
    for (const [path, text] of [["Cargo.lock", "root"], ["board/Cargo.lock", "board"], ["tools/web/package-lock.json", "{}"], ["vendor/x/go.sum", "v"], ["web/node_modules/dep/yarn.lock", "d"], ["docs/Cargo.lock.md", "no"]] as const) {
      mkdirSync(join(repo, path, ".."), { recursive: true });
      writeFileSync(join(repo, path), text);
    }
    git(repo, "add", "-A", "-f");
    git(repo, "commit", "-q", "-m", "locks");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    // A file the container wrote in the folder is not in the commit, so it is not a lockfile here.
    mkdirSync(join(workspace.path, "planted"), { recursive: true });
    writeFileSync(join(workspace.path, "planted/Cargo.lock"), "x");
    const head = wgit(workspace.path, "rev-parse", "HEAD");
    const found = await nestedLockfilesAt(workspace.path, head, ["Cargo.lock", "package-lock.json", "go.sum", "yarn.lock"]);
    expect(Object.keys(found).sort()).toEqual(["board/Cargo.lock", "tools/web/package-lock.json"]);
    expect(found["board/Cargo.lock"]).toBe(git(repo, "rev-parse", "HEAD:board/Cargo.lock"));
    expect(await nestedLockfilesAt(workspace.path, "not-a-sha", ["Cargo.lock"])).toEqual({});
  });
});

describe("scopeStartOf", () => {
  it("moves past default-branch history a person merged into the card's branch, so only the card's own files are its scope", async () => {
    const { repo, dir } = repository("scope-start-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    const start = wgit(workspace.path, "rev-parse", "HEAD");
    writeFileSync(join(workspace.path, "card.md"), "the card's change\n");
    wgit(workspace.path, "add", "-A");
    wgit(workspace.path, "commit", "-q", "-m", "card");
    // The default branch moves on with other people's files, and a person merges it into the card's branch.
    writeFileSync(join(repo, "theirs.ts"), "x\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "main moves");
    const main = git(repo, "rev-parse", "HEAD");
    wgit(workspace.path, "fetch", "-q", repo, "main");
    wgit(workspace.path, "merge", "-q", "--no-edit", "FETCH_HEAD");
    expect(wgit(workspace.path, "diff", "--name-only", `${start}..HEAD`).split("\n").sort()).toEqual(["card.md", "theirs.ts"]);
    const from = await scopeStartOf(workspace.path, repo, start);
    expect(from).toBe(main);
    expect(wgit(workspace.path, "diff", "--name-only", `${from}..HEAD`)).toBe("card.md");
  });

  it("takes the machine's own base ref when the branch holds it, even when the start is in no default-branch history (a squash-merged parent)", async () => {
    // PR #214: the card started on its parent's tip; the parent was squash-merged, so that tip never reached the default branch.
    const { repo, dir } = repository("scope-squash-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    writeFileSync(join(workspace.path, "parent.md"), "the parent's change\n");
    wgit(workspace.path, "add", "-A");
    wgit(workspace.path, "commit", "-q", "-m", "parent");
    const start = wgit(workspace.path, "rev-parse", "HEAD");
    writeFileSync(join(workspace.path, "card.md"), "the card's change\n");
    wgit(workspace.path, "add", "-A");
    wgit(workspace.path, "commit", "-q", "-m", "card");
    // The parent lands on main squashed, with more of main's work; the machine merges main and records it as the card's base.
    writeFileSync(join(repo, "parent.md"), "the parent's change\n");
    writeFileSync(join(repo, "theirs.ts"), "x\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "parent (squashed) and more");
    const main = git(repo, "rev-parse", "HEAD");
    wgit(workspace.path, "fetch", "-q", repo, "main");
    wgit(workspace.path, "merge", "-q", "--no-edit", "FETCH_HEAD");
    wgit(workspace.path, "update-ref", "refs/luna/base", main);
    const from = await scopeStartOf(workspace.path, repo, start);
    // The card's start with main merged in (main was merged, not rebased onto): it holds main, and only the card's own change is measured.
    expect(wgit(workspace.path, "merge-base", "--is-ancestor", main, from)).toBe("");
    expect(wgit(workspace.path, "diff", "--name-only", `${from}..HEAD`)).toBe("card.md");
    // A base ref the branch does not hold (main moved on, not merged) is not taken.
    git(repo, "commit", "-q", "--allow-empty", "-m", "later");
    wgit(workspace.path, "fetch", "-q", repo, "main");
    wgit(workspace.path, "update-ref", "refs/luna/base", wgit(workspace.path, "rev-parse", "FETCH_HEAD"));
    expect(await scopeStartOf(workspace.path, repo, start)).not.toBe(wgit(workspace.path, "rev-parse", "FETCH_HEAD"));
  });

  it("keeps the start when nothing was merged, and for a value that is not a commit id", async () => {
    const { repo, dir } = repository("scope-keep-");
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    const start = wgit(workspace.path, "rev-parse", "HEAD");
    writeFileSync(join(workspace.path, "card.md"), "x\n");
    wgit(workspace.path, "add", "-A");
    wgit(workspace.path, "commit", "-q", "-m", "card");
    expect(await scopeStartOf(workspace.path, repo, start)).toBe(start);
    // The default branch moved, but the card did not merge it: its base is still the start.
    writeFileSync(join(repo, "theirs.ts"), "x\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "main moves");
    expect(await scopeStartOf(workspace.path, repo, start)).toBe(start);
    expect(await scopeStartOf(workspace.path, repo, "HEAD~1")).toBe("HEAD~1");
  });
});

describe("a throwaway copy of a repository's tracked files, for a model to read", () => {
  it("has the tracked files and history of the current branch, and nothing the checkout holds untracked, ignored or in its config", async () => {
    const { repo, root } = repository("readcopy-");
    writeFileSync(join(repo, ".gitignore"), ".env\n");
    git(repo, "add", ".gitignore");
    git(repo, "commit", "-q", "-m", "ignore");
    git(repo, "remote", "add", "origin", "https://user:token@example.com/o/r.git");
    writeFileSync(join(repo, ".env"), "SECRET=1\n");
    writeFileSync(join(repo, "untracked.txt"), "u\n");
    writeFileSync(join(repo, "a.txt"), "edited, not committed\n");
    const dest = join(root, "copy");
    await readCopy(repo, dest);
    expect(readFileSync(join(dest, "a.txt"), "utf8")).toBe("a\n");
    expect(existsSync(join(dest, ".env"))).toBe(false);
    expect(existsSync(join(dest, "untracked.txt"))).toBe(false);
    expect(git(dest, "remote")).toBe("");
    expect(readFileSync(join(dest, ".git", "config"), "utf8")).not.toContain("token");
    expect(git(dest, "log", "--format=%s")).toBe("ignore\ninit");
  });

  it("follows the branch the repository has checked out", async () => {
    const { repo, root } = repository("readcopy-branch-");
    git(repo, "checkout", "-q", "-b", "feature");
    writeFileSync(join(repo, "b.txt"), "b\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "b");
    const dest = join(root, "copy");
    await readCopy(repo, dest);
    expect(readFileSync(join(dest, "b.txt"), "utf8")).toBe("b\n");
  });

  it("fails with git's message when the path is no repository", async () => {
    const root = realpathSync(mkdtempSync(join(tmpdir(), "readcopy-none-")));
    await expect(readCopy(join(root, "nothing"), join(root, "copy"))).rejects.toThrow(/git clone failed/);
  });
});

describe("a PR's diff from host git", () => {
  /** A remote with main, a PR branch off it that adds a huge generated file, and a main that moved on after the PR branched. */
  function bigPr(prefix: string) {
    const r = withRemote(prefix);
    git(r.repo, "checkout", "-q", "-b", "feat/pr");
    writeFileSync(join(r.repo, "src.ts"), "export const x = 1;\n");
    writeFileSync(join(r.repo, "big.json"), Array.from({ length: 30000 }, (_, i) => `  "line${i}": ${i},`).join("\n") + "\n");
    git(r.repo, "add", "-A");
    git(r.repo, "commit", "-q", "-m", "pr");
    git(r.repo, "push", "-q", "origin", "feat/pr");
    git(r.repo, "checkout", "-q", "main");
    git(r.repo, "branch", "-q", "-D", "feat/pr");
    writeFileSync(join(r.repo, "later.txt"), "later\n");
    git(r.repo, "add", "-A");
    git(r.repo, "commit", "-q", "-m", "main moves on");
    git(r.repo, "push", "-q", "origin", "main");
    // The user's repository never fetched main since: its remote ref is gone, as on a repository nobody pulled.
    git(r.repo, "update-ref", "-d", "refs/remotes/origin/main");
    return r;
  }

  it("fetches the base, diffs from the merge base and keeps every line of a 30,000-line generated file", async () => {
    const { repo, dir } = bigPr("pr-diff-");
    const card = join(dir, "pr-clone");
    await ensurePrClone(repo, "feat/pr", card);
    const diff = await localPrDiff(repo, "main", card);
    expect(diff).toContain("diff --git a/src.ts b/src.ts");
    expect(diff).toContain('+  "line0": 0,');
    expect(diff).toContain('+  "line29999": 29999,');
    expect(diff.length).toBeGreaterThan(200_000);
    // What main gained after the PR branched is not the PR's change.
    expect(diff).not.toContain("later.txt");
    // Nothing of the card moved: its head is still the PR's.
    expect(wgit(card, "rev-parse", "--abbrev-ref", "HEAD")).toBe("feat/pr");
    expect(wgit(card, "for-each-ref", "refs/luna/")).not.toContain("pr-base");
  });

  it("refuses a base ref shaped like an option", async () => {
    const root = bare("pr-diff-");
    await expect(localPrDiff(join(root, "repo"), "--upload-pack=x", join(root, "pr-clone"))).rejects.toThrow(/branch/);
  });
});

describe("the commits a PR gained of its own", () => {
  it("counts none for a merge of the base branch, and one for a commit of the PR's own", async () => {
    const { repo, dir } = withRemote("pr-own-");
    git(repo, "checkout", "-q", "-b", "feat/pr");
    writeFileSync(join(repo, "src.ts"), "export const x = 1;\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "pr");
    git(repo, "push", "-q", "origin", "feat/pr");
    git(repo, "checkout", "-q", "main");
    writeFileSync(join(repo, "later.txt"), "later\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "main moves on");
    git(repo, "push", "-q", "origin", "main");
    const card = join(dir, "pr-clone");
    await ensurePrClone(repo, "feat/pr", card);
    const since = wgit(card, "rev-parse", "HEAD");
    await localPrDiff(repo, "main", card);
    expect(await ownCommitsSince(repo, "main", card, since)).toBe(0);
    wgit(card, "merge", "-q", "--no-ff", "-m", "merge main", git(repo, "rev-parse", "origin/main"));
    expect(await ownCommitsSince(repo, "main", card, since)).toBe(0);
    writeFileSync(join(card, "own.ts"), "export const y = 2;\n");
    wgit(card, "add", "-A");
    wgit(card, "commit", "-q", "-m", "own");
    expect(await ownCommitsSince(repo, "main", card, since)).toBe(1);
  });

  it("is null for a hostile base or commit name, or a commit git does not know", async () => {
    const { repo, dir } = withRemote("pr-own-");
    // The card's workspace must exist, or every call is null at the first guard.
    const workspace = workspaceFor(task, repo, dir);
    await ensureClone(repo, workspace);
    const card = workspace.path;
    expect(isClone(card)).toBe(true);
    expect(await ownCommitsSince(repo, "--upload-pack=x", card, "a".repeat(40))).toBeNull();
    expect(await ownCommitsSince(repo, "main", card, "--output=x")).toBeNull();
    expect(await ownCommitsSince(repo, "main", card, "c".repeat(40))).toBeNull();
    expect(await ownCommitsSince(repo, "main", join(dir, "no-workspace"), "a".repeat(40))).toBeNull();
  });
});
