// Where Build's scope is measured from once the base was merged into the branch (DISC-53): the merge round records the base's tip, and measured
// from there every file the card ever added, the tests commit's scenario tests among them, read as "changed after the tests commit".
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { describe, expect, it } from "vitest";

import { ensureClone, hostBaselineWorkspace, hostFreshWorkspace, removeCardSiblings } from "../clone.ts";
import { configureMachineRepos, machineGitDir } from "../machine-repo.ts";
import { exec } from "@adapters/process/exec.ts";
import { probeBaseConflict, reformattedSince, scopeStartOf } from "../worktree.ts";
import { BASE_REF } from "@hardness/domain/shared";

const ID = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"];
const git = (cwd: string, ...args: string[]) => execFileSync("git", ["-C", cwd, ...ID, ...args], { encoding: "utf8" }).trim();
const wgit = (path: string, ...args: string[]) => execFileSync("git", ["--git-dir=" + machineGitDir(path), "--work-tree=" + path, "-C", path, ...ID, ...args], { encoding: "utf8" }).trim();

async function card() {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "scope-start-")));
  configureMachineRepos(join(root, "machine-repos"));
  const remote = join(root, "remote.git");
  const repo = join(root, "repo");
  execFileSync("git", ["init", "-q", "--bare", "-b", "main", remote]);
  mkdirSync(repo);
  git(repo, "init", "-q", "-b", "main");
  writeFileSync(join(repo, "a.txt"), "a\n");
  git(repo, "add", "-A");
  git(repo, "commit", "-q", "-m", "init");
  git(repo, "remote", "add", "origin", remote);
  git(repo, "push", "-q", "origin", "main");
  const workspace = { path: join(root, "cards", "card"), branch: "card" };
  await ensureClone(repo, workspace);
  writeFileSync(join(workspace.path, "scenario.test.ts"), "test('S1', () => {})\n");
  wgit(workspace.path, "add", "-A");
  wgit(workspace.path, "commit", "-q", "-m", "test: scenarios");
  const start = wgit(workspace.path, "rev-parse", "HEAD");
  writeFileSync(join(workspace.path, "impl.ts"), "export const x = 1\n");
  wgit(workspace.path, "add", "-A");
  wgit(workspace.path, "commit", "-q", "-m", "feat: impl");
  return { root, repo, remote, workspace, start };
}

describe("where Build's scope starts once the base was merged into the branch", () => {
  it("measures the card's own change since its start, never what the base brought or what the card added before it (DISC-53)", async () => {
    const c = await card();
    // The default branch moves; the merge round merges it into the branch and records its tip as the card's base.
    writeFileSync(join(c.repo, "develop-only.txt"), "base\n");
    git(c.repo, "add", "-A");
    git(c.repo, "commit", "-q", "-m", "main moves");
    git(c.repo, "push", "-q", "origin", "main");
    wgit(c.workspace.path, "fetch", "-q", "origin", "+refs/heads/main:refs/remotes/origin/main");
    const tip = wgit(c.workspace.path, "rev-parse", "refs/remotes/origin/main");
    wgit(c.workspace.path, "merge", "-q", "--no-ff", "-m", "Merge main into card", tip);
    wgit(c.workspace.path, "update-ref", BASE_REF, tip);
    const from = await scopeStartOf(c.workspace.path, c.repo, c.start);
    expect(wgit(c.workspace.path, "diff", "--name-only", from, "HEAD").split("\n").filter(Boolean)).toEqual(["impl.ts"]);
  });

  it("still starts at the recorded base after a rebase, where the card's start is no longer in the branch's history", async () => {
    const c = await card();
    writeFileSync(join(c.repo, "develop-only.txt"), "base\n");
    git(c.repo, "add", "-A");
    git(c.repo, "commit", "-q", "-m", "main moves");
    git(c.repo, "push", "-q", "origin", "main");
    wgit(c.workspace.path, "fetch", "-q", "origin", "+refs/heads/main:refs/remotes/origin/main");
    const tip = wgit(c.workspace.path, "rev-parse", "refs/remotes/origin/main");
    wgit(c.workspace.path, "rebase", "-q", tip);
    wgit(c.workspace.path, "update-ref", BASE_REF, tip);
    expect(await scopeStartOf(c.workspace.path, c.repo, c.start)).toBe(tip);
  });
});

describe("the merged start is written where scopeStartOf reads it", () => {
  it("is in the card's repository only when read there: a base clone made from the card needs it, and Verify's own clone does not give it (a base never asked)", async () => {
    const c = await card();
    writeFileSync(join(c.repo, "develop-only.txt"), "base\n");
    git(c.repo, "add", "-A");
    git(c.repo, "commit", "-q", "-m", "main moves");
    git(c.repo, "push", "-q", "origin", "main");
    wgit(c.workspace.path, "fetch", "-q", "origin", "+refs/heads/main:refs/remotes/origin/main");
    const tip = wgit(c.workspace.path, "rev-parse", "refs/remotes/origin/main");
    wgit(c.workspace.path, "merge", "-q", "--no-ff", "-m", "Merge main into card", tip);
    wgit(c.workspace.path, "update-ref", BASE_REF, tip);
    const verify = await hostFreshWorkspace.make(c.workspace.path, c.workspace.branch, "run1");
    const inVerify = await scopeStartOf(verify.path, c.repo, c.start);
    await expect(hostBaselineWorkspace.clone(c.workspace.path, c.workspace.branch, "r", inVerify)).rejects.toThrow(/is not in/);
    const inCard = await scopeStartOf(c.workspace.path, c.repo, c.start);
    await expect(hostBaselineWorkspace.clone(c.workspace.path, c.workspace.branch, "r", inCard)).resolves.toHaveProperty("path");
    await removeCardSiblings(c.workspace.path);
  });
});

describe("a merge at the end of Build, before Verify", () => {
  const moveMain = (c: Awaited<ReturnType<typeof card>>, file: string, text: string) => {
    writeFileSync(join(c.repo, file), text);
    git(c.repo, "add", "-A");
    git(c.repo, "commit", "-q", "-m", "main moves");
    git(c.repo, "push", "-q", "origin", "main");
  };
  const probe = (c: Awaited<ReturnType<typeof card>>) => probeBaseConflict(exec, c.workspace.path, c.repo, async () => "main");

  it("finds no conflict when the base moved in other files, and none when the branch already holds the base", async () => {
    const c = await card();
    expect(await probe(c)).toMatchObject({ name: "main", conflicts: false });
    moveMain(c, "elsewhere.txt", "x\n");
    const moved = await probe(c);
    expect(moved).toMatchObject({ name: "main", conflicts: false });
    wgit(c.workspace.path, "merge", "-q", "--no-ff", "-m", "merge", moved!.tip);
    expect(await probe(c)).toMatchObject({ tip: moved!.tip, conflicts: false });
  });

  it("finds a conflict with the base's tip without touching the card's folder or branch", async () => {
    const c = await card();
    writeFileSync(join(c.workspace.path, "a.txt"), "the card's line\n");
    wgit(c.workspace.path, "commit", "-q", "-am", "feat: a");
    const head = wgit(c.workspace.path, "rev-parse", "HEAD");
    moveMain(c, "a.txt", "the base's line\n");
    const found = await probe(c);
    expect(found).toMatchObject({ name: "main", conflicts: true });
    expect(wgit(c.workspace.path, "rev-parse", "HEAD")).toBe(head);
    expect(wgit(c.workspace.path, "status", "--porcelain")).toBe("");
  });

  it("measures the scope from the merge made at the end of Build: the card's later work is its own, the base's files and the resolution of the conflict are not a second change", async () => {
    const c = await card();
    writeFileSync(join(c.workspace.path, "a.txt"), "the card's line\n");
    wgit(c.workspace.path, "commit", "-q", "-am", "feat: a");
    moveMain(c, "a.txt", "the base's line\n");
    moveMain(c, "develop-only.txt", "base\n");
    const found = (await probe(c))!;
    // The merge round's result: one merge commit with the conflict resolved, and the base recorded; then Build runs again and adds a file.
    try {
      wgit(c.workspace.path, "merge", "--no-ff", "--no-commit", found.tip);
    } catch {
      // the conflict is what the round resolves
    }
    writeFileSync(join(c.workspace.path, "a.txt"), "the card's line, with the base's\n");
    wgit(c.workspace.path, "add", "-A");
    wgit(c.workspace.path, "commit", "-q", "-m", `Merge main into card`);
    wgit(c.workspace.path, "update-ref", BASE_REF, found.tip);
    writeFileSync(join(c.workspace.path, "later.ts"), "export const y = 2\n");
    wgit(c.workspace.path, "add", "-A");
    wgit(c.workspace.path, "commit", "-q", "-m", "feat: later");
    const from = await scopeStartOf(c.workspace.path, c.repo, c.start);
    const names = wgit(c.workspace.path, "diff", "--name-only", from, "HEAD").split("\n").filter(Boolean);
    expect(names).toEqual(["a.txt", "impl.ts", "later.ts"]);
    expect(names).not.toContain("develop-only.txt");
    expect(names).not.toContain("scenario.test.ts");
  });
});

describe("the tests commit's files the formatter alone changed since", () => {
  it("names a locked test only reflowed, never one whose words changed (DISC-53: Verify asked for a reflow back)", async () => {
    const c = await card();
    writeFileSync(join(c.workspace.path, "other.test.ts"), "test('S2', () => { expect(1).toBe(1) })\n");
    wgit(c.workspace.path, "add", "-A");
    wgit(c.workspace.path, "commit", "-q", "-m", "test: more scenarios");
    const tests = wgit(c.workspace.path, "rev-parse", "HEAD");
    // The formatter reflows one; the other's assertion changes.
    writeFileSync(join(c.workspace.path, "scenario.test.ts"), "test('S1', () => {})\n");
    writeFileSync(join(c.workspace.path, "other.test.ts"), "test('S2', () => {\n  expect(1).toBe(1)\n})\n");
    wgit(c.workspace.path, "add", "-A");
    wgit(c.workspace.path, "commit", "-q", "-m", "style: format");
    expect(await reformattedSince(c.workspace.path, tests)).toEqual(["other.test.ts"]);
    writeFileSync(join(c.workspace.path, "other.test.ts"), "test('S2', () => {\n  expect(1).toBe(2)\n})\n");
    wgit(c.workspace.path, "add", "-A");
    wgit(c.workspace.path, "commit", "-q", "-m", "weaken");
    expect(await reformattedSince(c.workspace.path, tests)).toEqual([]);
  });
});

describe("Verify's fresh clone on a resumed run", () => {
  it("is reused as it is when asked, with the work in it, and made anew otherwise (DISC-53: a reattached review's /work was wiped)", async () => {
    const c = await card();
    const first = await hostFreshWorkspace.make(c.workspace.path, "card", "run-9");
    writeFileSync(join(first.path, "in-progress.txt"), "the review's work\n");
    const again = await hostFreshWorkspace.make(c.workspace.path, "card", "run-9", { reuse: true });
    expect(again.path).toBe(first.path);
    expect(existsSync(join(again.path, "in-progress.txt"))).toBe(true);
    await hostFreshWorkspace.make(c.workspace.path, "card", "run-9");
    expect(existsSync(join(first.path, "in-progress.txt"))).toBe(false);
  });
});

describe("the base clone a failing check is asked again in", () => {
  it("is one per base commit, reused by later rounds with its install kept and the tree as committed, and not removed when a round ends (DISC-53: each round cloned and installed develop again)", async () => {
    const c = await card();
    const sha = c.start;
    const first = await hostBaselineWorkspace.clone(c.workspace.path, "card", "run-1", sha);
    // A round leaves an install (ignored), an edit to a tracked file and a stray file behind.
    mkdirSync(join(first.path, "node_modules", "pkg"), { recursive: true });
    writeFileSync(join(first.path, "node_modules", "pkg", "index.js"), "installed\n");
    // Ignored as a repository's own .gitignore would ignore it.
    mkdirSync(join(machineGitDir(first.path), "info"), { recursive: true });
    writeFileSync(join(machineGitDir(first.path), "info", "exclude"), "node_modules\n");
    writeFileSync(join(first.path, "scenario.test.ts"), "edited by a run\n");
    writeFileSync(join(first.path, "stray.txt"), "left by a run\n");
    await hostBaselineWorkspace.remove(first.path);
    expect(existsSync(first.path)).toBe(true);
    const again = await hostBaselineWorkspace.clone(c.workspace.path, "card", "run-2", sha);
    expect(again.path).toBe(first.path);
    expect(existsSync(join(again.path, "node_modules", "pkg", "index.js"))).toBe(true);
    expect(readFileSync(join(again.path, "scenario.test.ts"), "utf8")).toBe("test('S1', () => {})\n");
    expect(existsSync(join(again.path, "stray.txt"))).toBe(false);
  });
});

describe("what the card leaves beside its folder", () => {
  it("goes with the card: its base clones and its Verify clones, never another card's (DISC-53: base clones are kept across rounds now)", async () => {
    const c = await card();
    const base = await hostBaselineWorkspace.clone(c.workspace.path, "card", "run-1", c.start);
    const verify = await hostFreshWorkspace.make(c.workspace.path, "card", "run-1");
    const other = `${c.workspace.path}-other.base-123456789abc`;
    mkdirSync(other, { recursive: true });
    await removeCardSiblings(c.workspace.path);
    expect(existsSync(base.path)).toBe(false);
    expect(existsSync(machineGitDir(base.path))).toBe(false);
    expect(existsSync(verify.path)).toBe(false);
    expect(existsSync(other)).toBe(true);
    expect(existsSync(c.workspace.path)).toBe(true);
  });
});
