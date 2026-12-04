// The clients behind their stable ports while credentials change: no network, every request goes to a fake fetch.
import { describe, expect, it, vi } from "vitest";

import { DomainLoops } from "@hardness/application/projects";
import { GitHubPulls } from "@hardness/application/github";
import { ServiceCredentials } from "@hardness/application/projects";
import type { StreamMessage } from "@hardness/contracts";
import type { Config } from "../../config.ts";
import { memoryCredentials } from "@hardness/testing/credentials";
import { testSettings } from "@hardness/testing/settings";
import { hotSwap } from "../hot-swap.ts";
import { decided, environmentCredentials, livePorts } from "../live.ts";
import { machineSecrets } from "../machine-secrets.ts";

const A = "ghp_aaaaaaaaaaaaaaaaAAAA";
const B = "ghp_bbbbbbbbbbbbbbbbBBBB";
type Given = Parameters<typeof environmentCredentials>[0];
const NONE = { githubToken: null, jira: null, slack: null, slackInbox: { userToken: null, appToken: null } } as Given;
const ALL = {
  githubToken: A,
  jira: { site: "https://acme.atlassian.net", email: "me@acme.com", token: "jira-token-0123456789", cloudId: null, tokenExpiresAt: "2027-01-31" },
  slack: { token: "xoxb-bot-0123456789", channel: "C1" },
  slackInbox: { userToken: "xoxp-user-0123456789", appToken: "xapp-app-0123456789" },
} as Given;

interface Call {
  host: string;
  path: string;
  authorization: string;
}
function fake(answer: (call: Call) => Promise<Response> | Response = () => new Response("{}", { status: 200, headers: { "content-type": "application/json" } })) {
  const calls: Call[] = [];
  const doFetch = (async (input: string, init: RequestInit = {}) => {
    const url = new URL(input);
    const call = { host: url.host, path: url.pathname, authorization: new Headers(init.headers).get("authorization") ?? "" };
    calls.push(call);
    return answer(call);
  }) as unknown as typeof fetch;
  return { calls, doFetch };
}
const json = (body: unknown) => new Response(JSON.stringify(body), { status: 200, headers: { "content-type": "application/json" } });
const credentialsOf = (given: Given) => new ServiceCredentials({ store: memoryCredentials(), given: environmentCredentials(given), identify: async () => Promise.reject(new Error("not asked")), mint: (() => { let n = 0; return () => `c${++n}`; })() });

describe("what the environment gives", () => {
  it("is one credential per service under its fixed id, bound to its host", () => {
    expect(environmentCredentials(NONE)).toEqual([]);
    expect(environmentCredentials(ALL).map((c) => [c.id, c.source, c.host, c.secrets])).toEqual([
      ["env-github", "env", "github.com", { token: A }],
      ["env-jira", "env", "acme.atlassian.net", { token: "jira-token-0123456789" }],
      ["env-slack", "env", "slack.com", { userToken: "xoxp-user-0123456789", appToken: "xapp-app-0123456789", botToken: "xoxb-bot-0123456789" }],
    ]);
  });

  it("decides, at a first boot, only the areas whose credential is there: the others wait, and the ones that never ran are off", () => {
    const decide = (given: Given, credentials = credentialsOf(given)) => Object.fromEntries((["github", "jira", "slack", "tickets", "planner"] as const).map((area) => [area, decided(credentials, area)]));
    expect(decide(NONE)).toEqual({ github: null, jira: null, slack: null, tickets: null, planner: false });
    expect(decide(ALL)).toEqual({ github: true, jira: true, slack: true, tickets: true, planner: false });
    expect(decide({ ...NONE, githubToken: A })).toEqual({ github: true, jira: null, slack: null, tickets: true, planner: false });
    expect(decide({ ...NONE, slack: ALL.slack })).toMatchObject({ slack: true, tickets: null });
  });

  it("decides nothing by itself for a kind a person stored or deleted a credential of", async () => {
    const stored = credentialsOf({ ...NONE, githubToken: A });
    await stored.create({ kind: "github", host: "github.com", token: B });
    expect(decided(stored, "github")).toBeNull();
    const deleted = credentialsOf({ ...NONE, githubToken: A });
    await deleted.remove("env-github");
    expect(decided(deleted, "github")).toBeNull();
  });
});

describe("livePorts", () => {
  it("sends each credential to its own host alone", async () => {
    const { calls, doFetch } = fake((call) => json(call.host === "slack.com" ? { ok: true, user_id: "U1", user: "ada" } : call.host === "acme.atlassian.net" ? { accountId: "a" } : { login: "ada" }));
    const live = livePorts(credentialsOf(ALL), { fetch: doFetch });
    await live.github.viewer("o/a").catch(() => {});
    expect(new Set(calls.map((c) => `${c.host} ${c.authorization.split(" ")[0]?.toLowerCase()}`))).toEqual(new Set(["api.github.com token"]));
    expect(calls.filter((c) => c.host !== "api.github.com").some((c) => c.authorization.includes(A))).toBe(false);
  });

  it("notes on a credential that GitHub refused its token, and takes the note away once it works, with the secret in neither", async () => {
    let status = 401;
    const { doFetch } = fake(() => new Response(JSON.stringify({ message: `Bad credentials for ${A}`, number: 1, state: "open" }), { status, headers: { "content-type": "application/json" } }));
    const credentials = credentialsOf({ ...NONE, githubToken: A });
    const live = livePorts(credentials, { fetch: doFetch });
    await live.github.prMerged("o/a", 1).catch(() => {});
    await new Promise((resolve) => setImmediate(resolve));
    expect(credentials.list()[0]?.problem).toMatchObject({ code: "unauthorized" });
    expect(JSON.stringify(credentials.list())).not.toContain(A);
    status = 200;
    await live.github.prMerged("o/a", 1);
    await new Promise((resolve) => setImmediate(resolve));
    expect(credentials.list()[0]?.problem).toBeNull();
  });

  it("a first stored account takes no repository over: with two and none chosen a write is refused, and goes on as before once a person chose", async () => {
    const { doFetch, calls } = fake(() => json({ id: 1, html_url: "u" }));
    const credentials = credentialsOf({ ...NONE, githubToken: A });
    const live = livePorts(credentials, { fetch: doFetch });
    await live.github.commentOnIssue("o/a", 1, "one");
    const { id } = await credentials.create({ kind: "github", host: "github.com", token: B });
    const before = calls.length;
    await expect(live.github.commentOnIssue("o/a", 1, "two")).rejects.toThrow(/no GitHub account is chosen for o\/a/);
    await expect(live.routed.tokenOf("o/a")).rejects.toThrow(/no GitHub account is chosen/);
    expect(calls).toHaveLength(before);
    await live.picks.setOwner("github.com", "o", "env-github");
    await live.github.commentOnIssue("o/a", 1, "two");
    expect(calls.at(-1)!.authorization).toContain(A);
    await live.picks.setRepo("github.com", "o", "a", id);
    expect(await live.routed.tokenOf("o/a")).toBe(B);
  });

  it("counts one user once: a stored account of the environment's own user is the only account", async () => {
    const credentials = new ServiceCredentials({ store: memoryCredentials(), given: environmentCredentials({ ...NONE, githubToken: A }), identify: async () => ({ identity: { id: 7, login: "ada" }, scopes: [], expiresAt: null }), mint: () => "c1" });
    const live = livePorts(credentials, { fetch: fake().doFetch });
    await credentials.create({ kind: "github", host: "github.com", token: B });
    await credentials.fill("github");
    expect(await live.routed.require("o/a")).toBe("c1");
    expect(await live.github.selfLogins()).toEqual(["ada"]);
  });

  it("forgets the choices of an account whose id now holds another user's token, and says so", async () => {
    let user = 1;
    const credentials = new ServiceCredentials({ store: memoryCredentials(), given: [], identify: async () => ({ identity: { id: user, login: `u${user}` }, scopes: [], expiresAt: null }), mint: () => "c1" });
    const live = livePorts(credentials, { fetch: fake().doFetch });
    await credentials.create({ kind: "github", host: "github.com", token: A });
    await credentials.fill("github");
    await live.picks.setOwner("github.com", "acme", "c1");
    await live.picks.setRepo("github.com", "other", "web", "c1");
    await credentials.replace("c1", { kind: "github", host: "github.com", token: B });
    user = 2;
    await credentials.fill("github");
    await vi.waitFor(async () => expect(await live.picks.all()).toEqual({ owners: {}, repos: {} }));
  });

  it("answers for none of an account's choices from the new token until GitHub confirms its user, and then as before", async () => {
    const credentials = new ServiceCredentials({ store: memoryCredentials(), given: [], identify: async () => ({ identity: { id: 1, login: "u1" }, scopes: [], expiresAt: null }), mint: (() => { let n = 0; return () => `c${++n}`; })() });
    const live = livePorts(credentials, { fetch: fake().doFetch });
    await credentials.create({ kind: "github", host: "github.com", token: A });
    await credentials.create({ kind: "github", host: "github.com", token: B });
    await credentials.fill("github");
    await live.picks.setOwner("github.com", "acme", "c1");
    expect(await live.routed.require("acme/web")).toBe("c1");
    await credentials.replace("c1", { kind: "github", host: "github.com", token: `${A}x` });
    await expect(live.routed.require("acme/web")).rejects.toThrow(/new token whose GitHub user is not confirmed yet/);
    await credentials.fill("github");
    expect(await live.routed.require("acme/web")).toBe("c1");
  });

  it("keeps them for a new token of the same user", async () => {
    const credentials = new ServiceCredentials({ store: memoryCredentials(), given: [], identify: async () => ({ identity: { id: 1, login: "u1" }, scopes: [], expiresAt: null }), mint: () => "c1" });
    const live = livePorts(credentials, { fetch: fake().doFetch });
    await credentials.create({ kind: "github", host: "github.com", token: A });
    await credentials.fill("github");
    await live.picks.setOwner("github.com", "acme", "c1");
    await credentials.replace("c1", { kind: "github", host: "github.com", token: B });
    await credentials.fill("github");
    await new Promise((resolve) => setImmediate(resolve));
    expect((await live.picks.all()).owners).toEqual({ "github.com/acme": "c1" });
  });

  it("does not follow a redirect with a token", async () => {
    const { calls, doFetch } = fake(() => new Response(null, { status: 302, headers: { location: "https://evil.example.com/" } }));
    const live = livePorts(credentialsOf(ALL), { fetch: doFetch });
    await live.github.viewer("o/a").catch(() => {});
    expect(calls.some((c) => c.host === "api.github.com")).toBe(true);
    expect(calls.filter((c) => c.host === "evil.example.com" && c.authorization !== "")).toEqual([]);
  });
});

describe("a credential replaced under polling", () => {
  /** A GitHub whose answers name the token they were asked with, over the real client. */
  function running() {
    // Every call hangs while held, whichever the pass is at then.
    const { calls, doFetch } = fake(async (call) => {
      await gate;
      if (call.path === "/graphql") return json({ data: { viewer: { login: call.authorization.includes(A) ? "a" : "b", organizations: { nodes: [] } }, search: { nodes: [], issueCount: 0, pageInfo: { hasNextPage: false, endCursor: null } } } });
      return json(call.path.startsWith("/search") ? { total_count: 0, incomplete_results: false, items: [] } : call.path === "/user" ? { id: 1, login: "a" } : []);
    });
    let open!: () => void;
    let gate: Promise<void> = Promise.resolve();
    return { calls, doFetch, hold: () => void (gate = new Promise((resolve) => (open = resolve))), release: () => open() };
  }

  async function machine(settleMs = 1_000) {
    const github = running();
    const credentials = credentialsOf({ ...NONE, githubToken: A });
    const settings = await testSettings(["github"]);
    const live = livePorts(credentials, { fetch: github.doFetch });
    const pulls = new GitHubPulls({ process: { exec: async () => ({ code: 0, stdout: "", stderr: "" }) }, github: live.github, intervalMs: 5, allIntervalMs: 60_000, resolveRepo: async () => null, rememberRepo: async () => {}, findTask: async () => null, publish: () => {}, publishAll: () => {} });
    const log: string[] = [];
    const domain = new DomainLoops({ name: "github", enabled: () => settings.enabled("github"), settleMs, loops: [{ name: "pulls", ready: () => live.has("github"), start: () => (log.push("start"), pulls.start()), stop: () => (log.push("stop"), pulls.stop()), settled: () => pulls.settled() }] });
    const none = { swap: async () => {}, reconcile: async () => {} };
    const published: StreamMessage[] = [];
    hotSwap({ settings, credentials, live: { stale: live.stale, apply: (kind) => (log.push(`swap ${kind}`), live.apply(kind)) }, loops: { github: domain, jira: none, slack: none }, publish: (message) => published.push(message) });
    await domain.reconcile();
    return { ...github, credentials, settings, live, pulls, domain, log, published };
  }
  const until = async (done: () => boolean) => {
    for (let i = 0; i < 400 && !done(); i++) await new Promise((resolve) => setTimeout(resolve, 5));
    expect(done()).toBe(true);
  };

  it("stops the poller, lets the pass under way end on the old token, swaps, starts, and says so once it is done", async () => {
    const m = await machine();
    await until(() => m.calls.length > 0);
    m.hold();
    const at = m.calls.length;
    await until(() => m.calls.length > at);
    const replacing = m.credentials.replace("env-github", { kind: "github", host: "github.com", token: B });
    await until(() => m.log.includes("stop"));
    expect(m.log).toEqual(["start", "stop"]);
    expect(m.published).toEqual([]);
    m.release();
    await replacing;
    expect(m.log).toEqual(["start", "stop", "swap github", "start"]);
    expect(m.published).toEqual([{ type: "credentials.changed", id: "env-github" }]);
    const swapped = m.calls.length;
    await until(() => m.calls.length > swapped + 3);
    expect(m.calls.slice(swapped).every((c) => c.authorization.includes(B))).toBe(true);
    expect(m.calls.slice(0, swapped - 2).every((c) => c.authorization.includes(A))).toBe(true);
    await m.domain.close();
  });

  it("does not schedule twice: one poller after several swaps", async () => {
    const m = await machine();
    for (const token of [B, A, B]) await m.credentials.replace("env-github", { kind: "github", host: "github.com", token });
    expect(m.domain.names).toEqual(["pulls"]);
    await m.domain.close();
    await m.pulls.settled();
    const at = m.calls.length;
    await new Promise((resolve) => setTimeout(resolve, 40));
    expect(m.calls.length).toBe(at);
  });

  it("goes on when the pass hangs, and stops for good when the credential is deleted", async () => {
    const m = await machine(20);
    m.hold();
    const at = m.calls.length;
    await until(() => m.calls.length > at);
    await m.credentials.replace("env-github", { kind: "github", host: "github.com", token: B });
    expect(m.live.stale("github")).toBe(false);
    m.release();
    await m.credentials.remove("env-github");
    expect(m.domain.names).toEqual([]);
    expect(m.published.map((p) => p.type)).toEqual(["credentials.changed", "credentials.changed"]);
  });

  it("starts the poller again for a second account, whose repositories it lists too, and follows the area's switch", async () => {
    const m = await machine();
    await m.credentials.replace("env-github", { kind: "github", host: "github.com", token: B });
    m.log.length = 0;
    await m.credentials.create({ kind: "github", host: "github.com", token: "ghp_second0123456789abc" });
    expect(m.log).toEqual(["stop", "swap github", "start"]);
    await m.settings.patch("github", 1, { enabled: false });
    expect(m.domain.names).toEqual([]);
    await m.credentials.replace("env-github", { kind: "github", host: "github.com", token: A });
    expect(m.domain.names).toEqual([]);
    await m.settings.patch("github", 2, { enabled: true });
    expect(m.domain.names).toEqual(["pulls"]);
    expect(m.published.filter((p) => p.type === "settings.changed")).toEqual([{ type: "settings.changed", area: "github", rev: 2 }, { type: "settings.changed", area: "github", rev: 3 }]);
    await m.domain.close();
  });
});

describe("the redactor", () => {
  it("knows a stored secret at once, and one that was deleted", async () => {
    const credentials = credentialsOf(NONE);
    const source = { githubToken: null, apiToken: null, slack: null, jira: null, traces: { mode: "off" } } as unknown as Config;
    const values = () => Object.values(machineSecrets(source, {}, "/nonexistent", credentials.secrets()));
    expect(values()).toEqual([]);
    const { id } = await credentials.create({ kind: "slack", userToken: "xoxp-0123456789abcdef", botToken: "xoxb-0123456789abcdef" });
    expect(values().sort()).toEqual(["xoxb-0123456789abcdef", "xoxp-0123456789abcdef"]);
    await credentials.remove(id);
    expect(values()).toContain("xoxp-0123456789abcdef");
  });
});
