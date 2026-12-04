import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, afterEach, describe, expect, it } from "vitest";

import { gitPort } from "@hardness/testing/adapters/git";
import { releaseWorktree, setCardCacheRemover } from "../worktree-release.ts";

const root = mkdtempSync(join(tmpdir(), "release-"));
afterAll(() => rmSync(root, { recursive: true, force: true }));
afterEach(() => setCardCacheRemover(async () => {}));

/** A real repository with one commit and a linked worktree of it: what `releaseWorktree` removes. */
function repoWithWorktree(name: string): { repo: string; card: string } {
  const repo = join(root, name);
  const card = join(root, `${name}-wt`, "story-1");
  const git = (...args: string[]) => execFileSync("git", ["-C", repo, "-c", "user.name=t", "-c", "user.email=t@x.dev", "-c", "commit.gpgsign=false", ...args], { stdio: "ignore" });
  mkdirSync(repo, { recursive: true });
  git("init", "-q", "-b", "main");
  git("commit", "-q", "--allow-empty", "-m", "first");
  git("worktree", "add", "-q", "-b", "card", card);
  return { repo, card };
}

describe("releaseWorktree and the card's Verify cache volumes", () => {
  it("removes them, by the card's path, once the workspace itself is removed", async () => {
    const { repo, card } = repoWithWorktree("a");
    const removed: string[] = [];
    setCardCacheRemover(async (path) => void removed.push(path));
    expect(await releaseWorktree(gitPort, repo, card)).toEqual({ kind: "removed" });
    expect(removed).toEqual([card]);
  });

  it("keeps them while the workspace is kept: the repository's own checkout is never removed, nor its volumes", async () => {
    const { repo } = repoWithWorktree("b");
    const removed: string[] = [];
    setCardCacheRemover(async (path) => void removed.push(path));
    expect(await releaseWorktree(gitPort, repo, repo)).toMatchObject({ kind: "kept" });
    expect(removed).toEqual([]);
  });

  it("still removes the workspace when the volumes cannot be removed", async () => {
    const { repo, card } = repoWithWorktree("c");
    setCardCacheRemover(async () => {
      throw new Error("daemon down");
    });
    expect(await releaseWorktree(gitPort, repo, card)).toEqual({ kind: "removed" });
  });
});
