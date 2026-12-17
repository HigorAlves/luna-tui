// A card is cut from the remote's tip while the person's checkout is behind it (DISC-987): a card that had done nothing showed
// a teammate's three merged PRs as its own changes.
import { execFileSync } from "node:child_process";
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";

import { describe, expect, it } from "vitest";

import { exec } from "@adapters/process/exec.ts";
import { ensureClone } from "../clone.ts";
import { taskDiff } from "../diff.ts";
import { configureMachineRepos, machineGitDir } from "../machine-repo.ts";
import { gitTemplate } from "./git-template.ts";

const ID = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"];
const git = (cwd: string, ...args: string[]) => execFileSync("git", ["-C", cwd, ...ID, ...args], { encoding: "utf8" }).trim();
const wgit = (path: string, ...args: string[]) => execFileSync("git", ["--git-dir=" + machineGitDir(path), "--work-tree=" + path, "-C", path, ...ID, ...args], { encoding: "utf8" }).trim();
const commit = (run: typeof git, cwd: string, file: string) => {
  writeFileSync(join(cwd, file), `${file}\n`);
  run(cwd, "add", "-A");
  run(cwd, "commit", "-q", "-m", file);
};

const template = gitTemplate(
  (root) => {
    const remote = join(root, "remote.git");
    const repo = join(root, "repo");
    execFileSync("git", ["init", "-q", "--bare", "-b", "develop", remote]);
    mkdirSync(repo);
    git(repo, "init", "-q", "-b", "develop");
    commit(git, repo, "first.txt");
    git(repo, "remote", "add", "origin", remote);
    git(repo, "push", "-q", "origin", "develop");
    commit(git, repo, "teammate.txt");
    git(repo, "push", "-q", "origin", "develop");
    git(repo, "remote", "set-head", "origin", "develop");
    git(repo, "reset", "-q", "--hard", "HEAD~1");
  },
  { origin: true },
);

/** A checkout on `develop`, one commit behind its remote, and a new card for it: the card is cut from the remote's tip. */
async function staleCheckout() {
  const root = template.copy("diff-stale-");
  configureMachineRepos(join(root, "machine-repos"));
  const repo = join(root, "repo");
  const tip = git(join(root, "remote.git"), "rev-parse", "develop");
  const card = { path: join(root, "cards", "card"), branch: "card" };
  await ensureClone(repo, card);
  return { repo, card: card.path, tip };
}

describe("taskDiff, when the person's checkout is behind its remote", () => {
  it("shows no change for a card that has made none", async () => {
    const { repo, card, tip } = await staleCheckout();
    expect(await taskDiff(exec, card, repo)).toEqual({ base: tip, head: tip, files: [] });
  });

  it("shows only the card's own change once it has one", async () => {
    const { repo, card, tip } = await staleCheckout();
    commit(wgit, card, "mine.txt");
    const diff = await taskDiff(exec, card, repo);
    expect(diff.base).toBe(tip);
    expect(diff.files).toEqual([{ path: "mine.txt", status: "A", added: 1, removed: 0 }]);
  });
});
