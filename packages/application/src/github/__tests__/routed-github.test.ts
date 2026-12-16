import { describe, expect, it, vi } from "vitest";

import { type FakeGitHub, fakeGitHub } from "@hardness/testing/github";
import { type GitHub, GitHubError, NoAccountError, noTokenGitHub } from "@application/shared/github.ts";
import type { GitHubAccount } from "../github-accounts.ts";
import { memoryPicks } from "../github-accounts.ts";
import { Fence } from "@application/ops/fence.ts";
import { RoutedGitHub, onePassOf } from "../routed-github.ts";

const account = (id: string, token = `token-${id}`, login: string | null = id): GitHubAccount => ({ id, host: "github.com", login, token: () => token });

/** Two accounts, each with its own fake behind its token. */
function world(accounts: GitHubAccount[], clients: Record<string, FakeGitHub>, picks = memoryPicks()) {
  const list = { accounts };
  const connect = vi.fn((token: string): GitHub => clients[token] ?? fakeGitHub());
  const routed = new RoutedGitHub({ store: { list: () => list.accounts }, picks, connect });
  return { routed, github: routed.github, list, connect, picks };
}

/** Every write of the port, as it would be called for `o/a`. */
const WRITES: Array<[keyof GitHub, unknown[]]> = [
  ["mergePr", ["o/a", 1]],
  ["deleteBranch", ["o/a", "b"]],
  ["enqueuePr", ["o/a", "NODE"]],
  ["closePr", ["o/a", 1]],
  ["postReview", ["o/a", 1, { event: "COMMENT", body: "b", comments: [] }]],
  ["replyToThread", ["o/a", "T1", "b"]],
  ["resolveThread", ["o/a", "T1"]],
  ["commentOnIssue", ["o/a", 1, "b"]],
  ["createIssue", ["o/a", { title: "t", body: "b" }]],
  ["openPr", ["o/a", { title: "t", body: "b", head: "h", draft: false }]],
  ["retargetPr", ["o/a", 1, "main"]],
  ["updatePrBranch", ["o/a", 1, "abc"]],
  ["markPrReady", ["o/a", 1]],
  ["rerunFailedJobs", ["o/a", "5"]],
  ["updatePrBody", ["o/a", 1, "b"]],
  ["updateComment", ["o/a", 1, "b"]],
  ["ensureRelease", ["o/a", "v1", { name: "n", prerelease: true }]],
  ["updateReleaseBody", ["o/a", 1, "b"]],
  ["uploadReleaseAsset", ["o/a", 1, "n", Buffer.from(""), "text/plain"]],
];
const callOf = (github: GitHub, method: keyof GitHub, args: unknown[]) => (github[method] as (...a: unknown[]) => Promise<unknown>)(...args);

describe("RoutedGitHub: each call goes to the repository's account", () => {
  it("lists every write of the port here, so a new one cannot miss the refusal below", () => {
    const READS = ["viewer", "selfLogins", "searchMyPrs", "listOpenPrs", "prFacts", "prDiff", "prFiles", "prComments", "prThreads", "fileAtRef", "prActivity", "prReviews", "reviewRule", "teamMembers", "prMerged", "threadResolved", "threadPr", "listReadyIssues", "issueAssociation", "defaultBranch", "repoPrivate", "branchHead", "prFilePatch", "findPr", "searchIssues", "mergedPrs", "ruleBypasses", "orgMembers", "outsideCollaborators", "orgInvitations", "repoCollaborators", "rulesetBypassActors", "adminsEnforced", "memberActivity", "dependabotAlerts", "codeScanningAlerts", "codeScanningStale", "prChecks", "failedRunLog", "listPrComments", "prHeadSha", "releaseAssets", "latestRelease", "recentReleases"];
    expect([...READS, ...WRITES.map(([m]) => m)].sort()).toEqual(Object.keys(noTokenGitHub()).sort());
    const { github } = world([account("a")], {});
    expect(Object.keys(github).sort()).toEqual(Object.keys(noTokenGitHub()).sort());
  });

  it("sends a call to the picked account and to no other", async () => {
    const [a, b] = [fakeGitHub({ prDiff: async () => "a" }), fakeGitHub({ prDiff: async () => "b" })];
    const w = world([account("a"), account("b")], { "token-a": a, "token-b": b });
    await w.picks.setRepo("github.com", "o", "a", "b");
    expect(await w.github.prDiff("O/A", 1)).toBe("b");
    expect(a.calls).toEqual([]);
  });

  it.each(WRITES)("%s is refused with no_account when none is chosen among several, and no account hears of it", async (method, args) => {
    const [a, b] = [fakeGitHub(), fakeGitHub()];
    const w = world([account("a"), account("b")], { "token-a": a, "token-b": b });
    await expect(callOf(w.github, method, args)).rejects.toBeInstanceOf(NoAccountError);
    expect([...a.calls, ...b.calls]).toEqual([]);
  });

  it.each(WRITES)("%s that its account refuses never falls back to another account", async (method, args) => {
    const refuse = async () => Promise.reject(new GitHubError("Not Found", 404));
    const a = fakeGitHub({ [method]: refuse });
    const b = fakeGitHub();
    const w = world([account("a"), account("b")], { "token-a": a, "token-b": b });
    await w.picks.setOwner("github.com", "o", "a");
    await expect(callOf(w.github, method, args)).rejects.toThrow("Not Found");
    expect(a.calls).toHaveLength(1);
    expect(b.calls).toEqual([]);
  });

  it("refuses a write to a repository whose account is gone, though another account is there", async () => {
    const a = fakeGitHub();
    const w = world([account("a")], { "token-a": a });
    await w.picks.setRepo("github.com", "o", "a", "gone");
    await expect(w.github.commentOnIssue("o/a", 1, "hi")).rejects.toThrow(/not connected/);
    expect(a.calls).toEqual([]);
  });

  it("answers an organisation's calls by its owner's default", async () => {
    const [a, b] = [fakeGitHub(), fakeGitHub({ teamMembers: async () => ["ana"], viewer: async () => ({ login: "b", teams: ["core"] }) })];
    const w = world([account("a"), account("b")], { "token-a": a, "token-b": b });
    await w.picks.setOwner("github.com", "acme", "b");
    expect(await w.github.teamMembers("acme", "core")).toEqual(["ana"]);
    expect(await w.github.viewer("acme")).toEqual({ login: "b", teams: ["core"] });
    await expect(w.github.teamMembers("other", "core")).rejects.toBeInstanceOf(NoAccountError);
  });

  it("says false, not a failure, when a thread's account is not chosen: the reply that follows is what is refused", async () => {
    const w = world([account("a"), account("b")], {});
    expect(await w.github.threadResolved("o/a", "T1")).toBe(false);
  });

  it("never sends another host's account a call", async () => {
    const other: GitHubAccount = { id: "ghe", host: "ghe.acme.dev", login: "x", token: () => "ghe-token" };
    const a = fakeGitHub({ prDiff: async () => "a" });
    const w = world([other, account("a")], { "token-a": a });
    expect(await w.github.prDiff("o/a", 1)).toBe("a");
    expect(w.connect.mock.calls.map((c) => c[0])).toEqual(["token-a"]);
  });
});

describe("RoutedGitHub with one account", () => {
  it("is that account for every repository, with nothing picked", async () => {
    const only = fakeGitHub({ mergePr: async () => ({ merged: true as const, sha: "s" }), viewer: async () => ({ login: "me", teams: [] }) });
    const w = world([account("env-github", "tok", null)], { tok: only });
    expect(await w.github.mergePr("o/a", 1, { sha: "x" })).toEqual({ merged: true, sha: "s" });
    expect(only.calls).toEqual([["mergePr", "o/a", 1, { sha: "x" }]]);
    expect(await w.github.selfLogins()).toEqual(["me"]);
  });

  it("with no account at all, refuses as a machine with no token always did", async () => {
    const w = world([], {});
    await expect(w.github.prDiff("o/a", 1)).rejects.toThrow("no GitHub token: set GITHUB_TOKEN (or GH_TOKEN) for the machine");
    expect(await w.github.defaultBranch("o/a")).toBeNull();
    expect(await w.github.threadResolved("o/a", "T")).toBe(false);
    await expect(w.github.selfLogins()).rejects.toThrow(GitHubError);
  });
});

describe("RoutedGitHub: a swap", () => {
  it("uses a new token from the next call on, and keeps one client while the token stands", async () => {
    let token = "old";
    const [old, fresh] = [fakeGitHub({ prDiff: async () => "old" }), fakeGitHub({ prDiff: async () => "new" })];
    const w = world([{ id: "a", host: "github.com", login: "a", token: () => token }], { old, fresh });
    expect([await w.github.prDiff("o/a", 1), await w.github.prDiff("o/a", 1)]).toEqual(["old", "old"]);
    expect(w.connect).toHaveBeenCalledTimes(1);
    token = "fresh";
    expect(await w.github.prDiff("o/a", 1)).toBe("new");
    expect(w.connect).toHaveBeenCalledTimes(2);
  });

  it("stops being the only account's the moment a second one is added", async () => {
    const w = world([account("a")], { "token-a": fakeGitHub({ closePr: async () => {} }) });
    await w.github.closePr("o/a", 1);
    w.list.accounts = [account("a"), account("b")];
    await expect(w.github.closePr("o/a", 1)).rejects.toBeInstanceOf(NoAccountError);
  });

  it("a token that cannot be read refuses that account alone", async () => {
    const bad: GitHubAccount = { id: "bad", host: "github.com", login: null, token: () => Promise.reject(new Error("the store is locked")) };
    const a = fakeGitHub({ prDiff: async () => "a" });
    const w = world([bad, account("a")], { "token-a": a });
    await w.picks.setOwner("github.com", "o", "a");
    await w.picks.setOwner("github.com", "p", "bad");
    expect(await w.github.prDiff("o/a", 1)).toBe("a");
    await expect(w.github.prDiff("p/a", 1)).rejects.toThrow("the store is locked");
  });
});

describe("RoutedGitHub.selfLogins", () => {
  it("is every account's login: the stored one, else GitHub's answer, asked once per token", async () => {
    const b = fakeGitHub({ viewer: async () => ({ login: "b-login", teams: [] }) });
    const w = world([account("a"), account("b", "token-b", null)], { "token-b": b });
    expect(await w.github.selfLogins()).toEqual(["a", "b-login"]);
    await w.github.selfLogins();
    expect(b.calls.filter((c) => c[0] === "selfLogins")).toHaveLength(1);
  });

  it("is unknown as a whole when one of them cannot be read, and is asked again after", async () => {
    let down = true;
    const b = fakeGitHub({ selfLogins: async () => (down ? Promise.reject(new GitHubError("Bad credentials", 401)) : ["b"]) });
    const w = world([account("a"), account("b", "token-b", null)], { "token-b": b });
    await expect(w.github.selfLogins()).rejects.toThrow("Bad credentials");
    down = false;
    expect(await w.github.selfLogins()).toEqual(["a", "b"]);
  });
});

describe("RoutedGitHub: the lists over every account", () => {
  const hit = (repo: string, number: number) => ({ repo, number, updatedAt: "t" });

  it("merges what each account finds, once each", async () => {
    const a = fakeGitHub({ searchMyPrs: async () => [hit("o/a", 1), hit("o/a", 2)], listOpenPrs: async () => ({ prs: [{ repo: "o/a", node: { number: 1 } as never }], capped: [{ repo: "o/a", open: 900 }], calls: 2 }) });
    const b = fakeGitHub({ searchMyPrs: async () => [hit("O/A", 2), hit("p/b", 3)], listOpenPrs: async () => ({ prs: [{ repo: "o/a", node: { number: 1 } as never }, { repo: "p/b", node: { number: 3 } as never }], capped: [{ repo: "o/a", open: 900 }], calls: 1 }) });
    const w = world([account("a"), account("b")], { "token-a": a, "token-b": b });
    expect((await w.github.searchMyPrs()).map((h) => `${h.repo}#${h.number}`)).toEqual(["o/a#1", "o/a#2", "p/b#3"]);
    const all = await w.github.listOpenPrs();
    expect(all.prs.map((p) => `${p.repo}#${p.node.number}`)).toEqual(["o/a#1", "p/b#3"]);
    expect(all).toMatchObject({ capped: [{ repo: "o/a", open: 900 }], calls: 3 });
  });

  it("answers what the others found when one account fails, and fails only when all do", async () => {
    const bad = fakeGitHub({ searchMyPrs: async () => Promise.reject(new GitHubError("Bad credentials", 401)) });
    const good = fakeGitHub({ searchMyPrs: async () => [hit("o/a", 1)] });
    expect(await world([account("x"), account("y")], { "token-x": bad, "token-y": good }).github.searchMyPrs()).toHaveLength(1);
    await expect(world([account("x"), account("z")], { "token-x": bad, "token-z": bad }).github.searchMyPrs()).rejects.toThrow("Bad credentials");
  });
});

describe("RoutedGitHub.require", () => {
  it("answers the account of a repository, and refuses with no_account when none is chosen or there is none", async () => {
    const w = world([account("a"), account("b")], {});
    await expect(w.routed.require("o/a")).rejects.toBeInstanceOf(NoAccountError);
    await w.picks.setRepo("github.com", "o", "a", "b");
    expect(await w.routed.require("o/a")).toBe("b");
    await expect(world([], {}).routed.require("o/a")).rejects.toBeInstanceOf(NoAccountError);
  });
});

describe("RoutedGitHub for one pass", () => {
  it("gives the pass clients of its own that stop with it, and asks an account's login once for all of them", async () => {
    const alive: Array<(() => boolean) | undefined> = [];
    const asked: string[] = [];
    const routed = new RoutedGitHub({ store: { list: () => [account("a", "t", null)] }, picks: memoryPicks(), connect: (token, live) => (alive.push(live), fakeGitHub({ prDiff: async () => "d", selfLogins: async () => (asked.push(token), ["me"]) })) });
    const fence = new Fence();
    const pass = fence.pass();
    const port = onePassOf(routed.github, pass);
    await port.prDiff("o/a", 1);
    await routed.github.prDiff("o/a", 1);
    expect(alive).toHaveLength(2);
    expect([alive[0]!(), alive[1]]).toEqual([true, undefined]);
    fence.renew();
    expect(alive[0]!()).toBe(false);
    await onePassOf(routed.github, fence.pass()).selfLogins();
    await onePassOf(routed.github, fence.pass()).selfLogins();
    await routed.github.selfLogins();
    expect(asked).toEqual(["t"]);
  });
});

describe("a token GitHub refuses", () => {
  it("is said of its account, by any of its calls, once, and said to be well again by the next call that works", async () => {
    let down = true;
    const said: string[] = [];
    const a = fakeGitHub({ prDiff: async () => (down ? Promise.reject(new GitHubError("Bad credentials", 401)) : "d"), searchMyPrs: async () => Promise.reject(new GitHubError("boom", 502)) });
    const routed = new RoutedGitHub({ store: { list: () => [account("a")] }, picks: memoryPicks(), connect: () => a, refused: (id, message) => void said.push(`${id}: ${message}`), welcome: (id) => void said.push(`${id}: ok`) });
    const [connected] = await routed.accounts();
    await routed.github.prDiff("o/a", 1).catch(() => {});
    await connected!.github.prDiff("o/a", 1).catch(() => {});
    await connected!.github.searchMyPrs().catch(() => {});
    expect(said).toEqual(["a: Bad credentials"]);
    down = false;
    await routed.github.prDiff("o/a", 1);
    await routed.github.prDiff("o/a", 1);
    expect(said).toEqual(["a: Bad credentials", "a: ok"]);
  });
});

describe("the logins of the machine's accounts, after a rename", () => {
  it("are GitHub's own answer, asked again after an hour; the stored login stands in only while GitHub cannot be asked", async () => {
    let at = 0;
    let said: string | Error = "renamed";
    const asked: number[] = [];
    const a = fakeGitHub({ selfLogins: async () => (asked.push(at), said instanceof Error ? Promise.reject(said) : [said]) });
    const routed = new RoutedGitHub({ store: { list: () => [account("a", "t", "old-name")] }, picks: memoryPicks(), connect: () => a, now: () => at });
    expect(await routed.github.selfLogins()).toEqual(["renamed"]);
    at = 30 * 60_000;
    said = "again";
    expect(await routed.github.selfLogins()).toEqual(["renamed"]);
    at = 61 * 60_000;
    expect(await routed.github.selfLogins()).toEqual(["again"]);
    at = 200 * 60_000;
    said = new GitHubError("boom", 502);
    expect(await routed.github.selfLogins()).toEqual(["old-name"]);
    expect(asked).toEqual([0, 61 * 60_000, 200 * 60_000]);
  });
});
