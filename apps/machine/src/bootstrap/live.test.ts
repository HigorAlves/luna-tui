// The clients behind their stable ports while credentials change: no network, every request goes to a fake fetch.
import { describe, expect, it } from "vitest";

import { DomainLoops } from "../application/domain-loops.ts";
import { NoJiraTokenError } from "../application/jira.ts";
import { GitHubPulls } from "../application/pulls.ts";
import { ServiceCredentials } from "../application/service-credentials.ts";
import { NoSlackTokenError } from "../application/slack.ts";
import type { StreamMessage } from "@hardness/contracts";
import type { Config } from "../config.ts";
import { memoryCredentials } from "../test/credentials.ts";
import { testSettings } from "../test/settings.ts";
import { hotSwap } from "./hot-swap.ts";
import { decided, environmentCredentials, livePorts } from "./live.ts";
import { machineSecrets } from "./machine-secrets.ts";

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
    await live.jira.me();
    await live.slack.me();
    await live.github.viewer("o/a").catch(() => {});
    expect(new Set(calls.map((c) => `${c.host} ${c.authorization.split(" ")[0]?.toLowerCase()}`))).toEqual(new Set(["acme.atlassian.net basic", "slack.com bearer", "api.github.com token"]));
    expect(calls.filter((c) => c.host !== "api.github.com").some((c) => c.authorization.includes(A))).toBe(false);
  });

  it("says why when there is none, then works once one is stored, on the same port object", async () => {
    const { doFetch } = fake(() => json({ ok: true, user_id: "U1", user: "ada", accountId: "a" }));
    const credentials = credentialsOf(NONE);
    const live = livePorts(credentials, { fetch: doFetch });
    const { jira, slack } = live;
    await expect(jira.me()).rejects.toBeInstanceOf(NoJiraTokenError);
    await expect(slack.me()).rejects.toBeInstanceOf(NoSlackTokenError);
    expect(live.jiraSite()).toBeNull();
    await credentials.create({ kind: "jira", site: "acme.atlassian.net", email: "me@acme.com", token: "jira-0123456789abcdef", expiresAt: "2027-01-31" });
    await credentials.create({ kind: "slack", userToken: "xoxp-0123456789abcdef", appToken: "xapp-0123456789abcdef" });
    for (const kind of ["jira", "slack"] as const) {
      expect(live.stale(kind)).toBe(true);
      live.apply(kind);
      expect(live.stale(kind)).toBe(false);
    }
    expect((await jira.me()).accountId).toBe("a");
    expect((await slack.me()).id).toBe("U1");
    expect([live.jiraSite(), live.jiraExpiry.at, live.appToken(), live.botToken()]).toEqual(["https://acme.atlassian.net", "2027-01-31", "xapp-0123456789abcdef", null]);
  });

  it("knows a new expiry of the same Jira token, with no other client", async () => {
    const credentials = credentialsOf(NONE);
    const { id } = await credentials.create({ kind: "jira", site: "acme.atlassian.net", email: "me@acme.com", token: "jira-0123456789abcdef", expiresAt: "2027-01-31" });
    const live = livePorts(credentials, { fetch: fake().doFetch });
    await credentials.replace(id, { kind: "jira", site: "acme.atlassian.net", email: "me@acme.com", expiresAt: "2027-06-30" });
    expect(live.stale("jira")).toBe(false);
    expect(live.jiraExpiry.at).toBe("2027-06-30");
  });

  it("does not follow a redirect with a token, and follows none at all for Jira and Slack", async () => {
    const { calls, doFetch } = fake(() => new Response(null, { status: 302, headers: { location: "https://evil.example.com/" } }));
    const live = livePorts(credentialsOf(ALL), { fetch: doFetch });
    await expect(live.slack.me()).rejects.toThrow();
    await expect(live.jira.me()).rejects.toThrow();
    expect(new Set(calls.map((c) => c.host))).toEqual(new Set(["slack.com", "acme.atlassian.net"]));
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
    const pulls = new GitHubPulls({ github: live.github, intervalMs: 5, allIntervalMs: 60_000, resolveRepo: async () => null, rememberRepo: async () => {}, findTask: async () => null, publish: () => {}, publishAll: () => {} });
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
