import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, realpathSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { ensureWorktree, gitPort, workspaceFor } from "@hardness/testing/adapters/git";
import { processPort } from "@hardness/testing/adapters/process";
import { TaskEntity } from "@hardness/testing/adapters/persistence";
import type { ExecResult } from "@application/shared/ports/process.ts";
import { NO_RETRIES } from "@hardness/domain/tasks";
import { PACK_RUNS_DIR } from "@application/agents/pack-runs.ts";
import { freshTestDatabase } from "@hardness/testing/database";
import { sweepImages, sweepJiraIntakeRuns, sweepRunFolders, sweepSlackTriageRuns, sweepTaskState, sweepWorktrees } from "../sweep.ts";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks cascade");
});

const git = (cwd: string, ...args: string[]) =>
  execFileSync("git", ["-C", cwd, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", ...args], {
    encoding: "utf8",
  }).trim();

function repo(): string {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "sweep-")));
  const dir = join(root, "repo");
  mkdirSync(dir);
  git(dir, "init", "-q", "-b", "main");
  writeFileSync(join(dir, "a.txt"), "a\n");
  git(dir, "add", "-A");
  git(dir, "commit", "-q", "-m", "init");
  return dir;
}

async function closedTask(repoPath: string, daysAgo: number, id = "11111111-2222-3333-4444-555555555555") {
  const workspace = workspaceFor({ id, title: "Fix it" }, repoPath, join(repoPath, "..", "wt"));
  await ensureWorktree(repoPath, workspace);
  const task = await db.getRepository(TaskEntity).save({
    title: "x", description: "", criteria: [], repoPath, branch: workspace.branch, worktreePath: workspace.path,
    state: "closed", retries: { ...NO_RETRIES }, resumeTo: null, reason: null,
  });
  await db.query("update tasks set updated_at = now() - make_interval(days => $2) where id = $1", [task.id, daysAgo]);
  return { task, workspace };
}

describe("sweepWorktrees", () => {
  it("removes the worktree and the merged branch of a task closed past the window, and forgets the path", async () => {
    const repoPath = repo();
    const { task, workspace } = await closedTask(repoPath, 10);
    const { task: recent, workspace: kept } = await closedTask(repoPath, 1, "22222222-2222-3333-4444-555555555555");

    const result = await sweepWorktrees(db, 7, { git: gitPort, process: processPort });

    expect(result).toEqual({ worktrees: 1, branches: 1 });
    expect(existsSync(workspace.path)).toBe(false);
    expect(git(repoPath, "branch", "--list", workspace.branch)).toBe("");
    expect((await db.getRepository(TaskEntity).findOneByOrFail({ id: task.id })).worktreePath).toBeNull();
    expect(existsSync(kept.path)).toBe(true);
    expect((await db.getRepository(TaskEntity).findOneByOrFail({ id: recent.id })).worktreePath).toBe(kept.path);
  });

  it("keeps a folder an open task still uses, and clears nothing", async () => {
    const repoPath = repo();
    const { task, workspace } = await closedTask(repoPath, 10);
    const holder = await db.getRepository(TaskEntity).save({
      title: "y", description: "", criteria: [], repoPath, worktreePath: workspace.path,
      state: "reviewing", retries: { ...NO_RETRIES }, resumeTo: null, reason: null,
    });
    expect(await sweepWorktrees(db, 1, { git: gitPort, process: processPort })).toEqual({ worktrees: 0, branches: 0 });
    expect(existsSync(workspace.path)).toBe(true);
    expect((await db.getRepository(TaskEntity).findOneByOrFail({ id: task.id })).worktreePath).toBe(workspace.path);
    expect((await db.getRepository(TaskEntity).findOneByOrFail({ id: holder.id })).worktreePath).toBe(workspace.path);
  });

  it("removes a folder shared by several ended tasks once and clears them all", async () => {
    const repoPath = repo();
    const { workspace } = await closedTask(repoPath, 10);
    const second = await db.getRepository(TaskEntity).save({
      title: "z", description: "", criteria: [], repoPath, worktreePath: workspace.path,
      state: "archived", retries: { ...NO_RETRIES }, resumeTo: null, reason: null,
    });
    expect(await sweepWorktrees(db, 1, { git: gitPort, process: processPort })).toMatchObject({ worktrees: 1 });
    expect(existsSync(workspace.path)).toBe(false);
    expect((await db.getRepository(TaskEntity).findOneByOrFail({ id: second.id })).worktreePath).toBeNull();
  });

  it("keeps a clone with unpushed commits", async () => {
    const { ensureClone } = await import("@hardness/testing/adapters/git");
    const { commitAll } = await import("@hardness/testing/adapters/git");
    const repoPath = repo();
    const workspace = workspaceFor({ id: "33333333-2222-3333-4444-555555555555", title: "Fix it" }, repoPath, join(repoPath, "..", "wt"));
    await ensureClone(repoPath, workspace);
    writeFileSync(join(workspace.path, "b.txt"), "b\n");
    await commitAll(workspace.path, "work");
    const task = await db.getRepository(TaskEntity).save({
      title: "x", description: "", criteria: [], repoPath, branch: workspace.branch, worktreePath: workspace.path,
      state: "closed", retries: { ...NO_RETRIES }, resumeTo: null, reason: null,
    });
    await db.query("update tasks set updated_at = now() - make_interval(days => 10) where id = $1", [task.id]);
    vi.spyOn(console, "warn").mockImplementation(() => undefined);
    expect(await sweepWorktrees(db, 1, { git: gitPort, process: processPort })).toEqual({ worktrees: 0, branches: 0 });
    expect(existsSync(workspace.path)).toBe(true);
  });

  it("keeps a branch with unmerged commits, so nothing shipped only on the branch is lost", async () => {
    const repoPath = repo();
    const { workspace } = await closedTask(repoPath, 10);
    writeFileSync(join(workspace.path, "b.txt"), "b\n");
    git(workspace.path, "add", "-A");
    git(workspace.path, "commit", "-q", "-m", "only here");

    expect(await sweepWorktrees(db, 7, { git: gitPort, process: processPort })).toEqual({ worktrees: 1, branches: 0 });
    expect(existsSync(workspace.path)).toBe(false);
    expect(git(repoPath, "branch", "--list", workspace.branch)).toContain(workspace.branch);
  });

  it("does nothing when the window is 0", async () => {
    const repoPath = repo();
    const { workspace } = await closedTask(repoPath, 10);
    expect(await sweepWorktrees(db, 0, { git: gitPort, process: processPort })).toEqual({ worktrees: 0, branches: 0 });
    expect(existsSync(workspace.path)).toBe(true);
  });
});

describe("sweepRunFolders", () => {
  it("removes run folders no stage run owns, keeps the rest", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "state-"));
    const task = await db.getRepository(TaskEntity).save({
      title: "x", description: "", criteria: [], repoPath: null, branch: null, worktreePath: null,
      state: "closed", retries: { ...NO_RETRIES }, resumeTo: null, reason: null,
    });
    const inserted = (await db.query(
      "insert into stage_runs (task_id, stage, attempt, status, started_at) values ($1, 'triage', 1, 'passed', now()) returning id",
      [task.id],
    )) as { id: string }[];
    const owned = inserted[0]!.id;
    mkdirSync(join(stateDir, "runs", owned), { recursive: true });
    mkdirSync(join(stateDir, "runs", "orphan-run"), { recursive: true });
    writeFileSync(join(stateDir, "runs", "orphan-run", "transcript.log"), "x");

    expect(await sweepRunFolders(db, stateDir)).toBe(1);
    expect(existsSync(join(stateDir, "runs", owned))).toBe(true);
    expect(existsSync(join(stateDir, "runs", "orphan-run"))).toBe(false);
    expect(await sweepRunFolders(db, join(stateDir, "nowhere"))).toBe(0);
  });

  it("keeps the sub-run folders a stage run derived from its own id (the plan stage's planner and test designer)", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "state-"));
    const task = await db.getRepository(TaskEntity).save({
      title: "x", description: "", criteria: [], repoPath: null, branch: null, worktreePath: null,
      state: "closed", retries: { ...NO_RETRIES }, resumeTo: null, reason: null,
    });
    const rows = (await db.query(
      "insert into stage_runs (task_id, stage, attempt, status, started_at) values ($1, 'test_design', 1, 'passed', now()) returning id",
      [task.id],
    )) as { id: string }[];
    const owned = rows[0]!.id;
    for (const name of [owned, `${owned}-plan`, `${owned}-tests-2`, "orphan-run", `${owned.slice(0, 35)}x-plan`]) mkdirSync(join(stateDir, "runs", name), { recursive: true });

    expect(await sweepRunFolders(db, stateDir)).toBe(2);
    expect(existsSync(join(stateDir, "runs", `${owned}-plan`))).toBe(true);
    expect(existsSync(join(stateDir, "runs", `${owned}-tests-2`))).toBe(true);
    expect(existsSync(join(stateDir, "runs", "orphan-run"))).toBe(false);
    expect(existsSync(join(stateDir, "runs", `${owned.slice(0, 35)}x-plan`))).toBe(false);
  });
});

describe("sweepImages", () => {
  it("untags runner images superseded by the one :dev points at, per repository", async () => {
    const listing = [
      "hardness-runner:dev aaa111",
      "hardness-runner:0123456789ab aaa111",
      "hardness-runner:fedcba987654 bbb222",
      "hardness-runner-qa:dev ccc333",
      "hardness-runner-qa:111111111111 ddd444",
      "hardness-runner-video:dev fff666",
      "hardness-runner-video:222222222222 ggg777",
      "hardness-machine:local eee555",
    ].join("\n");
    const calls: string[][] = [];
    const exec = vi.fn(async (command: string, args: string[]): Promise<ExecResult> => {
      calls.push([command, ...args]);
      return { code: 0, stdout: args[0] === "images" ? `${listing}\n` : "", stderr: "" };
    });

    expect(await sweepImages(exec)).toEqual(["hardness-runner:fedcba987654", "hardness-runner-qa:111111111111", "hardness-runner-video:222222222222"]);
    expect(calls).toContainEqual(["docker", "rmi", "hardness-runner:fedcba987654"]);
    expect(calls).toContainEqual(["docker", "rmi", "hardness-runner-qa:111111111111"]);
    expect(calls.some((c) => c[1] === "rmi" && /:dev$|0123456789ab|hardness-machine/.test(c[2] ?? ""))).toBe(false);
  });
});

describe("sweepTaskState", () => {
  it("removes per-task session dirs whose task is gone, keeps the rest", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "state-"));
    const task = await db.getRepository(TaskEntity).save({
      title: "x", description: "", criteria: [], repoPath: null, branch: null, worktreePath: null,
      state: "closed", retries: { ...NO_RETRIES }, resumeTo: null, reason: null,
    });
    mkdirSync(join(stateDir, "tasks", task.id, "session"), { recursive: true });
    mkdirSync(join(stateDir, "tasks", "11111111-2222-3333-4444-555555555555", "session"), { recursive: true });
    writeFileSync(join(stateDir, "tasks", "11111111-2222-3333-4444-555555555555", "session", "s.jsonl"), "{}");

    expect(await sweepTaskState(db, stateDir)).toBe(1);
    expect(existsSync(join(stateDir, "tasks", task.id))).toBe(true);
    expect(existsSync(join(stateDir, "tasks", "11111111-2222-3333-4444-555555555555"))).toBe(false);
    expect(await sweepTaskState(db, join(stateDir, "nowhere"))).toBe(0);
  });
});

describe("sweepRunFolders and pack runs", () => {
  it("never touches a POST /runs call's folder, in flight or not: those live under pack-runs/, apart from the stage runs", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "sweep-pack-runs-"));
    const inFlight = join(stateDir, PACK_RUNS_DIR, "chat_triage-0b9e", "in");
    mkdirSync(inFlight, { recursive: true });
    mkdirSync(join(stateDir, "runs", "orphan"), { recursive: true });
    expect(await sweepRunFolders(db, stateDir)).toBe(1);
    expect(existsSync(inFlight)).toBe(true);
  });
});

describe("sweepJiraIntakeRuns", () => {
  it("removes failed jira_intake run folders older than the window by the stamp after the issue key, keeps the rest, and is off at 0", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "sweep-jira-"));
    const dir = join(stateDir, "jira-intake");
    for (const name of ["PLAT-123-2026-07-01T12-00-00-000Z", "OPS-7-2026-10-27T09-30-00-000Z", "notes"]) {
      mkdirSync(join(dir, name), { recursive: true });
      writeFileSync(join(dir, name, "t.log"), "x");
    }
    const now = new Date("2026-10-28T12:00:00Z");
    expect(await sweepJiraIntakeRuns(stateDir, 0, now)).toBe(0);
    expect(await sweepJiraIntakeRuns(stateDir, 90, now)).toBe(1);
    expect(existsSync(join(dir, "PLAT-123-2026-07-01T12-00-00-000Z"))).toBe(false);
    expect(existsSync(join(dir, "OPS-7-2026-10-27T09-30-00-000Z"))).toBe(true);
    expect(existsSync(join(dir, "notes"))).toBe(true);
    expect(await sweepJiraIntakeRuns(join(stateDir, "nowhere"), 90, now)).toBe(0);
  });
});

describe("sweepSlackTriageRuns", () => {
  it("removes failed slack_triage run folders older than the window by their stamp, keeps the rest, and is off at 0", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "sweep-slack-"));
    const dir = join(stateDir, "slack-triage");
    for (const name of ["2026-07-01T12-00-00-000Z", "2026-07-01T12-00-00-000Z-2", "2026-10-27T09-30-00-000Z", "notes"]) {
      mkdirSync(join(dir, name), { recursive: true });
      writeFileSync(join(dir, name, "t.log"), "x");
    }
    const now = new Date("2026-10-28T12:00:00Z");
    expect(await sweepSlackTriageRuns(stateDir, 0, now)).toBe(0);
    expect(await sweepSlackTriageRuns(stateDir, 90, now)).toBe(2);
    expect(existsSync(join(dir, "2026-07-01T12-00-00-000Z"))).toBe(false);
    expect(existsSync(join(dir, "2026-07-01T12-00-00-000Z-2"))).toBe(false);
    expect(existsSync(join(dir, "2026-10-27T09-30-00-000Z"))).toBe(true);
    // A folder with no stamp goes by its mtime: just written, so it stays.
    expect(existsSync(join(dir, "notes"))).toBe(true);
    expect(await sweepSlackTriageRuns(join(stateDir, "nowhere"), 90, now)).toBe(0);
  });
});
