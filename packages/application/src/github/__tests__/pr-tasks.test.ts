import type { PullRequest } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import type { TaskRow } from "@hardness/domain/tasks";
import { NoAccountError } from "@application/shared/github.ts";
import type { NewTask } from "@application/pipeline/pipeline.ts";
import { gitPort } from "@hardness/testing/adapters/git";
import { HeldSafetyError } from "@application/tickets/ticket-refusals.ts";
import { trustOf } from "@hardness/domain/shared";
import { ForkError, NoCheckoutError, OwnPrError, PrBusyError, createPrTask } from "../pr-tasks.ts";

const pr = (over: Partial<PullRequest> = {}): PullRequest => ({
  repo: "o/a",
  number: 12,
  title: "Export CSV",
  url: "https://github.com/o/a/pull/12",
  author: "them",
  mine: false,
  reviewRequested: true,
  isDraft: false,
  headRef: "feat/export",
  baseRef: "main",
  fromFork: false,
  reviewDecision: null,
  mergeable: "MERGEABLE",
  mergeState: "CLEAN",
  checks: { state: "failure", passed: 1, total: 2, failed: [{ name: "lint", state: "FAILURE", url: null }], all: [{ name: "build", state: "SUCCESS", url: null }, { name: "lint", state: "FAILURE", url: null }] },
  unresolvedThreads: 0,
  split: "review_requested",
  localPath: "/r/a",
  task: null,
  updatedAt: "2026-10-27T10:00:00Z",
  createdAt: "2026-10-26T10:00:00Z",
  reviewRequestedAt: null,
  threadsComplete: true,
  actions: [],
  headSha: null,
  headCommittedAt: null,
  myReview: null,
  updatedSinceMyReview: false,
  nodeId: null,
  body: null,
  ...over,
});

function setup(existing: Partial<TaskRow> | Array<Partial<TaskRow>> | null = null) {
  const rewatched: string[] = [];
  const synced: string[][] = [];
  let syncError: Error | null = null;
  const open = (Array.isArray(existing) ? existing : existing ? [existing] : []).map((e) => ({ id: "old", state: "closed", route: "ci_fix", ...e }) as TaskRow).filter((t) => t.state !== "closed" && t.state !== "archived");
  const created: Record<string, unknown>[] = [];
  const started: string[] = [];
  const worktrees: string[][] = [];
  const deps = {
    worktreesDir: "/wt",
    git: {
      prWorktreePath: gitPort.prWorktreePath,
      syncPrHead: async (repoPath: string, headRef: string, path: string) => {
        if (syncError) throw syncError;
        synced.push([repoPath, headRef, path]);
      },
      ensurePrClone: async (repoPath: string, headRef: string, path: string) => void worktrees.push([repoPath, headRef, path]),
    },
    pipeline: {
      findOpenBySource: async () => open,
      rewatch: async (id: string) => {
        rewatched.push(id);
        return { id } as TaskRow;
      },
      createTask: async (input: NewTask) => {
        created.push(input as unknown as Record<string, unknown>);
        return { id: "new", ...input } as unknown as TaskRow;
      },
      start: async (id: string) => {
        started.push(id);
        return { id } as TaskRow;
      },
    },
  };
  return { deps, created, started, worktrees, rewatched, synced, failSync: (e: Error) => void (syncError = e) };
}

describe("createPrTask", () => {
  it("prepares a worktree on the PR's head and starts a task that carries the PR, the route and the branch", async () => {
    const { deps, created, started, worktrees } = setup();
    const task = await createPrTask(deps, pr(), "ci_fix");
    expect(task.id).toBe("new");
    expect(worktrees).toEqual([["/r/a", "feat/export", "/wt/a/pr-12-feat-export"]]);
    expect(created[0]).toMatchObject({
      title: "PR #12: Export CSV",
      repoPath: "/r/a",
      route: "ci_fix",
      branch: "feat/export",
      worktreePath: "/wt/a/pr-12-feat-export",
      source: { kind: "github_pr", repo: "o/a", number: 12, url: "https://github.com/o/a/pull/12", headRef: "feat/export", baseRef: "main" },
    });
    expect(created[0]!.criteria).toEqual(["Every check on PR #12 is green"]);
    expect(started).toEqual(["new"]);
  });

  it("keeps the author's association on the source, so the card's trust is known", async () => {
    const { deps, created } = setup();
    await createPrTask(deps, pr({ authorAssociation: "FIRST_TIME_CONTRIBUTOR" }), "review");
    await createPrTask(deps, pr(), "review");
    expect(created[0]!.source).toMatchObject({ kind: "github_pr", authorAssociation: "FIRST_TIME_CONTRIBUTOR" });
    expect(created[1]!.source).not.toHaveProperty("authorAssociation");
  });

  it("gives each route its own brief", async () => {
    const { deps, created } = setup();
    await createPrTask(deps, pr(), "review");
    await createPrTask(deps, pr({ mine: true, author: "me", unresolvedThreads: 2 }), "address");
    expect(created[0]!.criteria).toEqual(["PR #12 has a review with line-anchored findings"]);
    expect(created[1]!.criteria).toEqual(["Every unresolved review thread on PR #12 is answered"]);
  });

  it("refuses a PR without a checkout, a fix or an address on a fork, a review of your own PR, and a second task while one runs", async () => {
    await expect(createPrTask(setup().deps, pr({ localPath: null }), "ci_fix")).rejects.toThrow(NoCheckoutError);
    await expect(createPrTask(setup().deps, pr({ fromFork: true }), "ci_fix")).rejects.toThrow(ForkError);
    await expect(createPrTask(setup().deps, pr({ fromFork: true, mine: true }), "address")).rejects.toThrow(ForkError);
    await expect(createPrTask(setup().deps, pr({ mine: true, author: "me" }), "review")).rejects.toThrow(OwnPrError);
    await expect(createPrTask(setup({ state: "ci_watch" }).deps, pr(), "ci_fix")).rejects.toThrow(PrBusyError);
    const { deps, started } = setup({ state: "closed" });
    await createPrTask(deps, pr(), "ci_fix");
    expect(started).toEqual(["new"]);
  });

  it("a card of the same route watching the PR is looped back at once, no new task, no new worktree", async () => {
    const { deps, created, started, worktrees, rewatched, synced } = setup({ id: "watching", state: "pr_watch", route: "ci_fix", worktreePath: "/wt/a/pr-12" });
    const task = await createPrTask(deps, pr(), "ci_fix");
    expect(task.id).toBe("watching");
    expect(synced).toEqual([["/r/a", "feat/export", "/wt/a/pr-12"]]);
    expect(rewatched).toEqual(["watching"]);
    expect(created).toEqual([]);
    expect(started).toEqual([]);
    expect(worktrees).toEqual([]);
  });

  it("a loop-back whose workspace cannot be moved to the PR's head fails and leaves the card watching", async () => {
    const { deps, rewatched, failSync } = setup({ id: "watching", state: "pr_watch", route: "address", worktreePath: "/wt/a/pr-12" });
    failSync(new Error("1 commit(s) not pushed"));
    await expect(createPrTask(deps, pr({ mine: true, author: "me" }), "address")).rejects.toThrow(/not pushed/);
    expect(rewatched).toEqual([]);
  });

  it("a card of another route watching the PR does not block a new task, and a running one still does", async () => {
    const { deps, created, rewatched } = setup({ state: "pr_watch", route: "review" });
    await createPrTask(deps, pr(), "ci_fix");
    expect(created).toHaveLength(1);
    expect(rewatched).toEqual([]);
    await expect(createPrTask(setup([{ state: "pr_watch", route: "review" }, { id: "run", state: "ci_watch", route: "ci_fix" }]).deps, pr(), "address")).rejects.toThrow(PrBusyError);
    // One a session holds runs nothing on the PR.
    await expect(createPrTask(setup([{ id: "held", state: "in_session", route: "feature" }]).deps, pr(), "address")).resolves.toBeDefined();
  });

  it("reviews a fork PR read-only", async () => {
    const { deps, worktrees } = setup();
    await createPrTask(deps, pr({ fromFork: true }), "review");
    expect(worktrees).toHaveLength(1);
  });
});

describe("a PR whose repository has no account", () => {
  it.each(["ci_fix", "review", "address"] as const)("%s is refused before a clone or a task is made", async (action) => {
    const { deps, created, worktrees } = setup();
    const refuse = { ...deps, requireAccount: async () => Promise.reject(new NoAccountError("no GitHub account is chosen for o/a")) };
    await expect(createPrTask(refuse, pr({ mine: action !== "review" }), action)).rejects.toBeInstanceOf(NoAccountError);
    expect([...created, ...worktrees]).toEqual([]);
  });
});

describe("the PR task's description (MA-006, FS-017)", () => {
  it("is a fact with no instruction and no count, for each route", async () => {
    const { deps, created } = setup();
    await createPrTask(deps, pr(), "ci_fix");
    await createPrTask(deps, pr(), "review");
    await createPrTask(deps, pr({ mine: true, author: "me", unresolvedThreads: 2 }), "address");
    expect(created.map((c) => c.description)).toEqual([
      "Checks on PR https://github.com/o/a/pull/12, feat/export into main.",
      "PR https://github.com/o/a/pull/12 by @them, feat/export into main.",
      "Review threads on PR https://github.com/o/a/pull/12, feat/export into main.",
    ]);
  });
});

describe("createPrTask and the safety screen", () => {
  const facts = (over: Record<string, unknown> = {}) => ({ title: "Export CSV", body: "Adds an export.", ...over });
  const wired = (verdict: "safe" | "suspicious" | "unsafe", node: Record<string, unknown> | null = facts()) => {
    const world = setup();
    const read: Array<[string, number]> = [];
    const screened: Array<{ title: string; description: string }> = [];
    const deps = {
      ...world.deps,
      github: { prFacts: async (repo: string, number: number) => (read.push([repo, number]), node as never) },
      screen: { screen: async (t: { title: string; description: string }) => (screened.push(t), { verdict, reasons: [], hash: "h" }) },
    };
    return { ...world, deps, read, screened };
  };

  it("reads the title and the body that GitHub holds now, for a PR from a stranger, before it prepares anything", async () => {
    const { deps, created, worktrees, read, screened } = wired("safe");
    await createPrTask(deps, pr({ authorAssociation: "NONE", body: "an old body" }), "review");
    expect(read).toEqual([["o/a", 12]]);
    expect(screened).toEqual([expect.objectContaining({ title: "Export CSV", description: "Adds an export." })]);
    expect(created).toHaveLength(1);
    expect(worktrees).toHaveLength(1);
  });

  it("holds an untrusted PR: no card, no worktree, and a 409 held_safety", async () => {
    for (const verdict of ["suspicious", "unsafe"] as const) {
      const { deps, created, worktrees, started } = wired(verdict);
      const error = await createPrTask(deps, pr(), "review").catch((e: unknown) => e);
      expect(error).toBeInstanceOf(HeldSafetyError);
      expect(created).toEqual([]);
      expect(worktrees).toEqual([]);
      expect(started).toEqual([]);
    }
  });

  it("holds a PR that GitHub no longer shows: nothing was read", async () => {
    const { deps, created } = wired("safe", null);
    await expect(createPrTask(deps, pr(), "review")).rejects.toBeInstanceOf(HeldSafetyError);
    expect(created).toEqual([]);
  });

  it("does not screen a PR from an owner, member or collaborator", async () => {
    const { deps, created, read, screened } = wired("unsafe");
    await createPrTask(deps, pr({ authorAssociation: "MEMBER" }), "ci_fix");
    expect(read).toEqual([]);
    expect(screened).toEqual([]);
    expect(created).toHaveLength(1);
  });

  it("release: true lets the held PR go: it is not screened, and its source carries safetyReleased so the card runs untrusted", async () => {
    const { deps, created, screened } = wired("unsafe");
    await createPrTask(deps, pr(), "review", { release: true });
    expect(screened).toEqual([]);
    expect(created[0]!.source).toMatchObject({ kind: "github_pr", safetyReleased: true });
    expect(trustOf({ source: created[0]!.source as never })).toBe("untrusted");
    const owner = wired("unsafe");
    await createPrTask(owner.deps, pr({ authorAssociation: "OWNER" }), "review", { release: true });
    expect(trustOf({ source: owner.created[0]!.source as never })).toBe("untrusted");
  });

  it("without a screen, a PR goes on as before", async () => {
    const { deps, created } = setup();
    await createPrTask(deps, pr(), "review");
    expect(created).toHaveLength(1);
  });
});
