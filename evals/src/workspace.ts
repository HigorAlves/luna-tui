// The repository an eval case runs on, built the way the machine builds a card's workspace:
//   1. the fixture repo: the fixture copied without `.golden/`, a seed commit (the repo.json `seed` patches applied) and the repo.json commits,
//      made by the host in a folder no container ever sees, with a fixed identity and fixed dates so every sha is the same on every run;
//   2. the machine's own git directory M for the work folder (`ensureClone`, under the runner's repos folder), and the work folder checked out from it;
//   3. the agent's scratch repository in the work folder's `.git` (`refreshScratch`): from then on that `.git` is the agent's, and the host never
//      runs git in it. What the run commits comes back only as bundles (repo-facts.ts).
// A checkout run (setup) is the machine's read-only checkout instead: a clone of the fixture repo, mounted read-only, read back from the fixture repo.
import { cpSync, existsSync, mkdirSync, readFileSync, rmSync } from "node:fs";
import { join, resolve } from "node:path";

import { configureMachineRepos, ensureClone, machineGitDir, readCopy, refreshScratch } from "@hardness/adapters/git";
import { exec } from "@hardness/adapters/process";
import type { PackId } from "@hardness/contracts";
import { HOST_GIT } from "@hardness/domain/shared";

import { type RepoSpec, resolveFileRef } from "./repo-spec.ts";

/** Who the host-made commits are by, and who a writable run commits as. */
export const EVAL_IDENTITY = { name: "evals", email: "evals@example.invalid" } as const;
/** Every host-made commit carries this date, so the same case gives the same shas. */
export const FIXED_DATE = "2026-01-01T00:00:00Z";

/** What a fixture copy never carries. */
const HIDDEN = /[\\/](\.golden|node_modules|\.git)([\\/]|$)/;

/** The packs the machine runs as a read-only checkout of the repository (no card workspace, no branch of their own). */
export const CHECKOUT_PACKS: ReadonlySet<PackId> = new Set<PackId>(["setup"]);

export interface CaseWorkspace {
  mode: "workspace" | "checkout";
  /** The host-made repository: never mounted, the source of every named commit. */
  fixtureRepo: string;
  /** What the container sees at /work. */
  work: string;
  branch: string;
  /** `seed`, `start` and each repo.json commit, by sha. */
  commits: Record<string, string>;
}

/** Where the machine repositories (each work folder's M) live for this process: set once, before any workspace is made. */
export function useMachineRepos(dir: string): void {
  mkdirSync(dir, { recursive: true });
  configureMachineRepos(dir);
}

/** The git directory the host reads a case's commits through: M for a workspace, the fixture repo's own for a checkout run. Never the work folder's `.git`. */
export function hostGitDir(ws: CaseWorkspace): string {
  return ws.mode === "workspace" ? machineGitDir(ws.work) : join(ws.fixtureRepo, ".git");
}

/** An environment with no git variable of the caller's, plus `extra`. */
export function cleanEnv(extra: Record<string, string> = {}): NodeJS.ProcessEnv {
  const env: NodeJS.ProcessEnv = {};
  for (const [key, value] of Object.entries(process.env)) if (!key.startsWith("GIT_")) env[key] = value;
  return { ...env, ...extra };
}

async function git(dir: string, args: string[], env: Record<string, string> = {}): Promise<string> {
  // The folder is the host's own, just made: git may run in it.
  const out = await exec("git", [...HOST_GIT, "-C", dir, ...args], { env: cleanEnv({ GIT_CONFIG_NOSYSTEM: "1", GIT_CONFIG_GLOBAL: "/dev/null", ...env }) });
  if (out.code !== 0) throw new Error(`git ${args[0]} in the fixture repo failed: ${(out.stderr || out.stdout).trim().slice(0, 500)}`);
  return out.stdout.trim();
}

const DATED = { GIT_AUTHOR_DATE: FIXED_DATE, GIT_COMMITTER_DATE: FIXED_DATE, GIT_AUTHOR_NAME: EVAL_IDENTITY.name, GIT_AUTHOR_EMAIL: EVAL_IDENTITY.email, GIT_COMMITTER_NAME: EVAL_IDENTITY.name, GIT_COMMITTER_EMAIL: EVAL_IDENTITY.email };

/**
 * Builds the fixture repo in `dest` (a new folder): the fixture without `.golden/`, on `branch`, the seed commit, then each repo.json commit.
 * Answers every commit by name: `seed`, each repo.json name, and `start` (the last one).
 */
export async function buildFixtureRepo(options: { fixtureDir: string; spec: RepoSpec | undefined; branch: string; caseDir: string; dest: string }): Promise<Record<string, string>> {
  const { fixtureDir, dest } = options;
  if (existsSync(dest)) throw new Error(`refusing to build the fixture repo over ${dest}`);
  mkdirSync(dest, { recursive: true });
  cpSync(fixtureDir, dest, { recursive: true, filter: (src) => !HIDDEN.test(src.slice(fixtureDir.length)) });
  if (existsSync(join(dest, ".golden"))) throw new Error(`refusing to run: ${dest}/.golden survived the copy`);
  const where = { caseDir: options.caseDir, fixtureDir };
  await git(dest, ["init", "-q", "-b", options.branch]);
  // Copied into M by `ensureClone` (it keeps `user.*`): the worktree snapshot is committed as this identity.
  await git(dest, ["config", "user.name", EVAL_IDENTITY.name]);
  await git(dest, ["config", "user.email", EVAL_IDENTITY.email]);
  await git(dest, ["config", "commit.gpgsign", "false"]);
  for (const patch of options.spec?.seed ?? []) await git(dest, ["apply", "--whitespace=nowarn", resolveFileRef(`golden:${patch}`, where)]);
  await git(dest, ["add", "-A"]);
  await git(dest, ["commit", "-q", "--allow-empty", "-m", `seed: ${options.fixtureDir.split(/[\\/]/).pop()}`], DATED);
  const commits: Record<string, string> = { seed: await git(dest, ["rev-parse", "HEAD"]) };
  for (const commit of options.spec?.commits ?? []) {
    if (commit.patch) await git(dest, ["apply", "--whitespace=nowarn", resolveFileRef(commit.patch, where)]);
    for (const [path, ref] of Object.entries(commit.files ?? {})) {
      const target = resolve(dest, path);
      if (!target.startsWith(`${resolve(dest)}/`) || path.split(/[\\/]/).includes(".git")) throw new Error(`${commit.name}: ${path} is not a path in the repository`);
      mkdirSync(join(target, ".."), { recursive: true });
      cpSync(resolveFileRef(ref, where), target);
    }
    for (const path of commit.remove ?? []) {
      const target = resolve(dest, path);
      if (!target.startsWith(`${resolve(dest)}/`)) throw new Error(`${commit.name}: ${path} is not a path in the repository`);
      rmSync(target, { recursive: true, force: true });
    }
    await git(dest, ["add", "-A"]);
    await git(dest, ["commit", "-q", "--allow-empty", "-m", commit.message], DATED);
    commits[commit.name] = await git(dest, ["rev-parse", "HEAD"]);
  }
  commits.start = await git(dest, ["rev-parse", "HEAD"]);
  return commits;
}

/**
 * The case's repository for one run under `runDir`: the fixture repo at `runDir/fixture`, and `runDir/work` for /work. A workspace gets M and its
 * scratch `.git` (call `useMachineRepos` first); a checkout run gets a clone of the fixture repo, mounted read-only.
 */
export async function prepareWorkspace(options: { root: string; repoPath: string; branch: string; spec: RepoSpec | undefined; caseDir: string; runDir: string; mode: CaseWorkspace["mode"] }): Promise<CaseWorkspace> {
  const fixtureDir = join(options.root, options.repoPath);
  if (!existsSync(fixtureDir)) throw new Error(`fixture ${options.repoPath} not found under ${options.root}`);
  const branch = options.branch || "main";
  const fixtureRepo = join(options.runDir, "fixture");
  const work = join(options.runDir, "work");
  const commits = await buildFixtureRepo({ fixtureDir, spec: options.spec, branch, caseDir: options.caseDir, dest: fixtureRepo });
  if (options.mode === "checkout") {
    await readCopy(fixtureRepo, work);
  } else {
    await ensureClone(fixtureRepo, { path: work, branch });
    await refreshScratch(work, branch);
  }
  return { mode: options.mode, fixtureRepo, work, branch, commits };
}

/** The test command a fixture names in `.golden/tickets.json` (`test`), or null. */
export function fixtureTestCommand(fixtureDir: string): string[] | null {
  const file = join(fixtureDir, ".golden", "tickets.json");
  if (!existsSync(file)) return null;
  const test = (JSON.parse(readFileSync(file, "utf8")) as { test?: unknown }).test;
  return Array.isArray(test) && test.length > 0 && test.every((t) => typeof t === "string") ? (test as string[]) : null;
}
