import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { GitHubError, RepositoryMovedError } from "@hardness/application/shared";
import { refusedBeforeSending } from "@hardness/application/ops";
import { createGitHub } from "../octokit.ts";

// Nothing here reaches the network: a call that missed the fake wire fails.
beforeEach(() => void vi.stubGlobal("fetch", () => Promise.reject(new Error("the network was asked"))));
afterEach(() => void vi.unstubAllGlobals());

const API = "https://api.github.com";
interface Call {
  url: string;
  method: string;
  token: string | null;
}
// Octokit queues the writes of one token about a second apart: each wire gets a token of its own, so the tests do not wait on each other.
let tokens = 0;
/** GitHub's wire, faked: what it answers by url, and every request it got with the token it carried. */
function wire(answer: (url: string, method: string) => { status: number; location?: string; body?: unknown }) {
  const token = `secret-token-${++tokens}`;
  const calls: Call[] = [];
  const followed: string[] = [];
  const doFetch = vi.fn(async (input: unknown, init: RequestInit = {}) => {
    const url = String(input);
    const method = (init.method ?? "GET").toUpperCase();
    calls.push({ url, method, token: new Headers(init.headers).get("authorization") });
    // Nothing may be followed by the platform: the token's way is the adapter's to decide.
    if (init.redirect !== "manual") followed.push(url);
    const { status, location, body } = answer(url, method);
    return new Response(status === 204 ? null : JSON.stringify(body ?? {}), { status, headers: { "content-type": "application/json", ...(location ? { location } : {}) } });
  });
  return { github: createGitHub(token, doFetch as unknown as typeof fetch), calls, followed, token };
}
/** A renamed private repository: its old name redirects on the same host, and the new address is not there without the token. */
const renamed = (status = 301) => wire((url) => (url.includes("/repos/o/old") ? { status, location: `${API}/repositories/42/x`, body: { message: "Moved Permanently" } } : { status: 404, body: { message: "Not Found" } }));

const READS: Array<[string, (g: ReturnType<typeof createGitHub>) => Promise<unknown>]> = [
  ["fileAtRef", (g) => g.fileAtRef("o/old", "main", "CODEOWNERS")],
  ["branchHead", (g) => g.branchHead("o/old", "main")],
  ["latestRelease", (g) => g.latestRelease("o/old")],
  ["dependabotAlerts", (g) => g.dependabotAlerts("o/old")],
  ["adminsEnforced", (g) => g.adminsEnforced("o/old", "main")],
  ["rulesetBypassActors", (g) => g.rulesetBypassActors("o/old")],
  ["prMerged", (g) => g.prMerged("o/old", 1)],
  ["prFiles", (g) => g.prFiles("o/old", 1)],
  ["findPr", (g) => g.findPr("o/old", "b")],
  ["listReadyIssues", (g) => g.listReadyIssues("o/old", "ready")],
];
const WRITES: Array<[string, (g: ReturnType<typeof createGitHub>) => Promise<unknown>]> = [
  ["deleteBranch", (g) => g.deleteBranch("o/old", "feat/x")],
  ["commentOnIssue", (g) => g.commentOnIssue("o/old", 1, "hi")],
  ["mergePr", (g) => g.mergePr("o/old", 1)],
  ["closePr", (g) => g.closePr("o/old", 1)],
  ["updateComment", (g) => g.updateComment("o/old", 1, "hi")],
];

describe("a repository that moved (a redirect on GitHub's own host)", () => {
  it.each([...READS, ...WRITES])("%s fails as moved: not as absent, and nothing is asked of the new address", async (_name, run) => {
    const { github, calls, followed } = renamed();
    const error = await run(github).then(
      (value) => `answered ${JSON.stringify(value)}`,
      (e: unknown) => e,
    );
    expect(error).toBeInstanceOf(RepositoryMovedError);
    expect((error as Error).message).toMatch(/repository moved/);
    expect(calls.map((c) => c.url).filter((u) => u.includes("/repositories/"))).toEqual([]);
    expect(followed).toEqual([]);
  });

  it.each([301, 302, 307, 308])("says so for a %i alike", async (status) => {
    await expect(renamed(status).github.fileAtRef("o/old", "main", "x")).rejects.toBeInstanceOf(RepositoryMovedError);
  });

  it("asks once: it is not tried again", async () => {
    const { github, calls } = renamed();
    await expect(github.latestRelease("o/old")).rejects.toBeInstanceOf(RepositoryMovedError);
    expect(calls).toHaveLength(1);
  });

  it("is a GitHubError of its own, and nothing was sent: a key stays free", async () => {
    const error = await renamed().github.commentOnIssue("o/old", 1, "hi").catch((e: unknown) => e);
    expect(error).toBeInstanceOf(GitHubError);
    expect((error as GitHubError).status).toBeUndefined();
    expect(refusedBeforeSending(error)).toBe(true);
  });
});

describe("what still works", () => {
  it("follows a read whose file is elsewhere, with no token there", async () => {
    const { github, calls, token } = wire((url) =>
      url.includes("/jobs?") ? { status: 200, body: { jobs: [{ id: 9, name: "unit", conclusion: "failure" }] } } : url.endsWith("/jobs/9/logs") ? { status: 302, location: "https://logs.blob.example/x" } : { status: 200, body: "the log" },
    );
    expect(await github.failedRunLog("o/a", "5")).toContain("== unit ==");
    expect(calls.at(-1)).toEqual({ url: "https://logs.blob.example/x", method: "GET", token: null });
    expect(calls[0]!.token).toContain(token);
  });

  it("never sends a write to another host, and says it was not followed", async () => {
    const { github, calls } = wire(() => ({ status: 307, location: "https://elsewhere.example/x" }));
    await expect(github.commentOnIssue("o/a", 1, "hi")).rejects.toThrow(/redirect/);
    expect(calls).toHaveLength(1);
  });

  it("does not follow to plain http", async () => {
    const { github, calls } = wire(() => ({ status: 302, location: "http://logs.example/x" }));
    await expect(github.fileAtRef("o/a", "main", "x")).rejects.toThrow(/https/);
    expect(calls).toHaveLength(1);
  });

  it("deletes a branch, and takes one that is already gone as done", async () => {
    await expect(wire(() => ({ status: 204 })).github.deleteBranch("o/a", "b")).resolves.toBeUndefined();
    await expect(wire(() => ({ status: 422, body: { message: "Reference does not exist" } })).github.deleteBranch("o/a", "b")).resolves.toBeUndefined();
  });

  it("does not take any other 422 for a branch that is gone", async () => {
    await expect(wire(() => ({ status: 422, body: { message: "api.github.com answered a redirect, which is not followed with a credential" } })).github.deleteBranch("o/a", "b")).rejects.toThrow(GitHubError);
  });

  it("is absent only when GitHub says so on the repository's own address", async () => {
    expect(await wire(() => ({ status: 404, body: { message: "Not Found" } })).github.fileAtRef("o/a", "main", "x")).toBeNull();
  });
});
