import type { PrActivity, PrSnapshot } from "@hardness/contracts";
import { describe, expect, it, vi } from "vitest";

import { NO_PICKS, type Picks, routeOf } from "@hardness/domain/github";
import { type FakeGitHub, fakeGitHub } from "@hardness/testing/github";
import { type ConnectedAccount, envAccounts, memoryPicks } from "../github-accounts.ts";
import { GitHubError, NoAccountError } from "@application/shared/github.ts";
import { GitHubPulls } from "../pulls.ts";
import { RoutedGitHub } from "../routed-github.ts";

const node = (repo: string, number: number, over: Record<string, unknown> = {}) => ({
  number,
  title: `PR ${number}`,
  url: `https://github.com/${repo}/pull/${number}`,
  isDraft: false,
  updatedAt: "t",
  baseRefName: "main",
  headRefName: `feat/${number}`,
  author: { login: "someone" },
  headRepository: { nameWithOwner: repo },
  reviewDecision: "APPROVED",
  mergeable: "MERGEABLE",
  reviewRequests: { nodes: [] },
  reviewThreads: { nodes: [] },
  commits: { nodes: [{ commit: { statusCheckRollup: { state: "SUCCESS", contexts: { nodes: [{ __typename: "CheckRun", name: "build", status: "COMPLETED", conclusion: "SUCCESS", detailsUrl: null }] } } } }] },
  ...over,
});
const by = (login: string) => ({ author: { login } });
const asks = (login: string) => ({ reviewRequests: { nodes: [{ requestedReviewer: { login } }] } });

/** One account's GitHub: the PRs it sees, and what it fails with. */
interface Sees {
  prs: Array<{ repo: string; node: ReturnType<typeof node> }>;
  error?: GitHubError;
  factsError?: GitHubError;
}
const pr = (repo: string, number: number, over: Record<string, unknown> = {}) => ({ repo, node: node(repo, number, over) });

function world(seen: Record<string, Sees>, given: { picks?: Picks; activity?: PrActivity[][] } = {}) {
  let at = Date.parse("2026-12-01T10:00:00Z");
  const state = { picks: given.picks ?? NO_PICKS, gone: new Set<string>() };
  const clients = new Map<string, FakeGitHub>();
  for (const [id, sees] of Object.entries(seen)) {
    const refuse = () => {
      if (sees.error) throw sees.error;
    };
    clients.set(
      id,
      fakeGitHub({
        viewer: async () => (refuse(), { login: id, teams: [] }),
        searchMyPrs: async () => (refuse(), sees.prs.map((p) => ({ repo: p.repo, number: p.node.number, updatedAt: String(at) }))),
        listOpenPrs: async () => (refuse(), { prs: sees.prs.map((p) => ({ repo: p.repo, node: p.node as never })), capped: [], calls: 1 }),
        prFacts: async (repo, number) => {
          refuse();
          if (sees.factsError) throw sees.factsError;
          return (sees.prs.find((p) => p.repo === repo && p.node.number === number)?.node ?? null) as never;
        },
      }),
    );
  }
  const ids = () => [...clients.keys()].filter((id) => !state.gone.has(id));
  const accounts = async (): Promise<ConnectedAccount[]> => ids().map((id) => ({ id, host: "github.com", login: id, github: clients.get(id)! }));
  const published: PrSnapshot[] = [];
  const pulls = new GitHubPulls({ process: { exec: async () => ({ code: 0, stdout: "", stderr: "" }) },
    github: fakeGitHub({ mergePr: async () => Promise.reject(new NoAccountError("no GitHub account is chosen")) }),
    accounts,
    routing: async () => (target) => routeOf(target, ids(), state.picks),
    intervalMs: 60_000,
    allIntervalMs: 600_000,
    resolveRepo: async () => "/r",
    findTask: async () => null,
    publish: (s) => void published.push(s),
    publishAll: () => {},
    publishActivity: (a) => void given.activity?.push(a),
    now: () => new Date(at),
  });
  return { pulls, clients, state, published, seen, pass: (ms: number) => void (at += ms) };
}

const row = (s: PrSnapshot) => s.prs.map((p) => [`${p.repo}#${p.number}`, p.account, p.mine, p.reviewRequested]);
const FEEDS = [["inbox", (p: GitHubPulls) => p.pollOnce()], ["all", (p: GitHubPulls) => p.pollAllOnce()]] as const;

describe.each(FEEDS)("the %s over several accounts", (_feed, poll) => {
  it("lists each account's PRs once, as the account chosen for the repository reads them", async () => {
    const shared = pr("acme/web", 1, { ...by("work"), ...asks("home") });
    const { pulls } = world({ home: { prs: [shared, pr("me/dots", 2, by("home"))] }, work: { prs: [shared, pr("acme/api", 3, asks("work"))] } }, { picks: { owners: { "github.com/acme": "work", "github.com/me": "home" }, repos: {} } });
    const snapshot = await poll(pulls);
    expect(row(snapshot)).toEqual([
      ["acme/web#1", "work", true, false],
      ["me/dots#2", "home", true, false],
      ["acme/api#3", "work", false, true],
    ]);
    expect(snapshot.prs.every((p) => p.host === "github.com")).toBe(true);
    expect(snapshot).toMatchObject({ error: null, accounts: [{ id: "home", error: null, polledAt: "2026-12-01T10:00:00.000Z" }, { id: "work", error: null, polledAt: "2026-12-01T10:00:00.000Z" }] });
    expect(snapshot.prs[0]!.actions.find((a) => a.action === "merge")).toMatchObject({ allowed: true, reason: null });
  });

  it("leaves out what only another account than the chosen one sees", async () => {
    const { pulls } = world({ home: { prs: [pr("acme/web", 1, by("home"))] }, work: { prs: [] } }, { picks: { owners: {}, repos: { "github.com/acme/web": "work" } } });
    expect(row(await poll(pulls))).toEqual([]);
  });

  it("with none chosen: no account when several see it, the one reader when one does, and every action off with the reason", async () => {
    const shared = pr("acme/web", 1, { ...by("work"), ...asks("home") });
    const { pulls } = world({ home: { prs: [shared] }, work: { prs: [shared, pr("acme/api", 2)] } });
    const snapshot = await poll(pulls);
    expect(row(snapshot)).toEqual([
      ["acme/web#1", null, true, true],
      ["acme/api#2", "work", false, false],
    ]);
    for (const p of snapshot.prs) for (const a of p.actions) expect(a).toMatchObject({ allowed: false, needsClone: false, reason: expect.stringMatching(/^no GitHub account is chosen for acme\//) });
  });

  it("keeps a failing account's PRs as last read, with its own error, and reads the others", async () => {
    const w = world({ home: { prs: [pr("me/dots", 1, by("home"))] }, work: { prs: [pr("acme/web", 2, by("work"))] } }, { picks: { owners: { "github.com/acme": "work", "github.com/me": "home" }, repos: {} } });
    await poll(w.pulls);
    w.seen.home!.error = new GitHubError("Bad credentials", 401);
    w.seen.work!.prs.push(pr("acme/web", 3, by("work")));
    w.pass(60_000);
    const snapshot = await poll(w.pulls);
    expect(row(snapshot).map(([k]) => k).sort()).toEqual(["acme/web#2", "acme/web#3", "me/dots#1"]);
    expect(snapshot.error).toBeNull();
    expect(snapshot.accounts).toEqual([{ id: "home", error: "Bad credentials", polledAt: "2026-12-01T10:00:00.000Z" }, { id: "work", error: null, polledAt: "2026-12-01T10:01:00.000Z" }]);
    expect(row(snapshot).find(([k]) => k === "me/dots#1")).toEqual(["me/dots#1", "home", true, false]);
  });

  it("keeps saying no account is chosen while one of the accounts that see a PR fails", async () => {
    const shared = pr("acme/web", 1, { ...by("work"), ...asks("home") });
    const w = world({ home: { prs: [shared] }, work: { prs: [shared] } });
    await poll(w.pulls);
    w.seen.home!.error = new GitHubError("Bad credentials", 401);
    expect(row(await poll(w.pulls))).toEqual([["acme/web#1", null, true, true]]);
  });

  it("fails as a whole only when every account does, and keeps the list", async () => {
    const w = world({ home: { prs: [pr("me/dots", 1, by("home"))] }, work: { prs: [] } });
    await poll(w.pulls);
    w.seen.home!.error = new GitHubError("Bad credentials", 401);
    w.seen.work!.error = new GitHubError("boom (502)", 502);
    const snapshot = await poll(w.pulls);
    expect(snapshot.error).toContain("Bad credentials");
    expect(snapshot.error).toContain("boom (502)");
    expect(row(snapshot)).toHaveLength(1);
    expect(snapshot.accounts!.map((a) => a.error)).toEqual(["Bad credentials", "boom (502)"]);
  });

  it("lets a rate-limited account rest while the others go on, then asks it again", async () => {
    const w = world({ home: { prs: [] }, work: { prs: [pr("acme/web", 1)] } });
    w.seen.home!.error = new GitHubError("API rate limit exceeded", 403);
    const asked = () => w.clients.get("home")!.calls.length;
    await poll(w.pulls);
    expect([w.pulls.nextDelayMs, w.pulls.allNextDelayMs]).toEqual([60_000, 600_000]);
    const before = asked();
    w.pass(60_000);
    const resting = await poll(w.pulls);
    expect(asked()).toBe(before);
    expect(resting.accounts![0]!.error).toContain("rate limit");
    w.pass(5 * 60_000);
    delete w.seen.home!.error;
    expect((await poll(w.pulls)).accounts![0]!.error).toBeNull();
  });

  it("forgets an account that was removed, and the PRs only it saw", async () => {
    const w = world({ home: { prs: [pr("me/dots", 1)] }, work: { prs: [pr("acme/web", 2)] } });
    await poll(w.pulls);
    w.state.gone.add("home");
    const snapshot = await poll(w.pulls);
    expect(row(snapshot).map(([k, account]) => [k, account])).toEqual([["acme/web#2", "work"]]);
    expect(snapshot.accounts!.map((a) => a.id)).toEqual(["work"]);
    expect(snapshot.prs[0]!.actions.some((a) => a.reason?.includes("account"))).toBe(false);
  });
});

describe("the inbox over several accounts", () => {
  it("reads a PR's facts once, as one account, and a spent budget on them fails that account alone", async () => {
    const shared = pr("acme/web", 1, by("work"));
    const w = world({ home: { prs: [shared, pr("me/dots", 2, by("home"))] }, work: { prs: [shared] } }, { picks: { owners: { "github.com/acme": "work", "github.com/me": "home" }, repos: {} } });
    await w.pulls.pollOnce();
    expect(w.clients.get("home")!.calls.filter((c) => c[0] === "prFacts").map((c) => c[1])).toEqual(["me/dots"]);
    w.seen.home!.factsError = new GitHubError("API rate limit exceeded", 403);
    w.pass(31 * 60_000);
    const snapshot = await w.pulls.pollOnce();
    expect(row(snapshot).map(([k]) => k).sort()).toEqual(["acme/web#1", "me/dots#2"]);
    expect(snapshot.error).toBeNull();
    expect(snapshot.accounts!.map((a) => a.error)).toEqual([expect.stringContaining("rate limit"), null]);
  });

  it("publishes when an account starts failing or comes back, and not again while nothing changes", async () => {
    const w = world({ home: { prs: [] }, work: { prs: [] } });
    await w.pulls.pollOnce();
    const first = w.published.length;
    w.seen.home!.error = new GitHubError("Bad credentials", 401);
    await w.pulls.pollOnce();
    w.pass(60_000);
    await w.pulls.pollOnce();
    expect(w.published).toHaveLength(first + 1);
    delete w.seen.home!.error;
    await w.pulls.pollOnce();
    expect(w.published).toHaveLength(first + 2);
  });

  it("says nothing of the PRs a newly added account brings, and speaks of what changes after", async () => {
    const activity: PrActivity[][] = [];
    const w = world({ home: { prs: [] }, work: { prs: [pr("acme/web", 1, asks("work"))] } }, { activity });
    w.state.gone.add("work");
    await w.pulls.pollOnce();
    w.state.gone.delete("work");
    w.pass(60_000);
    await w.pulls.pollOnce();
    expect(activity).toEqual([]);
    w.seen.work!.prs.push(pr("acme/web", 2, asks("work")));
    w.pass(60_000);
    await w.pulls.pollOnce();
    expect(activity.flat().map((a) => [a.kind, a.number])).toEqual([["review_requested", 2]]);
  });

  it("works the actions out again once an account is chosen", async () => {
    const w = world({ home: { prs: [] }, work: { prs: [pr("acme/web", 1, by("work"))] } });
    await w.pulls.pollOnce();
    expect(w.pulls.snapshot.prs[0]!.actions.find((a) => a.action === "merge")!.allowed).toBe(false);
    w.state.picks = { owners: { "github.com/acme": "work" }, repos: {} };
    await w.pulls.accountsChanged();
    expect(w.pulls.snapshot.prs[0]!.actions.find((a) => a.action === "merge")!.allowed).toBe(true);
  });

  it("refuses a merge of a PR no account is chosen for, though its own state says ready", async () => {
    const w = world({ home: { prs: [] }, work: { prs: [pr("acme/web", 1, by("work"))] } });
    await w.pulls.pollOnce();
    await expect(w.pulls.merge("acme/web", 1)).rejects.toBeInstanceOf(NoAccountError);
  });

  it("with no account at all says the machine has no token", async () => {
    const w = world({});
    expect((await w.pulls.pollOnce()).error).toMatch(/unexpected github.searchMyPrs/);
  });
});

describe("a poller that is stopped and started again", () => {
  it("polls again, in one line of polls", async () => {
    vi.useFakeTimers();
    try {
      const w = world({ home: { prs: [] } });
      const polls = () => w.clients.get("home")!.calls.filter((c) => c[0] === "searchMyPrs").length;
      w.pulls.start();
      w.pulls.stop();
      w.pulls.start();
      await vi.advanceTimersByTimeAsync(0);
      const first = polls();
      await vi.advanceTimersByTimeAsync(60_000);
      expect(polls()).toBe(first + 1);
      w.pulls.stop();
      await vi.advanceTimersByTimeAsync(600_000);
      expect(polls()).toBe(first + 1);
    } finally {
      vi.useRealTimers();
    }
  });
});

describe("one account, the environment's", () => {
  it("lists through RoutedGitHub exactly what the bare client listed", async () => {
    const prs = [pr("acme/web", 1, by("me")), pr("acme/api", 2, asks("me")), pr("x/y", 3)];
    const client = () =>
      fakeGitHub({
        viewer: async () => ({ login: "me", teams: [] }),
        searchMyPrs: async () => prs.map((p) => ({ repo: p.repo, number: p.node.number, updatedAt: "t" })),
        listOpenPrs: async () => ({ prs: prs.map((p) => ({ repo: p.repo, node: p.node as never })), capped: [], calls: 1 }),
        prFacts: async (_repo, number) => prs.find((p) => p.node.number === number)!.node as never,
        mergePr: async () => ({ merged: true as const, sha: null }),
      });
    const options = { intervalMs: 1, allIntervalMs: 1, resolveRepo: async () => "/r", findTask: async () => null, publish: () => {}, publishAll: () => {}, now: () => new Date("2026-12-01T10:00:00Z") };
    const bare = client();
    const behind = client();
    const routed = new RoutedGitHub({ store: envAccounts("tok"), picks: memoryPicks(), connect: () => behind });
    const before = new GitHubPulls({ process: { exec: async () => ({ code: 0, stdout: "", stderr: "" }) }, ...options, github: bare });
    const after = new GitHubPulls({ process: { exec: async () => ({ code: 0, stdout: "", stderr: "" }) }, ...options, github: routed.github, accounts: () => routed.accounts(), routing: () => routed.routing() });
    expect(await after.pollOnce()).toEqual(await before.pollOnce());
    expect(await after.pollAllOnce()).toEqual(await before.pollAllOnce());
    await before.merge("acme/web", 1);
    await after.merge("acme/web", 1);
    expect(behind.calls).toEqual(bare.calls);
  });
});

describe("the poller's clients, one set for each poll", () => {
  it("do not ask GitHub who the account is again at the next poll, and send nothing once their pass has ended", async () => {
    let viewers = 0;
    const alive: Array<(() => boolean) | undefined> = [];
    const connect = (_token: string, isAlive?: () => boolean) => {
      alive.push(isAlive);
      return fakeGitHub({ viewer: async () => (viewers++, { login: "me", teams: [] }), searchMyPrs: async () => [], listOpenPrs: async () => ({ prs: [], capped: [], calls: 1 }) });
    };
    const routed = new RoutedGitHub({ store: envAccounts("tok"), picks: memoryPicks(), connect });
    const pulls = new GitHubPulls({ process: { exec: async () => ({ code: 0, stdout: "", stderr: "" }) }, github: routed.github, accounts: (pass) => routed.accounts(pass), routing: () => routed.routing(), intervalMs: 60_000, allIntervalMs: 600_000, resolveRepo: async () => "/r", findTask: async () => null, publish: () => {}, publishAll: () => {} });
    await pulls.pollOnce();
    await pulls.pollOnce();
    expect(viewers).toBe(1);
    expect(alive.length).toBeGreaterThanOrEqual(2);
    expect(alive.every((isAlive) => isAlive !== undefined)).toBe(true);
    pulls.stop();
    expect(alive.map((isAlive) => isAlive!())).toContain(false);
  });
});
