import type { PrSnapshot, PullRequest } from "@hardness/contracts";
import { describe, expect, it } from "vitest";
import { ZodError } from "zod";

import { conformanceOn, responseConformance, violations } from "../../adapters/http/openapi/conformance.ts";
import { BadRequest } from "../../adapters/http/routes/kit.ts";
import { createOpenApiRouter } from "../../adapters/http/openapi/router.ts";
import { type GitHubAccount, memoryPicks } from "../../application/github-accounts.ts";
import { GitHubError } from "../../application/github.ts";
import { RoutedGitHub } from "../../application/routed-github.ts";
import { memorySendOnce } from "../../application/send-once.ts";
import { type FakeGitHub, fakeGitHub } from "../../test/github.ts";
import { githubArea } from "./github.ts";

const account = (id: string, login: string | null = id): GitHubAccount => ({ id, host: "github.com", login, token: () => `token-${id}` });
const SECRET = /token-/;

/** The area's routes on an app of their own, as the foundation mounts them. */
function setup(clients: Record<string, FakeGitHub> = { a: fakeGitHub() }, given: { accounts?: GitHubAccount[]; prs?: PullRequest[]; allPrs?: PullRequest[] } = {}) {
  const accounts = given.accounts ?? Object.keys(clients).map((id) => account(id));
  const picks = memoryPicks();
  const routed = new RoutedGitHub({ store: { list: () => accounts }, picks, connect: (token) => clients[token.replace("token-", "")] ?? fakeGitHub() });
  const inbox: PrSnapshot = { prs: given.prs ?? [], polledAt: null, error: null, accounts: [{ id: "a", error: "Bad credentials", polledAt: "2026-12-01T10:00:00.000Z" }] };
  const told: string[] = [];
  const area = githubArea({
    store: { list: () => accounts },
    picks,
    github: routed.github,
    pulls: { snapshot: inbox, all: { prs: given.allPrs ?? [], polledAt: null, error: null }, loginOf: () => null, accountsChanged: async () => void told.push("changed"), pollOnce: async () => inbox },
    once: memorySendOnce(),
  });
  const app = createOpenApiRouter();
  if (conformanceOn()) app.use(responseConformance(app, (v) => violations.push(v)));
  // A request that does not fit its schema is the app's own 400.
  app.onError((error, c) => area.onError(error, c) ?? c.json({ error: "x", message: error.message }, error instanceof ZodError || error instanceof BadRequest ? 400 : 500));
  app.route("/", area.routes);
  const send = (method: string, path: string, body?: unknown, key: string | null = "k1") =>
    app.request(path, { method, ...(body === undefined ? {} : { body: JSON.stringify(body) }), headers: { ...(body === undefined ? {} : { "content-type": "application/json" }), ...(key === null ? {} : { "idempotency-key": key }) } });
  return { app, area, send, picks, accounts, told, clients };
}
const json = async (res: Response) => ({ status: res.status, body: (await res.json()) as Record<string, unknown> });

describe("GET /github/accounts and the picks", () => {
  it("lists the accounts with what they last failed with, and the picks, and no secret", async () => {
    const { send, picks } = setup({ a: fakeGitHub(), b: fakeGitHub() });
    await picks.setOwner("github.com", "Acme", "b");
    await picks.setRepo("github.com", "acme", "web", "a");
    const got = await json(await send("GET", "/github/accounts"));
    expect(got).toEqual({
      status: 200,
      body: {
        accounts: [{ id: "a", host: "github.com", login: "a", kind: "token", openPrCount: 0, repoCount: 0, polledAt: "2026-12-01T10:00:00.000Z", error: "Bad credentials" }, { id: "b", host: "github.com", login: "b", kind: "token", openPrCount: null, repoCount: null, polledAt: null, error: null }],
        owners: { "github.com/acme": "b" },
        repos: { "github.com/acme/web": "a" },
      },
    });
    expect(JSON.stringify(got)).not.toMatch(SECRET);
  });

  it("counts the open pull requests and the repositories an account reads from the snapshots it holds, null while it was never read", async () => {
    const pr = (repo: string, number: number, account: string | null) => ({ repo, number, account }) as PullRequest;
    const { send } = setup({ a: fakeGitHub(), b: fakeGitHub() }, { prs: [pr("acme/web", 1, "a"), pr("acme/web", 2, "a"), pr("acme/api", 3, "b")], allPrs: [pr("acme/web", 1, "a"), pr("acme/docs", 9, "a"), pr("acme/x", 4, null)] });
    const { body } = await json(await send("GET", "/github/accounts"));
    const accounts = body.accounts as Array<{ id: string; openPrCount: number | null; repoCount: number | null }>;
    // Account a was read; its PRs from both lists count once each (web#1 is in both). b was never read: unknown, whatever the lists hold under its id.
    expect(accounts.map(({ id, openPrCount, repoCount }) => ({ id, openPrCount, repoCount }))).toEqual([{ id: "a", openPrCount: 3, repoCount: 2 }, { id: "b", openPrCount: null, repoCount: null }]);
  });

  it("sets and clears a pick, answers the accounts as they are now, and has the lists read again", async () => {
    const { send, told } = setup({ a: fakeGitHub(), b: fakeGitHub() });
    expect((await json(await send("PUT", "/github/accounts/owners/github.com/acme", { account: "b" }))).body).toMatchObject({ owners: { "github.com/acme": "b" }, repos: {} });
    expect((await json(await send("PUT", "/github/accounts/repos/github.com/acme/web", { account: "a" }))).body).toMatchObject({ repos: { "github.com/acme/web": "a" } });
    expect((await json(await send("PUT", "/github/accounts/repos/github.com/acme/web", { account: null }))).body).toMatchObject({ repos: {} });
    expect(told).toHaveLength(3);
  });

  it("refuses an account that is not there, another host and a name that is none", async () => {
    const { send, picks } = setup();
    expect(await json(await send("PUT", "/github/accounts/owners/github.com/acme", { account: "nobody" }))).toMatchObject({ status: 404, body: { error: "not_found" } });
    expect(await json(await send("PUT", "/github/accounts/owners/ghe.acme.dev/acme", { account: "a" }))).toMatchObject({ status: 400, body: { error: "unsupported_host" } });
    expect((await send("PUT", "/github/accounts/repos/github.com/acme/..%2fx", { account: "a" })).status).toBe(400);
    expect((await send("PUT", "/github/accounts/owners/github.com/acme", {})).status).toBe(400);
    expect(await picks.all()).toEqual({ owners: {}, repos: {} });
  });
});

describe("a client's writes on a PR", () => {
  const thread = { threadPr: async () => ({ repo: "o/a", number: 3 }) };
  const hub = () => fakeGitHub({ ...thread, commentOnIssue: async () => ({ id: "5", url: "https://github.com/o/a/pull/3#5" }), replyToThread: async () => ({ id: "7", url: "https://github.com/o/a/pull/3#7" }), resolveThread: async () => {}, prHeadSha: async () => "head", prChecks: async () => [{ name: "lint", state: "FAILURE", link: "https://github.com/o/a/actions/runs/11/job/1" }], rerunFailedJobs: async () => {}, prFilePatch: async () => ({ path: "a.ts", previousPath: null, patch: "@@", truncated: false }) });
  const PR = "/github/prs/o/a/3";

  it("comments, replies, resolves, re-runs and reads a patch", async () => {
    const { send } = setup({ a: hub() });
    expect(await json(await send("POST", `${PR}/comments`, { body: "Hi" }))).toEqual({ status: 201, body: { id: "5", url: "https://github.com/o/a/pull/3#5" } });
    expect(await json(await send("POST", `${PR}/threads/T1/replies`, { body: "Done" }))).toEqual({ status: 201, body: { id: "7", url: "https://github.com/o/a/pull/3#7" } });
    expect(await json(await send("POST", `${PR}/threads/T1/resolve`, { resolved: true }, null))).toEqual({ status: 200, body: { resolved: true } });
    expect(await json(await send("POST", `${PR}/checks/rerun`, {}))).toEqual({ status: 202, body: { rerun: ["11"] } });
    expect(await json(await send("GET", `${PR}/files/patch?path=a.ts`))).toEqual({ status: 200, body: { path: "a.ts", previousPath: null, patch: "@@", truncated: false } });
  });

  it.each<[string, unknown]>([["comments", { body: "Hi" }], ["threads/T1/replies", { body: "Hi" }], ["checks/rerun", {}]])("POST %s needs an Idempotency-Key", async (path, body) => {
    const { send, clients } = setup({ a: hub() });
    expect(await json(await send("POST", `${PR}/${path}`, body, null))).toMatchObject({ status: 428, body: { error: "precondition_required" } });
    expect((await send("POST", `${PR}/${path}`, body, "x".repeat(201))).status).toBe(400);
    expect(clients.a!.calls).toEqual([]);
  });

  it("answers a retry with the first answer, sends once, and refuses another body under the key", async () => {
    const { send, clients } = setup({ a: hub() });
    const first = await json(await send("POST", `${PR}/comments`, { body: "Hi" }));
    expect(await json(await send("POST", `${PR}/comments`, { body: "Hi" }))).toEqual(first);
    expect(clients.a!.commentOnIssue).toHaveBeenCalledTimes(1);
    expect(await json(await send("POST", `${PR}/comments`, { body: "Other" }))).toMatchObject({ status: 409, body: { error: "idempotency_conflict" } });
    // The key is the route's and the PR's: the same one on another PR with the same words is another request.
    expect(await json(await send("POST", "/github/prs/o/a/4/comments", { body: "Hi" }))).toMatchObject({ status: 409, body: { error: "idempotency_conflict" } });
  });

  it("says a send whose outcome is not known is pending, and never sends it again by itself", async () => {
    const a = fakeGitHub({ commentOnIssue: async () => Promise.reject(new GitHubError("commenting failed (502)", 502)) });
    const { send } = setup({ a });
    expect((await send("POST", `${PR}/comments`, { body: "Hi" })).status).toBe(502);
    expect(await json(await send("POST", `${PR}/comments`, { body: "Hi" }))).toMatchObject({ status: 409, body: { error: "idempotency_pending" } });
    expect(a.commentOnIssue).toHaveBeenCalledTimes(1);
  });

  const WRITES: Array<[string, string, unknown]> = [["a comment", "comments", { body: "Hi" }], ["a reply", "threads/T1/replies", { body: "Hi" }], ["a resolve", "threads/T1/resolve", { resolved: true }], ["a re-run", "checks/rerun", {}]];
  it.each(WRITES)("refuses %s with no_account when several accounts are there and none is chosen, and tells neither", async (_name, path, body) => {
    const { send, clients } = setup({ a: hub(), b: hub() });
    expect(await json(await send("POST", `${PR}/${path}`, body))).toMatchObject({ status: 409, body: { error: "no_account" } });
    expect([...clients.a!.calls, ...clients.b!.calls]).toEqual([]);
  });

  it.each(WRITES)("sends %s as the chosen account alone", async (_name, path, body) => {
    const { send, picks, clients } = setup({ a: hub(), b: hub() });
    await picks.setRepo("github.com", "o", "a", "b");
    expect((await send("POST", `${PR}/${path}`, body)).status).toBeLessThan(300);
    expect(clients.a!.calls).toEqual([]);
  });

  it("refuses a thread of another PR, a run of another commit and a file that is not there", async () => {
    const { send } = setup({ a: fakeGitHub({ threadPr: async () => ({ repo: "o/other", number: 3 }), prHeadSha: async () => "head", prChecks: async () => [], prFilePatch: async () => null }) });
    expect(await json(await send("POST", `${PR}/threads/T1/replies`, { body: "Hi" }))).toMatchObject({ status: 404, body: { error: "no_thread" } });
    expect(await json(await send("POST", `${PR}/checks/rerun`, { runIds: ["99"] }, "k2"))).toMatchObject({ status: 404, body: { error: "no_run" } });
    expect(await json(await send("GET", `${PR}/files/patch?path=x.ts`))).toMatchObject({ status: 404, body: { error: "no_file" } });
  });

  it("takes github.com as the host and refuses any other", async () => {
    const { send } = setup({ a: hub() });
    expect((await send("POST", `${PR}/comments?host=GitHub.com`, { body: "Hi" })).status).toBe(201);
    expect(await json(await send("POST", `${PR}/comments?host=ghe.acme.dev`, { body: "Hi" }))).toMatchObject({ status: 400, body: { error: "unsupported_host" } });
  });

  it("refuses an empty body, a lone /ship, an un-resolve, a run id that is no number and a PR that is none", async () => {
    const { send, clients } = setup({ a: hub() });
    for (const [path, body] of [["comments", { body: "  " }], ["comments", { body: "/ship" }], ["threads/T1/resolve", { resolved: false }], ["checks/rerun", { runIds: ["1; rm"] }]] as const) expect((await send("POST", `${PR}/${path}`, body)).status, path).toBe(400);
    expect((await send("POST", "/github/prs/o/a/0/comments", { body: "Hi" })).status).toBe(400);
    expect(clients.a!.calls.filter((c) => c[0] !== "threadPr")).toEqual([]);
  });

  it("answers GitHub's refusals as every GitHub route does", async () => {
    const refused = (error: GitHubError) => setup({ a: fakeGitHub({ prFilePatch: async () => Promise.reject(error) }) }).send("GET", `${PR}/files/patch?path=a.ts`);
    expect((await json(await refused(new GitHubError("rate limit", 429)))).body.error).toBe("github_rate_limited");
    expect((await json(await refused(new GitHubError("Bad credentials", 401)))).body.error).toBe("github_unauthorized");
    expect((await json(await refused(new GitHubError("boom", 500)))).status).toBe(502);
  });

  it("says no account is there at all as no_account", async () => {
    const { send } = setup({}, { accounts: [] });
    expect(await json(await send("POST", `${PR}/comments`, { body: "Hi" }))).toMatchObject({ status: 409, body: { error: "no_account", message: expect.stringContaining("no GitHub token") } });
  });
});

describe("the area", () => {
  it("leaves errors that are not its own to the app", async () => {
    const { area } = setup();
    expect(area.onError(new Error("boom"), {} as never)).toBeNull();
  });

  it("says its accounts on /capabilities, by id and login", async () => {
    const { area } = setup({ a: fakeGitHub() });
    expect(await area.capabilities()).toMatchObject({ id: "github", accounts: expect.any(Array) });
    expect(JSON.stringify(await area.capabilities())).not.toMatch(SECRET);
  });
});
