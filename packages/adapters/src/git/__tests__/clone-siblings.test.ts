// What the machine leaves beside a card's folder, by every name it has ever made, and what removes each.
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";

import { describe, expect, it } from "vitest";

import { ensureClone, removeCardSiblings, removeLeftovers } from "../clone.ts";
import { configureMachineRepos, machineGitDir } from "../machine-repo.ts";
import { helperWorkspace } from "../helper.ts";
import { headCommit, workspaceFor } from "../worktree.ts";
import { gitTemplate, plainRepo } from "./git-template.ts";

const ID = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"];
const git = (cwd: string, ...args: string[]) => execFileSync("git", ["-C", cwd, ...ID, ...args], { encoding: "utf8" }).trim();
const task = { id: "11111111-2222-3333-4444-555555555555", title: "Fix it" } as never;
const SHA = "0123456789abcdef";

const template = gitTemplate(plainRepo);

async function card(prefix: string) {
  const root = template.copy(prefix);
  const repo = join(root, "repo");
  configureMachineRepos(join(root, "state-repos"));
  const dir = join(root, "cards");
  const workspace = workspaceFor(task, repo, dir);
  await ensureClone(repo, workspace);
  return { dir, workspace };
}

/** Each shape the machine has made beside a card: a Verify clone, a merge round's and a fix round's (the run id with its label, no dashes), a base clone, the older base clone named inside a Verify clone's name, a second Verify clone for the steady checks, a helper's clone, a scratch folder. */
const shapes = (path: string) => [
  `${path}.verify-9150cd28`,
  `${path}.verify-9150cd28mergeci`,
  `${path}.verify-9150cd28fixreview1`,
  `${path}.base-${SHA}`,
  `${path}.verify-9150cd28.base-${SHA}`,
  `${path}.verify-9150cd28steady`,
  `${path}.helper-2-1`,
  `${path}.scratch`,
];

describe("what the machine leaves beside a card's folder", () => {
  it("is all removed with its repositories when the card ends, and another card's, whose name starts with this one's, is left alone", async () => {
    const { workspace } = await card("siblings-");
    const mine = shapes(workspace.path);
    const theirs = shapes(`${workspace.path}-other`);
    for (const path of [...mine, ...theirs]) {
      mkdirSync(path, { recursive: true });
      writeFileSync(join(path, "f"), "x");
      mkdirSync(machineGitDir(path), { recursive: true });
    }
    await removeCardSiblings(workspace.path);
    for (const path of mine) {
      expect(existsSync(path), path).toBe(false);
      expect(existsSync(machineGitDir(path)), `${path} repository`).toBe(false);
    }
    for (const path of theirs) expect(existsSync(path), path).toBe(true);
    expect(existsSync(workspace.path)).toBe(true);
  });

  it("clears at boot a base clone an older version named inside a Verify clone's name (nothing else would remove it), and keeps the current base clone", async () => {
    const { dir, workspace } = await card("legacy-base-");
    const legacy = `${workspace.path}.verify-9150cd28.base-${SHA}`;
    const current = `${workspace.path}.base-${SHA}`;
    for (const path of [legacy, current]) {
      mkdirSync(path, { recursive: true });
      mkdirSync(machineGitDir(path), { recursive: true });
    }
    const removed = await removeLeftovers(dir);
    expect(removed).toEqual([legacy]);
    expect(existsSync(machineGitDir(legacy))).toBe(false);
    expect(existsSync(current)).toBe(true);
  });

  it("leaves a workspace a restart cut off where the card's sibling cleanup removes it", async () => {
    const { workspace } = await card("restart-cut-");
    const tip = await headCommit(workspace.path);
    const made = await helperWorkspace.make(workspace.path, tip, "11111111-2222-3333-4444-555555555555", 1, 1);
    await removeCardSiblings(workspace.path);
    expect(existsSync(made.path)).toBe(false);
    expect(existsSync(machineGitDir(made.path))).toBe(false);
  });
});
