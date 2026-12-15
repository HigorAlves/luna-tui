import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { afterEach, describe, expect, it } from "vitest";

import { processPort } from "@hardness/testing/adapters/process";
import { RepoMap, originSlug } from "../repo-map.ts";

const dirs: string[] = [];
afterEach(() => {
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

function reposDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "repos-"));
  dirs.push(dir);
  return dir;
}

function gitRepo(parent: string, name: string, origin: string | null): string {
  const dir = join(parent, name);
  mkdirSync(dir);
  execFileSync("git", ["-C", dir, "init", "-q"]);
  if (origin) execFileSync("git", ["-C", dir, "remote", "add", "origin", origin]);
  return dir;
}

describe("originSlug", () => {
  it("reads owner/name from ssh and https GitHub remotes, with or without .git", () => {
    expect(originSlug("git@github.com:Owner/Name.git")).toBe("Owner/Name");
    expect(originSlug("https://github.com/owner/name")).toBe("owner/name");
    expect(originSlug("https://github.com/owner/name.git\n")).toBe("owner/name");
    expect(originSlug("ssh://git@github.com/owner/name.git")).toBe("owner/name");
    expect(originSlug("https://gitlab.com/owner/name.git")).toBeNull();
    expect(originSlug("")).toBeNull();
  });

  it.each(["https://evil.example/github.com/owner/name.git", "https://notgithub.com/owner/name.git", "https://github.com.evil.example/owner/name.git", "git@evil.example:github.com/owner/name.git", "https://github.com/owner/.."])("names no repository for %s, whose host is not github.com", (url) => {
    expect(originSlug(url)).toBeNull();
  });
});

describe("RepoMap.resolve", () => {
  it("answers from the explicit map first", async () => {
    const map = new RepoMap({ exec: processPort.exec, map: { "o/a": "/explicit/a" }, reposDir: reposDir() });
    expect(await map.resolve("o/a")).toBe("/explicit/a");
  });

  it("finds a checkout under the repos dir by its origin, case-insensitively, and remembers it", async () => {
    const root = reposDir();
    gitRepo(root, "other", "git@github.com:o/other.git");
    const a = gitRepo(root, "a-checkout", "https://github.com/O/A.git");
    gitRepo(root, "no-origin", null);
    mkdirSync(join(root, "not-a-repo"));
    const map = new RepoMap({ exec: processPort.exec, map: {}, reposDir: root });
    expect(await map.resolve("o/a")).toBe(a);
    rmSync(a, { recursive: true, force: true });
    expect(await map.resolve("o/a")).toBe(a);
  });

  it("is null for a repo nothing matches, and for a repos dir that does not exist", async () => {
    expect(await new RepoMap({ exec: processPort.exec, map: {}, reposDir: reposDir() }).resolve("o/none")).toBeNull();
    expect(await new RepoMap({ exec: processPort.exec, map: {}, reposDir: "/nowhere/at/all" }).resolve("o/none")).toBeNull();
  });
});

describe("RepoMap.checkouts", () => {
  it("lists the map, the remembered links and the GitHub checkouts the scan finds, once each", async () => {
    const root = reposDir();
    mkdirSync(join(root, "projects"));
    const a = gitRepo(join(root, "projects"), "a", "https://github.com/o/a.git");
    gitRepo(root, "no-origin", null);
    const linked = gitRepo(reposDir(), "linked", null);
    const map = new RepoMap({ exec: processPort.exec, map: { "o/x": "/explicit/x", "o/a": a }, reposDir: root });
    map.remember("o/linked", linked);
    expect((await map.checkouts()).sort()).toEqual(["/explicit/x", a, linked].sort());
    expect(await map.remembered()).toEqual([linked]);
  });
});

describe("RepoMap three levels down", () => {
  it("finds a checkout three folders down (a/b/repo) and none four folders down (a/b/c/repo)", async () => {
    const root = reposDir();
    mkdirSync(join(root, "a", "b", "c"), { recursive: true });
    const repo = gitRepo(join(root, "a", "b"), "repo", "https://github.com/owner/repo.git");
    gitRepo(join(root, "a", "b", "c"), "deep", "https://github.com/owner/deep.git");
    const map = new RepoMap({ exec: processPort.exec, map: {}, reposDir: root });
    expect(await map.resolve("owner/repo")).toBe(repo);
    expect(await map.resolve("owner/deep")).toBeNull();
  });

  it("skips hidden folders and the SKIP set on the way down", async () => {
    const root = reposDir();
    mkdirSync(join(root, ".hidden", "b"), { recursive: true });
    mkdirSync(join(root, "node_modules", "b"), { recursive: true });
    gitRepo(join(root, ".hidden", "b"), "h", "https://github.com/owner/h.git");
    gitRepo(join(root, "node_modules", "b"), "n", "https://github.com/owner/n.git");
    const map = new RepoMap({ exec: processPort.exec, map: {}, reposDir: root });
    expect(await map.resolve("owner/h")).toBeNull();
    expect(await map.resolve("owner/n")).toBeNull();
  });
});

describe("RepoMap two levels down", () => {
  it("does not take a linked worktree of a checkout for the checkout", async () => {
    const root = reposDir();
    mkdirSync(join(root, "work"));
    const real = gitRepo(join(root, "work"), "app", "https://github.com/o/app.git");
    execFileSync("git", ["-C", real, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "init"]);
    // Sorts after `work`, so a scan that took the last match would pick it.
    mkdirSync(join(root, "worktrees"));
    execFileSync("git", ["-C", real, "worktree", "add", "-q", "-b", "wt", join(root, "worktrees", "graph")]);
    const map = new RepoMap({ exec: processPort.exec, map: {}, reposDir: root });
    expect(await map.resolve("o/app")).toBe(real);
    expect(await map.checkouts()).toEqual([real]);
  });

  it("finds a checkout in a folder of checkouts (projects/orc) but does not descend into a checkout", async () => {
    const root = reposDir();
    mkdirSync(join(root, "projects"));
    const orc = gitRepo(join(root, "projects"), "orc", "https://github.com/o/orc.git");
    mkdirSync(join(orc, "vendored"));
    gitRepo(join(orc, "vendored"), "inner", "https://github.com/o/inner.git");
    const map = new RepoMap({ exec: processPort.exec, map: {}, reposDir: root });
    expect(await map.resolve("o/orc")).toBe(orc);
    expect(await map.resolve("o/inner")).toBeNull();
  });
});

describe("RepoMap links that outlive a restart", () => {
  it("writes what it was told to remember and reads it back in a new instance", async () => {
    const root = reposDir();
    const checkout = gitRepo(root, "workbench", "https://github.com/o/Foundry");
    const file = join(root, "links.json");
    const first = new RepoMap({ exec: processPort.exec, map: {}, reposDir: join(root, "nowhere"), file });
    expect(await first.resolve("o/workbench")).toBeNull();
    first.remember("o/workbench", checkout);
    await first.saved();
    const second = new RepoMap({ exec: processPort.exec, map: {}, reposDir: join(root, "nowhere"), file });
    expect(await second.resolve("O/Workbench")).toBe(checkout);
  });

  it("lists the checkouts it remembers, for the graph watch", async () => {
    const root = reposDir();
    const checkout = join(root, "workbench");
    mkdirSync(checkout);
    const file = join(root, "links.json");
    const first = new RepoMap({ exec: processPort.exec, map: {}, reposDir: join(root, "nowhere"), file });
    first.remember("o/workbench", checkout);
    await first.saved();
    expect(await new RepoMap({ exec: processPort.exec, map: {}, reposDir: join(root, "nowhere"), file }).remembered()).toEqual([checkout]);
  });

  it("drops a saved link whose folder is gone, and survives a damaged file", async () => {
    const root = reposDir();
    const file = join(root, "links.json");
    writeFileSync(file, JSON.stringify({ "o/gone": join(root, "deleted") }));
    expect(await new RepoMap({ exec: processPort.exec, map: {}, reposDir: root, file }).resolve("o/gone")).toBeNull();
    writeFileSync(file, "{ not json");
    expect(await new RepoMap({ exec: processPort.exec, map: {}, reposDir: root, file }).resolve("o/gone")).toBeNull();
  });
});
