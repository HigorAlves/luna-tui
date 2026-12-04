// The retention sweep, nightly and at boot: what a long-running machine leaves on disk
// otherwise. Closed tasks keep their row; their checkout, their merged branch, run folders
// nobody owns and runner images nobody runs go.
import { readdir, rm, stat } from "node:fs/promises";
import { join } from "node:path";

import type { DataSource } from "typeorm";

import type { GitPort } from "@application/shared/ports/git.ts";
import { HOST_GIT } from "@hardness/domain/shared";
import type { ExecResult, ProcessPort } from "@application/shared/ports/process.ts";
import { worktreeKeepReason } from "@application/pipeline/worktree-release.ts";
import { JIRA_INTAKE_DIR } from "@application/jira/stages/jira-intake-runner.ts";
import { SLACK_TRIAGE_DIR } from "@application/slack/stages/slack-triage-runner.ts";

export interface WorktreeSweep {
  worktrees: number;
  branches: number;
}

/** Removes the worktree of every task closed more than `days` ago (the close step already took
 *  most of them: this is the backstop), deletes its branch when merged (`git branch -d` refuses
 *  otherwise, and that is the point), and clears the path on every ended row that held it. A folder
 *  an open task still uses, one that is the repository itself, and a clone with unpushed commits stay.
 *  0 disables it. */
export async function sweepWorktrees(db: DataSource, days: number, deps: { git: Pick<GitPort, "isClone" | "removeWorktree" | "unpushedCommits">; process: Pick<ProcessPort, "exec"> }): Promise<WorktreeSweep> {
  const exec: ProcessPort["exec"] = (command, args, options) => deps.process.exec(command, args, options);
  const result = { worktrees: 0, branches: 0 };
  if (days <= 0) return result;
  const rows: { id: string; repo_path: string; worktree_path: string; branch: string | null }[] = await db.query(
    `select t.id, t.repo_path, t.worktree_path, t.branch from tasks t
      where t.state in ('closed', 'archived') and t.worktree_path is not null and t.repo_path is not null
        and t.updated_at < now() - make_interval(days => $1)
        and not exists (select 1 from tasks o where o.worktree_path = t.worktree_path and o.id <> t.id and o.state not in ('closed', 'archived'))`,
    [days],
  );
  const repos = new Set<string>();
  const done = new Set<string>();
  for (const row of rows) {
    if (!done.has(row.worktree_path)) {
      const reason = await worktreeKeepReason(deps.git, row.repo_path, row.worktree_path);
      if (reason) {
        console.warn(`sweep: keeping the workspace of ${row.id}: ${reason}`);
        continue;
      }
      // A card's clone is a folder of its own; only a linked worktree is registered with the repository.
      const clone = deps.git.isClone(row.worktree_path);
      if (clone) await deps.git.removeWorktree(row.repo_path, row.worktree_path);
      const removed = clone ? { code: 0 } : await exec("git", [...HOST_GIT, "-C", row.repo_path, "worktree", "remove", "--force", row.worktree_path]);
      // Already gone from disk: prune the registration, the row still needs clearing.
      if (removed.code !== 0) await exec("git", [...HOST_GIT, "-C", row.repo_path, "worktree", "prune"]);
      done.add(row.worktree_path);
      result.worktrees++;
      repos.add(row.repo_path);
    }
    await db.query(`update tasks set worktree_path = null where worktree_path = $1 and state in ('closed', 'archived')`, [row.worktree_path]);
    if (row.branch && (await exec("git", [...HOST_GIT, "-C", row.repo_path, "branch", "-d", row.branch])).code === 0) {
      result.branches++;
    }
  }
  for (const repoPath of repos) await exec("git", [...HOST_GIT, "-C", repoPath, "worktree", "prune"]);
  return result;
}

/** Removes `<stateDir>/runs/<id>` folders with no stage_runs row: a deleted task orphans its
 *  runs' folders, and prune only removes the folders of the rows it deletes. A folder named
 *  `<id>-<suffix>` belongs to that row: the plan stage runs its packs as sub-runs under such ids. */
export async function sweepRunFolders(db: DataSource, stateDir: string): Promise<number> {
  const runsDir = join(stateDir, "runs");
  let names: string[];
  try {
    names = await readdir(runsDir);
  } catch {
    return 0;
  }
  if (names.length === 0) return 0;
  const owned = new Set(((await db.query("select id from stage_runs")) as { id: string }[]).map((r) => r.id));
  const ownedBy = (name: string): boolean => {
    if (owned.has(name)) return true;
    for (let i = name.indexOf("-"); i !== -1; i = name.indexOf("-", i + 1)) if (owned.has(name.slice(0, i))) return true;
    return false;
  };
  const orphans = names.filter((name) => !ownedBy(name));
  await Promise.all(orphans.map((name) => rm(join(runsDir, name), { recursive: true, force: true })));
  return orphans.length;
}

/** A pack run folder outside a task is named by its start time (`2026-10-28T12-00-00-000Z`):
 *  slack_triage's alone (`-2` for a second batch), jira_intake's after the issue key
 *  (`PLAT-123-2026-10-28T12-00-00-000Z`). */
const RUN_STAMP = /(\d{4}-\d{2}-\d{2})T(\d{2})-(\d{2})-(\d{2})-(\d{3})Z/;

/** Removes `<stateDir>/slack-triage/<stamp>` folders older than `days`: a run that answered
 *  removes its own folder, so these are the failed runs' transcripts, kept as long as the
 *  stage runs' history. 0 disables it. Returns how many went. */
export function sweepSlackTriageRuns(stateDir: string, days: number, now: Date = new Date()): Promise<number> {
  return sweepStampedRuns(join(stateDir, SLACK_TRIAGE_DIR), days, now);
}

/** Removes `<stateDir>/jira-intake/<key>-<stamp>` folders older than `days`: like Slack
 *  triage's, a run that answered removes its own, so these are the failed runs'. 0 disables it. */
export function sweepJiraIntakeRuns(stateDir: string, days: number, now: Date = new Date()): Promise<number> {
  return sweepStampedRuns(join(stateDir, JIRA_INTAKE_DIR), days, now);
}

/** Removes the folders under `dir` started more than `days` ago, by their stamp, else their mtime. */
async function sweepStampedRuns(dir: string, days: number, now: Date): Promise<number> {
  if (days <= 0) return 0;
  let names: string[];
  try {
    names = await readdir(dir);
  } catch {
    return 0;
  }
  const cutoff = now.getTime() - days * 86_400_000;
  let removed = 0;
  for (const name of names) {
    const match = RUN_STAMP.exec(name);
    const startedAt = match ? Date.parse(`${match[1]}T${match[2]}:${match[3]}:${match[4]}.${match[5]}Z`) : (await stat(join(dir, name)).catch(() => null))?.mtimeMs;
    if (startedAt === undefined || startedAt === null || Number.isNaN(startedAt) || startedAt >= cutoff) continue;
    await rm(join(dir, name), { recursive: true, force: true });
    removed++;
  }
  return removed;
}

/** Removes `<stateDir>/tasks/<id>` (the per-task session dir) for tasks that no
 *  longer exist; a deleted task's dir would otherwise stay forever. Returns how many went. */
export async function sweepTaskState(db: DataSource, stateDir: string): Promise<number> {
  const tasksDir = join(stateDir, "tasks");
  let names: string[];
  try {
    names = await readdir(tasksDir);
  } catch {
    return 0;
  }
  if (names.length === 0) return 0;
  const alive = new Set(((await db.query("select id from tasks")) as { id: string }[]).map((r) => r.id));
  const orphans = names.filter((name) => !alive.has(name));
  await Promise.all(orphans.map((name) => rm(join(tasksDir, name), { recursive: true, force: true })));
  return orphans.length;
}

type ExecFn = (command: string, args: string[]) => Promise<ExecResult>;
const RUNNER_REPOS = ["hardness-runner", "hardness-runner-qa", "hardness-runner-video"];

/** Untags `hardness-runner*:<sha>` images whose id differs from what that repository's `:dev`
 *  tag points at: every build leaves one behind, and they were 17 GB at last count. Returns
 *  the tags removed. */
export async function sweepImages(run: ExecFn): Promise<string[]> {
  const listed = await run("docker", ["images", "--format", "{{.Repository}}:{{.Tag}} {{.ID}}"]);
  if (listed.code !== 0) return [];
  const images = listed.stdout
    .split("\n")
    .map((line) => line.trim().split(/\s+/))
    .filter((parts): parts is [string, string] => parts.length === 2)
    .map(([ref, id]) => ({ ref, id, repo: ref.slice(0, ref.lastIndexOf(":")), tag: ref.slice(ref.lastIndexOf(":") + 1) }));
  const removed: string[] = [];
  for (const repo of RUNNER_REPOS) {
    const current = images.find((i) => i.repo === repo && i.tag === "dev")?.id;
    if (!current) continue;
    for (const image of images) {
      if (image.repo !== repo || image.tag === "dev" || image.id === current) continue;
      if ((await run("docker", ["rmi", image.ref])).code === 0) removed.push(image.ref);
    }
  }
  return removed;
}
