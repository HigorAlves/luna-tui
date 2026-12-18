import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, realpathSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { type StageOutput } from "@hardness/contracts";
import { beforeEach, it } from "vitest";
import { fixedCredentials } from "@hardness/testing/adapters/credentials";
import { machineGitDir } from "@hardness/testing/adapters/git";
import { gitPort } from "@hardness/testing/adapters/git";
import { fsPort } from "@hardness/testing/adapters/fs";
import { processPort } from "@hardness/testing/adapters/process";
import { sandboxPort } from "@hardness/testing/adapters/docker";
import type { TaskRow } from "@hardness/domain/tasks";
import type { SandboxResult, SandboxRun } from "@application/shared/ports/sandbox.ts";
import { type AgentDeps, agentRunners } from "../pack-runner.ts";
import type { StageContext } from "@application/shared/ports.ts";
import { diskGit } from "@hardness/testing/disk-git";
import { PolicyStore } from "@application/projects/policy.ts";
import { ProjectSettings } from "@application/projects/project-settings.ts";

export const agent = (cwd: string, ...args: string[]) => execFileSync("git", ["-C", cwd, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", ...args], { encoding: "utf8" }).trim();

/** git in a repository of the user's, or, for a card's workspace, in the machine's repository for it (the agent's commits arrive there). */
export const git = (cwd: string, ...args: string[]) =>
  execFileSync("git", [...(existsSync(machineGitDir(cwd)) ? ["--git-dir=" + machineGitDir(cwd), "--work-tree=" + cwd] : []), "-C", cwd, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", ...args], {
    encoding: "utf8",
  }).trim();

export const output = (over: Partial<StageOutput> = {}): StageOutput => ({
  schema: 1,
  ok: true,
  outcome: "pass",
  summary: "did it",
  needsInput: null,
  requested: [],
  findings: [],
  artifacts: [],
  slices: { done: 0, total: 0 },
  commit: null,
  usage: { turns: 7, costUsd: 0.5, durationMs: 100, model: "m" },
  error: null,
  rateLimited: false,
  resetsAt: null,
  ...over,
});

export let root: string;
export let repo: string;
export let stateDir: string;
export let seen: SandboxRun | undefined;
/** An imported binding cannot be assigned: a test that records its own run calls this. */
export const setSeen = (run: SandboxRun | undefined) => {
  seen = run;
};

/** A sandbox that does what the pack would: leaves files in /out and maybe in the worktree. */
export function fakeSandbox(
  result: StageOutput | (() => StageOutput),
  act: (run: SandboxRun) => void = () => {},
  exitCode = 0,
): (run: SandboxRun) => Promise<SandboxResult> {
  return async (run) => {
    seen = run;
    const out = join(run.runDir, "out");
    mkdirSync(out, { recursive: true });
    // The factory's job in the container: the agent's commits leave as a bundle from the tip the run started at.
    const scratchHead = () => {
      try {
        return agent(run.worktree, "rev-parse", "HEAD");
      } catch {
        return null;
      }
    };
    const started = scratchHead();
    act(run);
    const ended = scratchHead();
    if (started && ended && ended !== started) {
      mkdirSync(join(out, "bundles"), { recursive: true });
      agent(run.worktree, "bundle", "create", join(out, "bundles", "1.bundle"), `${started}..HEAD`);
    }
    writeFileSync(join(out, "result.json"), JSON.stringify(typeof result === "function" ? result() : result));
    writeFileSync(
      join(out, "events.jsonl"),
      `${JSON.stringify({ at: "2026-01-01T00:00:00Z", kind: "slice_committed", payload: { id: 1 } })}\n`,
    );
    return { exitCode, timedOut: false, aborted: false, transcriptPath: join(run.runDir, "t.log") };
  };
}

export function deps(sandbox: (run: SandboxRun) => Promise<SandboxResult>): AgentDeps {
  return {
    image: "img",
    qaImage: "qa-img",
    videoImage: "video-img",
    credentials: fixedCredentials({ ANTHROPIC_API_KEY: "x" }),
    worktreesDir: join(root, "worktrees"),
    stateDir,
    sandbox,
    policies: new PolicyStore({ settings: new ProjectSettings({ git: diskGit }) }),
    git: gitPort,
    fs: fsPort,
    process: processPort,
    sandboxPort,
  };
}

/** The mounts a run has besides the worktree's own `.git` file. */
export const extraMounts = (run: SandboxRun) => (run.mounts ?? []).filter((m) => m.container !== "/work/.git");

export const runners = (sandbox: (run: SandboxRun) => Promise<SandboxResult>) => agentRunners(deps(sandbox));

export const context = (stage: StageContext["stage"]): StageContext => ({
  task: {
    id: "11111111-2222-3333-4444-555555555555",
    title: "Fix it",
    description: "",
    criteria: ["works"],
    repoPath: repo,
    source: null,
    branch: null,
    worktreePath: null,
  } as unknown as TaskRow,
  stage,
  attempt: 1,
  runId: "run-1",
  approvals: [],
  signal: new AbortController().signal,
});

/** Register with `beforeEach(setup)`: a fresh repository and state folder for each test. */
export const setup = () => {
  root = realpathSync(mkdtempSync(join(tmpdir(), "agents-")));
  repo = join(root, "repo");
  stateDir = join(root, "state");
  seen = undefined;
  mkdirSync(repo);
  git(repo, "init", "-q", "-b", "main");
  writeFileSync(join(repo, "a.txt"), "a\n");
  git(repo, "add", "-A");
  git(repo, "commit", "-q", "-m", "init");
};
