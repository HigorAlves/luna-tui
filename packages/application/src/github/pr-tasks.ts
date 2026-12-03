// A PR task: an action from the PR inbox turned into a task that walks one of the short
// routes. The worktree is prepared on the PR's own head branch before the task exists, so
// every stage finds `task.branch` and `task.worktreePath` set and never invents a task branch.
import { PrAction, PullRequest, TaskSource, isTerminal } from "@hardness/contracts";

import { ensurePrClone as realEnsurePrClone, syncPrHead as realSyncPrHead } from "@hardness/adapters/git";
import { prWorktreePath } from "@hardness/adapters/git";
import { canPush, worksOnPr } from "@hardness/domain/github";
import type { TaskRow } from "@hardness/domain/tasks";
import type { NewTask } from "@application/pipeline/pipeline.ts";

export class NoCheckoutError extends Error {
  constructor(repo: string) {
    super(`no local checkout of ${repo}; clone it first`);
    this.name = "NoCheckoutError";
  }
}

export class ForkError extends Error {
  constructor(repo: string, number: number) {
    super(`${repo}#${number} comes from a fork; the machine cannot push to it`);
    this.name = "ForkError";
  }
}

export class OwnPrError extends Error {
  constructor(repo: string, number: number) {
    super(`${repo}#${number} is yours; review is for other people's PRs`);
    this.name = "OwnPrError";
  }
}

export class PrBusyError extends Error {
  constructor(repo: string, number: number, taskId: string) {
    super(`${repo}#${number} already has a task running (${taskId.slice(0, 8)})`);
    this.name = "PrBusyError";
  }
}

export interface PrTaskDeps {
  worktreesDir: string;
  /** Rejects when no GitHub account is chosen for the repository: a card that could not write to its PR is not made. */
  requireAccount?: (repo: string) => Promise<unknown>;
  pipeline: {
    /** Every task of this PR that has not ended, of any route. */
    findOpenBySource(repo: string, number: number, kind: "github_pr"): Promise<TaskRow[]>;
    /** Loops a card waiting at `pr_watch` back to its route's first stage, with no quiet window. */
    rewatch(id: string): Promise<TaskRow>;
    createTask(input: NewTask): Promise<TaskRow>;
    start(id: string): Promise<TaskRow>;
  };
  /** The PR's own clone, at its head; tests inject a fake, the default runs git. */
  ensurePrClone?: (repoPath: string, headRef: string, path: string) => Promise<void>;
  /** Moves a watching card's workspace to the PR's current head before it loops back; tests inject a fake, the default runs git. */
  syncPrHead?: (repoPath: string, headRef: string, path: string) => Promise<void>;
}

/** What each route is for, as the task's one criterion. */
function briefFor(pr: PullRequest, action: PrAction): { description: string; criteria: string[] } {
  const ref = `PR #${pr.number}`;
  switch (action) {
    case "ci_fix":
      return {
        description: `Make CI green on ${pr.url} (${pr.headRef} into ${pr.baseRef}). Failed checks: ${pr.checks.failed.map((c) => c.name).join(", ") || "none listed"}.`,
        criteria: [`Every check on ${ref} is green`],
      };
    case "review":
      return {
        description: `Review ${pr.url} by @${pr.author} (${pr.headRef} into ${pr.baseRef}).`,
        criteria: [`${ref} has a review with line-anchored findings`],
      };
    case "address":
      return {
        description: `Address the ${pr.unresolvedThreads} unresolved review thread(s) on ${pr.url} (${pr.headRef} into ${pr.baseRef}).`,
        criteria: [`Every unresolved review thread on ${ref} is answered`],
      };
  }
}

/** Creates and starts the task for `action` on `pr`. Throws one of the errors above when it cannot. */
export async function createPrTask(deps: PrTaskDeps, pr: PullRequest, action: PrAction): Promise<TaskRow> {
  if (pr.localPath === null) throw new NoCheckoutError(pr.repo);
  if (action !== "review" && !canPush(pr)) throw new ForkError(pr.repo, pr.number);
  if (action === "review" && pr.mine) throw new OwnPrError(pr.repo, pr.number);
  await deps.requireAccount?.(pr.repo);
  const open = (await deps.pipeline.findOpenBySource(pr.repo, pr.number, "github_pr")).filter((t) => !isTerminal(t.state));
  // A card of this route that is only watching the PR takes the key as "look again now": it loops back, no new task.
  const watching = open.find((t) => t.state === "pr_watch" && t.route === action);
  if (watching) {
    // It works on the PR's head as it is now, not the one it had when it began watching; a workspace that cannot be moved (unpushed commits) fails the key and the card keeps watching.
    if (watching.worktreePath) await (deps.syncPrHead ?? realSyncPrHead)(pr.localPath, pr.headRef, watching.worktreePath);
    return deps.pipeline.rewatch(watching.id);
  }
  // A card watching under another route runs nothing, so it does not block this one; anything running on the PR does.
  const running = open.find((t) => worksOnPr(t.state));
  if (running) throw new PrBusyError(pr.repo, pr.number, running.id);

  const worktreePath = prWorktreePath(pr.localPath, deps.worktreesDir, pr.number, pr.headRef);
  await (deps.ensurePrClone ?? realEnsurePrClone)(pr.localPath, pr.headRef, worktreePath);

  const source: TaskSource = { kind: "github_pr", repo: pr.repo, number: pr.number, url: pr.url, headRef: pr.headRef, baseRef: pr.baseRef, ...(pr.authorAssociation ? { authorAssociation: pr.authorAssociation } : {}) };
  const task = await deps.pipeline.createTask({
    title: `PR #${pr.number}: ${pr.title}`,
    ...briefFor(pr, action),
    repoPath: pr.localPath,
    source,
    route: action,
    branch: pr.headRef,
    worktreePath,
  });
  return deps.pipeline.start(task.id);
}
