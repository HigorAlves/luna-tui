import { HOST_GIT } from "@hardness/domain/shared";
import { mkdtempSync, mkdirSync, realpathSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import type { PrActivity, PrSnapshot } from "@hardness/contracts";
import { describe, expect, it, vi } from "vitest";

import { fakeGitHub } from "@hardness/testing/github";
import { PrBusyError } from "../pr-tasks.ts";
import { CloneError, GitHubPulls, NoPullError, NotReadyError, NotYoursError, taskChangeOf } from "../pulls.ts";

/** A PR node as PR_QUERY answers it, approved and green unless overridden. */
function node(number: number, over: Record<string, unknown> = {}) {
  return {
    number,
    title: `PR ${number}`,
    url: `https://github.com/o/a/pull/${number}`,
    isDraft: false,
    updatedAt: "2026-10-27T10:00:00Z",
    baseRefName: "main",
    headRefName: `feat/${number}`,
    author: { login: "me" },
    headRepository: { nameWithOwner: "o/a" },
    reviewDecision: "APPROVED",
    mergeable: "MERGEABLE",
    reviewRequests: { nodes: [] },
    reviewThreads: { nodes: [] },
    commits: { nodes: [{ commit: { statusCheckRollup: { state: "SUCCESS", contexts: { nodes: [{ __typename: "CheckRun", name: "build", status: "COMPLETED", conclusion: "SUCCESS", detailsUrl: null }] } } } }] },
    ...over,
  };
}

interface World {
  hits: Array<{ number: number; repository: { nameWithOwner: string }; updatedAt: string }>;
  nodes: Record<number, Record<string, unknown> | null>;
  searchError?: string;
  /** A PR whose `prFacts` call rejects with this message, by number. */
  factsErrors?: Record<number, string>;
  /** Every open PR in the repos the token reaches (the all-list), as `listOpenPrs` answers. */
  reachable?: Array<{ number: number; repository: { nameWithOwner: string }; updatedAt: string }>;
  capped?: Array<{ repo: string; open: number }>;
  reachableError?: string;
  /** How many GraphQL calls `listOpenPrs` reports for the bulk read. */
  bulkCalls?: number;
  /** When set, `listOpenPrs` waits for this before answering, so a test can hold a poll open. */
  hold?: Promise<void>;
  /** How many times `listOpenPrs` ran. */
  listed?: { count: number };
  mergeError?: string;
  cloneError?: string;
  /** When set, every `prFacts` call takes a few ms and this records how many ran at once. */
  flight?: { now: number; max: number };
}

function setup(world: World, over: Partial<ConstructorParameters<typeof GitHubPulls>[0]> = {}) {
  const calls: string[][] = [];
  const github = fakeGitHub({
    viewer: async () => ({ login: "me", teams: [] }),
    searchMyPrs: async () => {
      if (world.searchError) throw new Error(world.searchError);
      return world.hits.map((h) => ({ repo: h.repository.nameWithOwner, number: h.number, updatedAt: h.updatedAt }));
    },
    listOpenPrs: async () => {
      if (world.listed) world.listed.count++;
      if (world.hold) await world.hold;
      if (world.reachableError) throw new Error(world.reachableError);
      const prs = (world.reachable ?? []).flatMap((h) => {
        const found = world.nodes[h.number];
        return found ? [{ repo: h.repository.nameWithOwner, node: { ...found, updatedAt: h.updatedAt } as never }] : [];
      });
      return { prs, capped: world.capped ?? [], calls: world.bulkCalls ?? 1 };
    },
    prFacts: async (repo, number) => {
      calls.push(["facts", repo, String(number)]);
      if (world.flight) {
        world.flight.max = Math.max(world.flight.max, ++world.flight.now);
        await new Promise((resolve) => setTimeout(resolve, 5));
        world.flight.now--;
      }
      if (world.factsErrors?.[number]) throw new Error(world.factsErrors[number]);
      return (world.nodes[number] ?? null) as never;
    },
    closePr: async (repo, number) => void calls.push(["close", repo, String(number)]),
    mergePr: async (repo, number) => {
      calls.push(["merge", repo, String(number)]);
      if (world.mergeError) throw new Error(world.mergeError);
      return { merged: true as const, sha: null };
    },
  });
  const exec = async (command: string, args: string[]) => {
    calls.push([command, ...args]);
    return world.cloneError ? { code: 1, stdout: "", stderr: world.cloneError } : { code: 0, stdout: "", stderr: "" };
  };
  const published: PrSnapshot[] = [];
  const publishedAll: PrSnapshot[] = [];
  const remembered: Array<[string, string]> = [];
  const pulls = new GitHubPulls({ process: { exec: async () => ({ code: 0, stdout: "", stderr: "" }) },
    github,
    exec,
    intervalMs: 60_000,
    allIntervalMs: 600_000,
    resolveRepo: async (repo) => (repo === "o/a" ? "/r/a" : null),
    rememberRepo: (repo, path) => void remembered.push([repo, path]),
    findTask: async (_repo, number) => (number === 2 ? { id: "t2", state: "ci_watch", route: "ci_fix" } : null),
    publish: (snapshot) => void published.push(snapshot),
    publishAll: (snapshot) => void publishedAll.push(snapshot),
    ...over,
  });
  return { pulls, calls, published, publishedAll, remembered };
}

const hit = (number: number, repo = "o/a") => ({ number, repository: { nameWithOwner: repo }, updatedAt: "2026-10-27T10:00:00Z" });

describe("GitHubPulls.pollOnce", () => {
  it("builds the snapshot with each PR's split, checkout and task, and publishes only when it changed", async () => {
    const { pulls, published } = setup({ hits: [hit(1), hit(2), hit(3, "o/b")], nodes: { 1: node(1), 2: node(2, { reviewDecision: "REVIEW_REQUIRED" }), 3: node(3, { headRepository: { nameWithOwner: "o/b" } }) } });
    const snapshot = await pulls.pollOnce();
    expect(snapshot.error).toBeNull();
    expect(snapshot.polledAt).not.toBeNull();
    expect(snapshot.prs.map((p) => [p.repo, p.number, p.split, p.localPath, p.task?.id ?? null])).toEqual([
      ["o/a", 1, "ready_to_merge", "/r/a", null],
      ["o/a", 2, "mine", "/r/a", "t2"],
      ["o/b", 3, "ready_to_merge", null, null],
    ]);
    expect(published).toHaveLength(1);
    await pulls.pollOnce();
    expect(published).toHaveLength(1);
    expect(pulls.snapshot.prs).toHaveLength(3);
  });

  it("says what changed since the poll before, never for the first poll, and sums the inbox up in one line", async () => {
    const activity: PrActivity[][] = [];
    let at = Date.parse("2026-11-27T10:00:00Z");
    const world: World = { hits: [hit(1)], nodes: { 1: node(1, { reviewDecision: "REVIEW_REQUIRED" }) } };
    const { pulls } = setup(world, { publishActivity: (a) => void activity.push(a), now: () => new Date((at += 60_000)) });
    const first = await pulls.pollOnce();
    expect(activity).toEqual([]);
    expect(first.digest).toBeNull();
    const red = { nodes: [{ commit: { statusCheckRollup: { state: "FAILURE", contexts: { nodes: [{ __typename: "CheckRun", name: "lint", status: "COMPLETED", conclusion: "FAILURE", detailsUrl: null }] } } } }] };
    world.nodes[1] = node(1, { reviewDecision: "REVIEW_REQUIRED", commits: red });
    world.hits = [{ ...hit(1), updatedAt: "2026-11-27T10:01:30Z" }];
    const second = await pulls.pollOnce();
    expect(activity).toEqual([[{ kind: "checks_failed", repo: "o/a", number: 1, title: expect.any(String), url: expect.any(String), at: second.polledAt }]]);
    expect(second.digest).toBe("1 of your PRs has failing checks");
    // A poll that changed nothing says nothing.
    await pulls.pollOnce();
    expect(activity).toHaveLength(1);
  });

  it("fetches the PRs side by side, a few at a time, and keeps GitHub's order", async () => {
    const numbers = Array.from({ length: 14 }, (_, i) => i + 1);
    const world: World = { hits: numbers.map((n) => hit(n)), nodes: Object.fromEntries(numbers.map((n) => [n, node(n)])), flight: { now: 0, max: 0 } };
    const { pulls } = setup(world);
    const snapshot = await pulls.pollOnce();
    expect(snapshot.prs.map((p) => p.number)).toEqual(numbers);
    expect(world.flight!.max).toBeGreaterThan(1);
    expect(world.flight!.max).toBeLessThanOrEqual(6);
  });

  it("drops a PR GitHub no longer shows and keeps going when one PR's facts fail", async () => {
    const world: World = { hits: [hit(1), hit(2)], nodes: { 1: node(1), 2: null } };
    const { pulls } = setup(world);
    expect((await pulls.pollOnce()).prs.map((p) => p.number)).toEqual([1]);
  });

  it("puts a failed search in the snapshot's error, keeps the last list, and never throws", async () => {
    const world: World = { hits: [hit(1)], nodes: { 1: node(1) } };
    const { pulls, published } = setup(world);
    await pulls.pollOnce();
    world.searchError = "searching pull requests failed (401): Bad credentials";
    const snapshot = await pulls.pollOnce();
    expect(snapshot.error).toMatch(/Bad credentials/);
    expect(snapshot.prs).toHaveLength(1);
    expect(published).toHaveLength(2);
  });

  it("keeps the last list, says why and backs off when the PRs' facts are rate limited, instead of publishing an empty inbox", async () => {
    const world: World = { hits: [hit(1), hit(2)], nodes: { 1: node(1), 2: node(2) } };
    const { pulls } = setup(world);
    await pulls.pollOnce();
    world.factsErrors = { 1: "API rate limit exceeded (RATE_LIMITED)", 2: "API rate limit exceeded (RATE_LIMITED)" };
    // Both PRs moved on, so their cached facts no longer stand and GitHub is asked again.
    world.hits = world.hits.map((h) => ({ ...h, updatedAt: "2026-10-28T10:00:00Z" }));
    const snapshot = await pulls.pollOnce();
    expect(snapshot.error).toMatch(/rate limit/i);
    expect(snapshot.prs.map((p) => p.number)).toEqual([1, 2]);
    expect(pulls.nextDelayMs).toBe(5 * 60_000);
  });

  it("still drops only the PR whose facts fail for another reason", async () => {
    const world: World = { hits: [hit(1), hit(2)], nodes: { 1: node(1), 2: node(2) }, factsErrors: { 2: "boom (500)" } };
    const { pulls } = setup(world);
    const snapshot = await pulls.pollOnce();
    expect(snapshot.error).toBeNull();
    expect(snapshot.prs.map((p) => p.number)).toEqual([1]);
  });

  it("backs off to five minutes after a rate limit answer and returns to the interval after a good poll", async () => {
    const world: World = { hits: [hit(1)], nodes: { 1: node(1) }, searchError: "API rate limit exceeded (RATE_LIMITED)" };
    const { pulls } = setup(world);
    await pulls.pollOnce();
    expect(pulls.nextDelayMs).toBe(5 * 60_000);
    world.searchError = undefined;
    await pulls.pollOnce();
    expect(pulls.nextDelayMs).toBe(60_000);
  });
});

const factsCalls = (calls: string[][]) => calls.filter((c) => c[0] === "facts").map((c) => `${c[1]}#${c[2]}`);

describe("GitHubPulls.pollAllOnce", () => {
  const world = (): World => ({
    hits: [hit(1)],
    reachable: [hit(1), hit(4, "o/a"), hit(5, "o/b")],
    nodes: { 1: node(1), 4: node(4, { author: { login: "them" }, reviewDecision: "REVIEW_REQUIRED" }), 5: node(5, { author: { login: "them" }, headRepository: { nameWithOwner: "o/b" } }) },
  });

  it("builds a second snapshot of every open PR in your repos with the inbox's split, checkout and task, and publishes it on its own", async () => {
    const { pulls, published, publishedAll } = setup(world());
    const snapshot = await pulls.pollAllOnce();
    expect(snapshot.error).toBeNull();
    expect(snapshot.polledAt).not.toBeNull();
    expect(snapshot.prs.map((p) => [p.repo, p.number, p.mine, p.split, p.localPath])).toEqual([
      ["o/a", 1, true, "ready_to_merge", "/r/a"],
      ["o/a", 4, false, "mine", "/r/a"],
      ["o/b", 5, false, "mine", null],
    ]);
    expect(pulls.all).toBe(snapshot);
    expect(pulls.snapshot.prs).toEqual([]);
    expect(publishedAll).toHaveLength(1);
    expect(published).toHaveLength(0);
    await pulls.pollAllOnce();
    expect(publishedAll).toHaveLength(1);
  });

  it("merges and closes a PR that only the all-list shows, as the All repos tab offers", async () => {
    const w = world();
    w.nodes[5] = node(5, { headRepository: { nameWithOwner: "o/b" } });
    const { pulls, calls } = setup(w);
    await pulls.pollAllOnce();
    expect(pulls.snapshot.prs).toEqual([]);
    expect(pulls.find("o/b", 5)?.number).toBe(5);
    await pulls.close("o/b", 5);
    expect(calls).toContainEqual(["close", "o/b", "5"]);
    await pulls.merge("o/a", 1);
    expect(calls.some((c) => c[0] === "merge" && c[1] === "o/a")).toBe(true);
  });

  it("reads the whole list in bulk: no call per PR, and the inbox's per-PR cache is neither used nor filled", async () => {
    const w = world();
    const { pulls, calls } = setup(w);
    await pulls.pollAllOnce();
    await pulls.pollAllOnce();
    expect(factsCalls(calls)).toEqual([]);
    // The inbox still reads its own PRs one by one, and the all-list does not borrow what it read.
    await pulls.pollOnce();
    await pulls.pollAllOnce();
    expect(factsCalls(calls)).toEqual(["o/a#1"]);
  });

  it("builds a PR the same whether the bulk read or the per-PR read brought it", async () => {
    const w = world();
    const { pulls } = setup(w);
    await pulls.pollOnce();
    await pulls.pollAllOnce();
    expect(pulls.all.prs.find((p) => p.number === 1)).toEqual(pulls.snapshot.prs[0]);
  });

  it("reads an inbox PR again while its checks run or GitHub has not said whether it merges, since neither bumps updatedAt", async () => {
    const running = { commits: { nodes: [{ commit: { statusCheckRollup: { state: "PENDING", contexts: { nodes: [{ __typename: "CheckRun", name: "build", status: "IN_PROGRESS", conclusion: null, detailsUrl: null }] } } } }] } };
    const w: World = { hits: [hit(1), hit(2)], nodes: { 1: node(1, running), 2: node(2, { mergeable: "UNKNOWN" }) } };
    const { pulls, calls } = setup(w);
    await pulls.pollOnce();
    await pulls.pollOnce();
    expect(factsCalls(calls)).toEqual(["o/a#1", "o/a#2", "o/a#1", "o/a#2"]);
  });

  it("logs how many GraphQL calls the poll took", async () => {
    const w = world();
    w.bulkCalls = 17;
    const { pulls } = setup(w);
    const log = vi.spyOn(console, "log").mockImplementation(() => {});
    try {
      await pulls.pollAllOnce();
      expect(log.mock.calls.flat().join(" ")).toMatch(/github prs \(all\).*3 PRs.*17 GraphQL calls/);
    } finally {
      log.mockRestore();
    }
  });

  it("answers a refresh at once with the current list, while the poll runs in the background and publishes when it lands", async () => {
    let release!: () => void;
    const w = world();
    w.hold = new Promise<void>((resolve) => (release = resolve));
    w.listed = { count: 0 };
    const { pulls, publishedAll } = setup(w);
    const before = pulls.all;
    const answered = pulls.refreshAll();
    expect(answered).toBe(before);
    expect(answered.prs).toEqual([]);
    expect(publishedAll).toHaveLength(0);
    release();
    await vi.waitFor(() => expect(publishedAll).toHaveLength(1));
    expect(pulls.all.prs).toHaveLength(3);
  });

  it("does not start a second poll when a refresh comes while one runs", async () => {
    let release!: () => void;
    const w = world();
    w.hold = new Promise<void>((resolve) => (release = resolve));
    w.listed = { count: 0 };
    const { pulls, publishedAll } = setup(w);
    pulls.refreshAll();
    pulls.refreshAll();
    void pulls.pollAllOnce();
    release();
    await vi.waitFor(() => expect(publishedAll).toHaveLength(1));
    expect(w.listed.count).toBe(1);
    // Once it ended, the next refresh polls again.
    w.hold = undefined;
    pulls.refreshAll();
    await vi.waitFor(() => expect(w.listed!.count).toBe(2));
  });

  it("a refresh whose poll fails does not throw, and the snapshot says why", async () => {
    const w = world();
    const { pulls } = setup(w);
    await pulls.pollAllOnce();
    w.reachableError = "listing the open PRs of your repositories failed (403): API rate limit exceeded";
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    try {
      pulls.refreshAll();
      await vi.waitFor(() => expect(pulls.all.error).toMatch(/rate limit/i));
      expect(pulls.all.prs).toHaveLength(3);
    } finally {
      warn.mockRestore();
    }
  });

  it("keeps the last list, says why and backs off five minutes when GitHub refuses, then returns to its own interval", async () => {
    const w = world();
    const { pulls, publishedAll } = setup(w);
    await pulls.pollAllOnce();
    expect(pulls.allNextDelayMs).toBe(600_000);
    w.reachableError = "listing the open PRs of your repositories failed (403): API rate limit exceeded";
    const snapshot = await pulls.pollAllOnce();
    expect(snapshot.error).toMatch(/rate limit/i);
    expect(snapshot.prs).toHaveLength(3);
    expect(pulls.allNextDelayMs).toBe(5 * 60_000);
    expect(publishedAll).toHaveLength(2);
    w.reachableError = undefined;
    expect((await pulls.pollAllOnce()).error).toBeNull();
    expect(pulls.allNextDelayMs).toBe(600_000);
  });

  it("logs a repo with more open PRs than one query reads instead of capping silently", async () => {
    const w = world();
    w.capped = [{ repo: "o/big", open: 130 }];
    const { pulls } = setup(w);
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    try {
      await pulls.pollAllOnce();
      expect(warn.mock.calls.flat().join(" ")).toMatch(/o\/big.*130/);
    } finally {
      warn.mockRestore();
    }
  });

  it("resolves a repo cloned later in both lists without asking GitHub again", async () => {
    const dest = join(mkdtempSync(join(tmpdir(), "pulls-all-clone-")), "b");
    const w: World = { hits: [hit(5, "o/b")], reachable: [hit(5, "o/b")], nodes: { 5: node(5, { headRepository: { nameWithOwner: "o/b" } }) } };
    const resolved = new Map<string, string>();
    const { pulls, calls } = setup(w, { resolveRepo: async (repo) => resolved.get(repo) ?? null, rememberRepo: (repo, path) => void resolved.set(repo, path) });
    await pulls.pollOnce();
    await pulls.pollAllOnce();
    expect(pulls.snapshot.prs[0]?.localPath).toBeNull();
    expect(pulls.all.prs[0]?.localPath).toBeNull();
    await pulls.clone("o/b", dest);
    await pulls.cloning;
    expect(pulls.snapshot.prs[0]?.localPath).toBe(dest);
    expect(pulls.all.prs[0]?.localPath).toBe(dest);
    expect(factsCalls(calls)).toEqual(["o/b#5"]);
  });
});

describe("GitHubPulls.merge", () => {
  it("refuses a PR outside Ready to merge, squashes a ready one, and polls again", async () => {
    const world: World = { hits: [hit(1), hit(2)], nodes: { 1: node(1), 2: node(2, { reviewDecision: "REVIEW_REQUIRED" }) } };
    const { pulls, calls } = setup(world);
    await pulls.pollOnce();
    await expect(pulls.merge("o/a", 2)).rejects.toThrow(NotReadyError);
    await expect(pulls.merge("o/a", 9)).rejects.toThrow(NotReadyError);
    world.hits = [hit(2)];
    await pulls.merge("o/a", 1);
    expect(calls).toContainEqual(["merge", "o/a", "1"]);
    expect(pulls.snapshot.prs.map((p) => p.number)).toEqual([2]);
  });

  it("surfaces gh's merge error", async () => {
    const world: World = { hits: [hit(1)], nodes: { 1: node(1) }, mergeError: "Pull request is not mergeable" };
    const { pulls } = setup(world);
    await pulls.pollOnce();
    await expect(pulls.merge("o/a", 1)).rejects.toThrow(/not mergeable/);
  });
});

describe("GitHubPulls.close", () => {
  it("closes any PR in the snapshot, polls again, and refuses a PR a task works on or one it does not know", async () => {
    const world: World = { hits: [hit(1), hit(2)], nodes: { 1: node(1, { reviewDecision: "REVIEW_REQUIRED" }), 2: node(2) } };
    const { pulls, calls } = setup(world);
    await pulls.pollOnce();
    await pulls.close("o/a", 1);
    expect(calls).toContainEqual(["close", "o/a", "1"]);
    await expect(pulls.close("o/a", 9)).rejects.toThrow(NoPullError);
    const busy = setup(world, { findTask: async () => ({ id: "t1234567", state: "implementing", route: "ci_fix" }) });
    await busy.pulls.pollOnce();
    await expect(busy.pulls.close("o/a", 1)).rejects.toThrow(PrBusyError);
    expect(busy.calls.some((c) => c[0] === "close")).toBe(false);
  });

  it("closes a PR whose card only watches it, as its menu offers", async () => {
    const world: World = { hits: [hit(1)], nodes: { 1: node(1, { reviewDecision: "REVIEW_REQUIRED" }) } };
    const watched = setup(world, { findTask: async () => ({ id: "t1234567", state: "pr_watch", route: "ci_fix" }) });
    const snapshot = await watched.pulls.pollOnce();
    expect(snapshot.prs[0]?.actions.find((a) => a.action === "close")?.allowed).toBe(true);
    await watched.pulls.close("o/a", 1);
    expect(watched.calls).toContainEqual(["close", "o/a", "1"]);
  });
});

describe("GitHubPulls.clone", () => {
  const root = mkdtempSync(join(tmpdir(), "pulls-clone-"));

  it("refuses a relative destination, a missing parent and an existing folder that is no checkout", async () => {
    const { pulls } = setup({ hits: [], nodes: {} });
    await expect(pulls.clone("o/b", "relative/b")).rejects.toThrow(CloneError);
    await expect(pulls.clone("o/b", join(root, "nope", "b"))).rejects.toThrow(CloneError);
    mkdirSync(join(root, "taken"));
    const notGit = async () => ({ code: 128, stdout: "", stderr: "not a git repository" });
    const { pulls: strict } = setup({ hits: [], nodes: {} }, { exec: notGit });
    await expect(strict.clone("o/b", join(root, "taken"))).rejects.toThrow(/not a git checkout/);
  });

  it("links a folder that already is a checkout instead of cloning over it", async () => {
    const dest = join(root, "workbench");
    mkdirSync(dest);
    const world: World = { hits: [hit(3, "o/workbench")], nodes: { 3: node(3, { headRepository: { nameWithOwner: "o/workbench" } }) } };
    const resolved = new Map<string, string>();
    const calls: string[][] = [];
    const exec = async (command: string, args: string[]) => {
      calls.push([command, ...args]);
      return { code: 0, stdout: `${realpathSync(dest)}\n`, stderr: "" };
    };
    const { pulls } = setup(world, { exec, resolveRepo: async (repo) => resolved.get(repo) ?? null, rememberRepo: (repo, path) => void resolved.set(repo, path) });
    await pulls.pollOnce();
    expect(pulls.snapshot.prs[0]?.localPath).toBeNull();
    await pulls.clone("o/workbench", dest);
    await pulls.cloning;
    expect(calls.some((c) => c.includes("clone"))).toBe(false);
    expect(resolved.get("o/workbench")).toBe(dest);
    expect(pulls.snapshot.prs[0]?.localPath).toBe(dest);
  });

  it("clones in the background, remembers the path and polls again once done", async () => {
    const world: World = { hits: [hit(3, "o/b")], nodes: { 3: node(3, { headRepository: { nameWithOwner: "o/b" } }) } };
    const resolved = new Map<string, string>([["o/a", "/r/a"]]);
    const { pulls, calls, remembered } = setup(world, {
      resolveRepo: async (repo) => resolved.get(repo) ?? null,
      rememberRepo: (repo, path) => void resolved.set(repo, path),
    });
    await pulls.pollOnce();
    expect(pulls.snapshot.prs[0]?.localPath).toBeNull();
    const dest = join(root, "b");
    await pulls.clone("o/b", dest);
    await pulls.cloning;
    expect(calls).toContainEqual(["git", ...HOST_GIT, "clone", "https://github.com/o/b.git", dest]);
    expect(remembered).toEqual([]);
    expect(resolved.get("o/b")).toBe(dest);
    expect(pulls.snapshot.prs[0]?.localPath).toBe(dest);
  });

  it("reports a failed clone in the clone's own entry, not in the snapshot's error", async () => {
    const world: World = { hits: [], nodes: {}, cloneError: "Cloning into 'c'...\nfatal: repository not found" };
    const { pulls } = setup(world, { now: () => new Date("2026-11-12T10:00:00Z") });
    const dest = join(root, "c");
    await pulls.clone("o/c", dest);
    await pulls.cloning;
    expect(pulls.snapshot.error).toBeNull();
    expect(pulls.snapshot.clones).toEqual([
      { repo: "o/c", dest, state: "failed", startedAt: "2026-11-12T10:00:00.000Z", finishedAt: "2026-11-12T10:00:00.000Z", error: expect.stringMatching(/fatal: repository not found$/) },
    ]);
  });
});

describe("GitHubPulls clone progress", () => {
  const root = mkdtempSync(join(tmpdir(), "pulls-clone-progress-"));

  /** An exec whose `git clone` waits until the test lets it finish. */
  function held(outcome: { code: number; stderr: string } = { code: 0, stderr: "" }) {
    let release: () => void = () => {};
    const gate = new Promise<void>((resolve) => (release = resolve));
    const exec = async (_command: string, args: string[]) => {
      if (args.includes("clone")) await gate;
      return args.includes("clone") ? { code: outcome.code, stdout: "", stderr: outcome.stderr } : { code: 0, stdout: "", stderr: "" };
    };
    return { exec, release };
  }

  it("lists the clone as cloning in both snapshots and publishes both when it starts, then done when it lands", async () => {
    let clock = new Date("2026-11-12T10:00:00Z");
    const { exec, release } = held();
    const { pulls, published, publishedAll } = setup({ hits: [], nodes: {} }, { exec, now: () => clock });
    const dest = join(root, "big");
    await pulls.clone("o/big", dest);
    const cloning = { repo: "o/big", dest, state: "cloning", startedAt: "2026-11-12T10:00:00.000Z", finishedAt: null, error: null };
    expect(pulls.snapshot.clones).toEqual([cloning]);
    expect(pulls.all.clones).toEqual([cloning]);
    expect(published.at(-1)?.clones).toEqual([cloning]);
    expect(publishedAll.at(-1)?.clones).toEqual([cloning]);
    clock = new Date("2026-11-12T10:02:00Z");
    release();
    await pulls.cloning;
    const done = { ...cloning, state: "done", finishedAt: "2026-11-12T10:02:00.000Z" };
    expect(pulls.snapshot.clones).toEqual([done]);
    expect(pulls.all.clones).toEqual([done]);
    expect(published.at(-1)?.clones).toEqual([done]);
    expect(publishedAll.at(-1)?.clones).toEqual([done]);
  });

  it("reports the PR's checkout as null in both lists while its folder is being cloned, and the checkout once it lands", async () => {
    const dest = join(root, "b2");
    const { exec, release } = held();
    const world: World = { hits: [hit(3, "o/b2")], reachable: [hit(3, "o/b2")], nodes: { 3: node(3, { headRepository: { nameWithOwner: "o/b2" } }) } };
    // The half-made folder already resolves, as a real repo map finds it once `.git` exists.
    const { pulls } = setup(world, { exec, resolveRepo: async (repo) => (repo === "o/b2" ? join(dest, "packages") : null) });
    await pulls.clone("o/b2", dest);
    await pulls.pollOnce();
    await pulls.pollAllOnce();
    expect(pulls.snapshot.prs[0]?.localPath).toBeNull();
    expect(pulls.all.prs[0]?.localPath).toBeNull();
    release();
    await pulls.cloning;
    expect(pulls.snapshot.prs[0]?.localPath).toBe(join(dest, "packages"));
    expect(pulls.all.prs[0]?.localPath).toBe(join(dest, "packages"));
  });

  it("keeps a failure's error through later polls, and says the same to both lists", async () => {
    const { exec, release } = held({ code: 128, stderr: "fatal: could not read Username" });
    const { pulls, published, publishedAll } = setup({ hits: [], nodes: {} }, { exec });
    await pulls.clone("o/c2", join(root, "c2"));
    release();
    await pulls.cloning;
    await pulls.pollOnce();
    await pulls.pollAllOnce();
    for (const list of [pulls.snapshot, pulls.all]) {
      expect(list.error).toBeNull();
      expect(list.clones?.map((c) => [c.state, c.error])).toEqual([["failed", "fatal: could not read Username"]]);
    }
    expect(published.at(-1)?.clones?.[0]?.state).toBe("failed");
    expect(publishedAll.at(-1)?.clones?.[0]?.state).toBe("failed");
  });

  it("forgets a finished clone ten minutes after it ended", async () => {
    let clock = new Date("2026-11-12T10:00:00Z");
    const { pulls } = setup({ hits: [], nodes: {} }, { now: () => clock });
    await pulls.clone("o/d", join(root, "d"));
    await pulls.cloning;
    clock = new Date("2026-11-12T10:09:00Z");
    await pulls.pollOnce();
    expect(pulls.snapshot.clones).toHaveLength(1);
    clock = new Date("2026-11-12T10:11:00Z");
    await pulls.pollOnce();
    expect(pulls.snapshot.clones).toEqual([]);
  });

  it("refuses a second clone into a folder that is being cloned, and does not take it for a checkout", async () => {
    const { exec, release } = held();
    const { pulls, remembered } = setup({ hits: [], nodes: {} }, { exec });
    const dest = join(root, "e");
    await pulls.clone("o/e", dest);
    mkdirSync(dest, { recursive: true });
    await expect(pulls.clone("o/e", dest)).rejects.toThrow(/already cloning/);
    expect(remembered).toEqual([]);
    release();
    await pulls.cloning;
    expect(remembered).toEqual([["o/e", dest]]);
  });

  it("names the repos being cloned by folder", async () => {
    const { exec, release } = held();
    const { pulls } = setup({ hits: [], nodes: {} }, { exec });
    const dest = join(root, "f");
    await pulls.clone("o/f", dest);
    expect(pulls.isCloning(dest)).toBe(true);
    expect(pulls.isCloning(join(dest, "sub"))).toBe(true);
    expect(pulls.isCloning(join(root, "other"))).toBe(false);
    release();
    await pulls.cloning;
    expect(pulls.isCloning(dest)).toBe(false);
  });
});

describe("GitHubPulls.clone: two at once", () => {
  it("takes one of two clones asked for the same folder at the same time", async () => {
    let land = () => {};
    const held = new Promise<void>((resolve) => (land = resolve));
    const ran: string[][] = [];
    // git takes a while, as it does: the first clone is still running when the second has looked.
    const { pulls } = setup({ hits: [], nodes: {} }, { exec: async (_command, args) => (ran.push(args), await held, { code: 0, stdout: "", stderr: "" }) });
    const dest = join(tmpdir(), `luna-race-${process.pid}-${Date.now()}`);
    const got = await Promise.allSettled([pulls.clone("o/b", dest), pulls.clone("o/b", dest)]);
    land();
    await pulls.cloning;
    expect(got.map((r) => r.status).sort()).toEqual(["fulfilled", "rejected"]);
    expect(ran.filter((c) => c.includes("clone"))).toHaveLength(1);
    expect(pulls.snapshot.clones).toMatchObject([{ dest, state: "done" }]);
  });
});

describe("GitHubPulls.close: only your own", () => {
  it("refuses someone else's PR, as its menu does", async () => {
    const { pulls, calls } = setup({ hits: [hit(1)], nodes: { 1: node(1, { author: { login: "them" } }) } });
    const snapshot = await pulls.pollOnce();
    expect(snapshot.prs[0]!.actions.find((a) => a.action === "close")!.reason).toBe("closing is for your own PRs");
    await expect(pulls.close("o/a", 1)).rejects.toThrow(NotYoursError);
    await expect(pulls.close("o/a", 1)).rejects.toThrow(/closing is for your own PRs/);
    expect(calls.filter((c) => c[0] === "close")).toEqual([]);
  });
});

describe("GitHubPulls.pollAllOnce: your PR with more threads than the bulk read lists", () => {
  it("reads that one on its own, which pages them all, and no one else's", async () => {
    const cut = { totalCount: 60, nodes: [{ isResolved: true }] };
    const w: World = { hits: [], reachable: [hit(1), hit(4)], nodes: { 1: node(1, { reviewThreads: cut }), 4: node(4, { reviewThreads: cut, author: { login: "them" } }) } };
    const { pulls, calls } = setup(w);
    await pulls.pollAllOnce();
    expect(factsCalls(calls)).toEqual(["o/a#1"]);
  });
});

describe("GitHubPulls: what the inbox says out loud", () => {
  const rollup = (state: "SUCCESS" | "FAILURE" | "PENDING") => ({
    nodes: [{ commit: { oid: "h1", statusCheckRollup: { state, contexts: { nodes: [{ __typename: "CheckRun", name: "lint", status: state === "PENDING" ? "IN_PROGRESS" : "COMPLETED", conclusion: state === "PENDING" ? null : state, detailsUrl: null }] } } } }],
  });
  const theirs = { author: { login: "them" }, reviewRequests: { nodes: [{ requestedReviewer: { login: "me" } }] } };
  /** An inbox whose clock moves, with what it said, poll by poll. */
  function listening(world: World) {
    const said: string[] = [];
    let at = Date.parse("2026-11-27T10:00:00Z");
    let moved = 0;
    const got = setup(world, { publishActivity: (a) => void said.push(...a.map((x) => `${x.kind} ${x.number}`)), now: () => new Date((at += 60_000)) });
    /** Polls with every PR's `updatedAt` moved on, so its facts are read again. */
    const poll = () => {
      world.hits = world.hits.map((h) => ({ ...h, updatedAt: new Date(Date.parse("2026-11-27T09:00:00Z") + ++moved * 1000).toISOString() }));
      return got.pulls.pollOnce();
    };
    return { ...got, said, poll };
  }

  it("announces nothing when the first poll after a restart failed", async () => {
    const world: World = { hits: [hit(1)], nodes: { 1: node(1, theirs) }, searchError: "boom (500)" };
    const { said, poll } = listening(world);
    await poll();
    world.searchError = undefined;
    await poll();
    expect(said).toEqual([]);
  });

  it("compares with the last poll that succeeded, not with a failed one", async () => {
    const world: World = { hits: [hit(1)], nodes: { 1: node(1, theirs) } };
    const { said, poll } = listening(world);
    await poll();
    world.searchError = "boom (500)";
    await poll();
    world.searchError = undefined;
    world.hits = [hit(1), hit(2)];
    world.nodes[2] = node(2, theirs);
    await poll();
    expect(said).toEqual(["review_requested 2"]);
  });

  it("keeps a PR whose read fails, and does not announce it again when it reads", async () => {
    const world: World = { hits: [hit(1), hit(2)], nodes: { 1: node(1, theirs), 2: node(2, theirs) } };
    const { said, poll } = listening(world);
    await poll();
    world.factsErrors = { 2: "boom (502)" };
    const failed = await poll();
    expect(failed.prs.map((p) => p.number)).toEqual([1, 2]);
    expect(failed.error).toBeNull();
    world.factsErrors = {};
    await poll();
    expect(said).toEqual([]);
  });

  it("does not announce a PR that could not be read on the first poll as news", async () => {
    const world: World = { hits: [hit(1)], nodes: { 1: node(1, theirs) }, factsErrors: { 1: "boom (502)" } };
    const { said, poll } = listening(world);
    expect((await poll()).prs).toEqual([]);
    await poll();
    world.factsErrors = {};
    expect((await poll()).prs.map((p) => p.number)).toEqual([1]);
    expect(said).toEqual([]);
  });

  it("announces a review newly asked of you once it reads, though its first read failed", async () => {
    const world: World = { hits: [hit(1)], nodes: { 1: node(1, theirs), 2: node(2, theirs) } };
    const { said, poll } = listening(world);
    await poll();
    world.hits = [hit(1), hit(2)];
    world.factsErrors = { 2: "boom (502)" };
    await poll();
    await poll();
    expect(said).toEqual([]);
    world.factsErrors = {};
    await poll();
    await poll();
    expect(said).toEqual(["review_requested 2"]);
  });

  it("keeps a PR ready to merge while GitHub works out mergeability on the same head", async () => {
    const ready = { mergeStateStatus: "CLEAN", commits: rollup("SUCCESS") };
    const world: World = { hits: [hit(1)], nodes: { 1: node(1, { ...ready, mergeStateStatus: "BLOCKED", mergeable: "MERGEABLE" }) } };
    const { said, poll } = listening(world);
    await poll();
    world.nodes[1] = node(1, ready);
    await poll();
    world.nodes[1] = node(1, { ...ready, mergeStateStatus: "UNKNOWN", mergeable: "UNKNOWN" });
    for (let i = 0; i < 2; i++) {
      const unsure = await poll();
      expect(unsure.prs[0]!.split).toBe("ready_to_merge");
      expect(unsure.digest).toBe("1 is ready to merge");
    }
    world.nodes[1] = node(1, ready);
    await poll();
    expect(said).toEqual(["ready_to_merge 1"]);
    // A new head is a new question: nothing is carried over to it.
    world.nodes[1] = node(1, { mergeStateStatus: "UNKNOWN", mergeable: "UNKNOWN", commits: { nodes: [{ commit: { oid: "h2", statusCheckRollup: null } }] } });
    expect((await poll()).prs[0]!.split).toBe("mine");
  });

  it("says checks passed after failure then pending then success, and failed only once across a retry", async () => {
    const at = (state: "SUCCESS" | "FAILURE" | "PENDING") => node(1, { reviewDecision: "REVIEW_REQUIRED", commits: rollup(state) });
    const world: World = { hits: [hit(1)], nodes: { 1: at("SUCCESS") } };
    const { said, poll } = listening(world);
    await poll();
    for (const state of ["FAILURE", "PENDING", "FAILURE", "PENDING", "SUCCESS", "SUCCESS", "PENDING", "SUCCESS"] as const) {
      world.nodes[1] = at(state);
      await poll();
    }
    expect(said).toEqual(["checks_failed 1", "checks_passed 1"]);
  });
});

describe("GitHubPulls.taskChanged: a PR's task moved", () => {
  const world = (): World => ({ hits: [hit(1)], reachable: [hit(1), hit(4)], nodes: { 1: node(1), 4: node(4) } });
  /** Tasks by PR number, changeable under the poller. */
  function withTasks() {
    const tasks = new Map<number, { id: string; state: string; route: "ci_fix" | "review" }>();
    const got = setup(world(), { findTask: async (_repo, number) => tasks.get(number) ?? null });
    return { ...got, tasks };
  }
  const github = (repo: string, number: number) => ({ repo, number });

  it("republishes both lists with the PR's task and actions worked out again, asking GitHub nothing", async () => {
    const { pulls, tasks, published, publishedAll, calls } = withTasks();
    await pulls.pollOnce();
    await pulls.pollAllOnce();
    const asked = calls.length;
    const polledAt = pulls.snapshot.polledAt;

    tasks.set(1, { id: "t1", state: "reviewing", route: "review" });
    await pulls.taskChanged({ id: "t1", pr: github("O/A", 1) });
    for (const list of [published.at(-1)!, publishedAll.at(-1)!]) {
      const pr = list.prs.find((p) => p.number === 1)!;
      expect(pr.task).toEqual({ id: "t1", state: "reviewing", route: "review" });
      expect(pr.actions.find((a) => a.action === "close")!.reason).toBe("a task is already running for it");
    }
    expect(pulls.snapshot.polledAt).toBe(polledAt);

    // Deleted: only its id is left to know it by.
    tasks.delete(1);
    await pulls.taskChanged({ id: "t1" });
    expect(published.at(-1)!.prs[0]!.task).toBeNull();
    expect(publishedAll.at(-1)!.prs.find((p) => p.number === 1)!.task).toBeNull();
    expect(calls).toHaveLength(asked);
  });

  it("publishes nothing for a task that changes nothing on a list", async () => {
    const { pulls, published } = withTasks();
    await pulls.pollOnce();
    await pulls.taskChanged({ id: "other", pr: github("o/z", 9) });
    await pulls.taskChanged({ id: "t1", pr: github("o/a", 1) });
    expect(published).toHaveLength(1);
  });

  it("is not lost under a poll that had already looked the task up", async () => {
    const tasks = new Map<number, { id: string; state: string; route: "review" }>();
    let release = () => {};
    let hold: Promise<void> | undefined;
    const looked: number[] = [];
    const { pulls } = setup(world(), {
      findTask: async (_repo, number) => {
        const found = tasks.get(number) ?? null;
        looked.push(number);
        if (hold && number === 1) await hold;
        return found;
      },
    });
    await pulls.pollOnce();
    hold = new Promise<void>((resolve) => (release = resolve));
    const polling = pulls.pollOnce();
    while (looked.filter((n) => n === 1).length < 2) await new Promise((resolve) => setTimeout(resolve, 1));
    hold = undefined;
    tasks.set(1, { id: "t1", state: "reviewing", route: "review" });
    const changed = pulls.taskChanged({ id: "t1", pr: github("o/a", 1) });
    release();
    await polling;
    await changed;
    expect(pulls.snapshot.prs[0]!.task).toMatchObject({ id: "t1" });
  });
});

describe("taskChangeOf: the stream messages the inbox follows", () => {
  it("names a PR task's PR, a deleted task's id, and nothing else", () => {
    const task = { id: "t1", source: { kind: "github_pr", repo: "o/a", number: 4 } };
    expect(taskChangeOf({ type: "task.updated", task, seq: 1 } as never)).toEqual({ id: "t1", pr: { repo: "o/a", number: 4 } });
    expect(taskChangeOf({ type: "task.deleted", id: "t1", seq: 2 })).toEqual({ id: "t1" });
    expect(taskChangeOf({ type: "task.updated", task: { id: "t2", source: null }, seq: 3 } as never)).toBeNull();
    expect(taskChangeOf({ type: "github.activity", activity: [] })).toBeNull();
  });
});
