// The real machine, built from its config over the test database and started, with nothing listening and nothing outside reached: the three services are
// a fake fetch, agents are off, and no program is on the path.
import { gitPort } from "@hardness/testing/adapters/git";
import { processPort } from "@hardness/testing/adapters/process";
import { freezePort } from "@hardness/testing/adapters/freeze";
import { mkdtempSync, readdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, afterEach, beforeAll, describe, expect, it, vi } from "vitest";

import type { StreamMessage } from "@hardness/contracts";
import { type Config, loadConfig } from "../../config.ts";
import { TEST_DATABASE_URL, freshTestDatabase } from "@hardness/testing/database";
import { buildApp } from "../api.ts";
import { buildMachine } from "../build.ts";
import { shipMonitor } from "@hardness/application/ship";
import { ciWatchRunner } from "@hardness/application/verify";
import { githubWatchOf } from "../runners.ts";
import { startMachine } from "../start.ts";

// Each test boots a whole machine (migrations, every area, the HTTP app): a median of 1 s, a busy runner's slowest past 6 s, so the default 5 s fails at random.
vi.setConfig({ testTimeout: 30_000 });

const API = "machine-token-0123456789";
const OLD = "ghp_old0123456789abcdef";
const NEW = "ghp_new0123456789abcdef";
const path = process.env.PATH;
const home = process.env.HOME;
const outside: string[] = [];

beforeAll(() => {
  // A program or an address that is reached all the same would fail here, and be seen.
  process.env.PATH = mkdtempSync(join(tmpdir(), "no-programs-"));
  process.env.HOME = mkdtempSync(join(tmpdir(), "build-home-"));
  vi.stubGlobal("fetch", async (input: unknown) => {
    outside.push(String(input));
    throw new Error("nothing outside is reached");
  });
  for (const level of ["log", "warn"] as const) vi.spyOn(console, level).mockImplementation(() => {});
});
afterAll(() => {
  process.env.PATH = path;
  process.env.HOME = home;
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

/** GitHub, Jira and Slack, as far as their loops ask. */
function world() {
  const calls: Array<{ host: string; path: string; authorization: string }> = [];
  const json = (body: unknown) => new Response(JSON.stringify(body), { status: 200, headers: { "content-type": "application/json" } });
  // Each token is a user of its own.
  const users = new Map<string, number>();
  const userOf = (authorization: string) => {
    if (!users.has(authorization)) users.set(authorization, 7 + users.size);
    const id = users.get(authorization)!;
    return { id, login: id === 7 ? "ada" : `user${id}` };
  };
  const doFetch = (async (input: string, init: RequestInit = {}) => {
    const url = new URL(input);
    calls.push({ host: url.host, path: url.pathname, authorization: new Headers(init.headers).get("authorization") ?? "" });
    if (url.host === "slack.com" && new Headers(init.headers).get("authorization")?.includes("silent")) return json({ ok: false, error: "invalid_auth" });
    if (url.host === "slack.com") return json({ ok: true, user_id: "U1", user: "ada", ...(new Headers(init.headers).get("authorization")?.includes("second") ? { team_id: "T2", team: "Beta" } : new Headers(init.headers).get("authorization")?.includes("third") ? { team_id: "T3", team: "Gamma" } : { team_id: "T1", team: "Acme" }), channels: [], usergroups: [], messages: { matches: [] } });
    if (url.host.endsWith("atlassian.net")) return json({ accountId: "a1", displayName: "Ada", timeZone: null, issues: [] });
    if (url.pathname === "/graphql" && String(init.body).includes("pullRequest(")) return json({ data: { repository: { pullRequest: { number: 7, headRefName: "luna/login", headRepository: { nameWithOwner: "acme/web" }, commits: { nodes: [] }, reviewThreads: { nodes: [], pageInfo: { hasNextPage: false, endCursor: null } }, reviewRequests: { nodes: [] } } } } });
    if (/\/repos\/acme\/web\/pulls\/[78]$/.test(url.pathname)) return json({ number: Number(url.pathname.slice(-1)), state: "open", merged: false, merged_at: null, merge_commit_sha: null });
    if (url.pathname === "/graphql") return json({ data: { viewer: { login: "ada", organizations: { nodes: [] } }, search: { nodes: [], issueCount: 0, pageInfo: { hasNextPage: false, endCursor: null } } } });
    if (/\/commits\/.*\/check-runs$/.test(url.pathname)) return json({ total_count: 1, check_runs: [{ name: "test", status: "completed", conclusion: "success", html_url: "https://github.com/acme/web/runs/1" }] });
    if (/\/commits\/.*\/status$/.test(url.pathname)) return json({ state: "success", statuses: [] });
    return json(url.pathname === "/user" ? userOf(new Headers(init.headers).get("authorization") ?? "") : url.pathname.startsWith("/search") ? { total_count: 0, incomplete_results: false, items: [] } : []);
  }) as unknown as typeof fetch;
  return { calls, doFetch };
}

const stops: Array<() => Promise<void>> = [];
afterEach(async () => {
  for (const stop of stops.splice(0).reverse()) await stop();
});

async function machine(env: Record<string, string> = {}, options: { keep?: string; fresh?: boolean; holdUser?: (token: string) => Promise<void> | undefined; holdSearch?: () => Promise<void> | undefined } = {}) {
  if (options.fresh !== false) await (await freshTestDatabase()).destroy();
  const dir = options.keep ?? mkdtempSync(join(tmpdir(), "build-"));
  const config: Config = loadConfig({
    HOME: process.env.HOME!, DATABASE_URL: TEST_DATABASE_URL, MACHINE_STATE_DIR: join(dir, "state"), WORKTREES_DIR: join(dir, "worktrees"), MACHINE_REPOS_DIR: join(dir, "repos"), MACHINE_AGENTS: "off", MACHINE_API_TOKEN: API, MACHINE_GRAPH_INTERVAL: "off", ...env,
  });
  const { calls, doFetch: given } = world();
  // A test may hold GitHub's answer of who a token is: it then arrives when the test says, not when the machine asks.
  const sent: Array<{ path: string; afterStop: boolean }> = [];
  let stopCalled = false;
  const doFetch = (async (input: string, init: RequestInit = {}) => {
    const path = new URL(input).pathname;
    sent.push({ path, afterStop: stopCalled });
    const held = path === "/user" ? options.holdUser?.(new Headers(init.headers).get("authorization") ?? "") : path === "/search/issues" ? options.holdSearch?.() : undefined;
    if (held) await held;
    return given(input, init);
  }) as unknown as typeof fetch;
  const { m, domains } = await buildMachine(config, { seams: { fetch: doFetch } });
  const app = buildApp(m);
  const running = await startMachine(m, domains);
  let stopped: Promise<void> | undefined;
  const stop = () => {
    stopCalled = true;
    return (stopped ??= running.stop());
  };
  stops.push(stop);
  const call = async (method: string, at: string, body?: unknown, headers: Record<string, string> = {}) => {
    const response = await app.request(at, { method, headers: { host: "127.0.0.1:4317", authorization: `Bearer ${API}`, ...(body ? { "content-type": "application/json" } : {}), ...headers }, ...(body ? { body: JSON.stringify(body) } : {}) });
    const text = await response.text();
    return { status: response.status, text, body: (text ? JSON.parse(text) : null) as Record<string, never> };
  };
  return { m, domains, call, calls, dir, stop, sent };
}
const until = async (done: () => boolean) => {
  for (let i = 0; i < 400 && !done(); i++) await new Promise((resolve) => setTimeout(resolve, 5));
  expect(done()).toBe(true);
};
const JIRA = { MACHINE_JIRA_SITE: "https://acme.atlassian.net", MACHINE_JIRA_EMAIL: "me@acme.com", MACHINE_JIRA_TOKEN: "jira-env-token-0123456789" };

describe("the machine", () => {
  it("with the environment's credentials runs what ran before, reaches each service at its own host, and says who it is", async () => {
    const { m, domains, call, calls } = await machine({ GITHUB_TOKEN: OLD, MACHINE_SLACK_USER_TOKEN: "xoxp-env-0123456789", MACHINE_SLACK_SCOPE: "all", MACHINE_GITHUB_POLL: "o/a", LUNA_VERSION: "v9", ...JIRA });
    expect(domains.running()).toEqual({ github: ["pull requests", "PR watch", "issue intake"], jira: ["issue watch", "intake"], slack: [] });
    // Its workspace is asked who it is first.
    await vi.waitFor(() => expect(domains.running().slack).toEqual(["T1"]));
    await until(() => ["api.github.com", "slack.com", "acme.atlassian.net"].every((host) => calls.some((c) => c.host === host)));
    await until(() => m.serviceCredentials.list().every((credential) => credential.identity !== null));
    expect(m.serviceCredentials.list().map((c) => c.identity)).toMatchObject([{ login: "ada" }, { accountId: "a1" }, { teamId: "T1" }]);
    for (const [host, token] of [["api.github.com", OLD], ["slack.com", "xoxp-env-0123456789"]] as const) expect(calls.filter((c) => c.host === host).every((c) => c.authorization.includes(token))).toBe(true);
    expect(await call("GET", "/health")).toMatchObject({ body: { version: "v9", instanceId: expect.stringMatching(/^[0-9a-f-]{36}$/) } });
    expect((await call("GET", "/capabilities")).body).toMatchObject({ version: "v9", areas: expect.arrayContaining([{ id: "github", enabled: true, accounts: ["env-github"] }, { id: "jira", enabled: true, sites: ["acme.atlassian.net"] }, { id: "slack", enabled: true, workspaces: ["T1"] }]) as never });
    expect((await call("GET", "/jira/status")).body).toMatchObject({ configured: true, site: "https://acme.atlassian.net" });
    expect(outside).toEqual([]);
  });

  it("with none runs nothing, leaves the areas undecided and says so; a token at the next start decides GitHub", async () => {
    const first = await machine();
    expect(first.domains.running()).toEqual({ github: [], jira: [], slack: [] });
    expect(first.m.settings.undecided()).toEqual(["github", "jira", "slack", "tickets"]);
    const health = await first.call("GET", "/health");
    expect(health).toMatchObject({ status: 503 });
    expect(health.text).toMatch(/github settings area is undecided/);
    expect((await first.call("GET", "/jira/status")).body).toMatchObject({ configured: false });
    expect(first.calls).toEqual([]);
    await first.stop();
    const second = await machine({ GITHUB_TOKEN: OLD }, { keep: first.dir, fresh: false });
    expect(second.domains.running().github).toContain("pull requests");
    expect(second.m.settings.undecided()).toEqual(["jira", "slack"]);
  });

  it("takes a credential stored over the API once its area is turned on, swaps it in use, stops with the area, and shows no secret", async () => {
    const { m, domains, call, calls, dir } = await machine();
    const made = await call("POST", "/settings/credentials", { kind: "github", host: "github.com", token: OLD });
    expect(made.status).toBe(201);
    expect(domains.running().github).toEqual([]);
    expect(calls).toEqual([]);
    expect(await call("PATCH", "/settings/github", { enabled: true }, { "if-match": "0" })).toMatchObject({ status: 200, body: { rev: 1, enabled: true } });
    expect(domains.running().github).toEqual(["pull requests", "PR watch"]);
    await until(() => calls.some((c) => c.authorization.includes(OLD)));
    expect((await call("PUT", `/settings/credentials/${made.body.id}`, { kind: "github", host: "github.com", token: NEW })).status).toBe(200);
    const swapped = calls.length;
    await until(() => calls.slice(swapped).some((c) => c.authorization.includes(NEW)));
    expect(calls.slice(swapped).some((c) => c.authorization.includes(OLD))).toBe(false);
    expect(await call("PATCH", "/settings/github", { enabled: false }, { "if-match": "1" })).toMatchObject({ status: 200 });
    expect(domains.running().github).toEqual([]);
    expect(readdirSync(join(dir, "state", "credentials"))).toEqual([`${made.body.id}.github.json`]);
    for (const at of ["/settings/credentials", "/settings/github", "/capabilities", "/health"]) expect((await call("GET", at)).text).not.toMatch(/ghp_(old|new)/);
    expect(m.github).toBe(m.live.github);
  });

  it("with its credential deleted watches no PR, and lists them only to say why not", async () => {
    const { domains, call } = await machine({ GITHUB_TOKEN: OLD });
    expect(domains.running().github).toEqual(["pull requests", "PR watch"]);
    expect((await call("DELETE", "/settings/credentials/env-github")).status).toBe(204);
    expect(domains.running().github).toEqual(["pull requests"]);
  });

  it("reads no incident from a service whose area is off", async () => {
    const { m } = await machine({ MACHINE_INCIDENT_SLACK_CHANNEL: "C0123", MACHINE_SLACK_USER_TOKEN: "xoxp-env-0123456789", ...JIRA });
    // The environment's channel is the workspace's own, once it said which it is.
    await vi.waitFor(() => expect([m.incidentSources.jira !== undefined, m.incidentSources.slack !== undefined]).toEqual([true, true]));
    for (const area of ["jira", "slack"] as const) await m.settings.patch(area, m.settings.get(area).rev, { enabled: false });
    await vi.waitFor(() => expect(m.slack.hub.enabled).toBe(false));
    expect([m.incidentSources.jira, m.incidentSources.slack]).toEqual([undefined, undefined]);
  });

  it("another Jira secret or site ends what was on its way with the last one, and the routes name the new one", async () => {
    const { m, call } = await machine(JIRA);
    const first = m.jira.sites.list()[0]!.pass();
    await call("PUT", "/settings/credentials/env-jira", { kind: "jira", site: "acme.atlassian.net", email: "me@acme.com", token: "another-token-0123456789" });
    expect(first.ended).toBe(true);
    const second = m.jira.sites.list()[0]!.pass();
    expect(second.ended).toBe(false);
    await call("PUT", "/settings/credentials/env-jira", { kind: "jira", site: "other.atlassian.net", email: "me@acme.com", token: "third-token-0123456789" });
    expect(second.ended).toBe(true);
    expect((await call("GET", "/jira/status")).body).toMatchObject({ configured: true, site: "https://other.atlassian.net" });
  });

  it("has every Jira site, each read with its own secret at its own host, and a project's settings say which site is its", async () => {
    const { m, call, calls } = await machine(JIRA);
    await call("PUT", "/settings/credentials/env-jira", { kind: "jira", site: "acme.atlassian.net", email: "me@acme.com", token: "acme-token-0123456789" });
    expect((await call("POST", "/settings/credentials", { kind: "jira", site: "beta.atlassian.net", email: "me@beta.com", token: "beta-token-0123456789" })).status).toBe(201);
    expect(m.jira.siteNames()).toEqual(["acme.atlassian.net", "beta.atlassian.net"]);
    expect((await call("GET", "/capabilities")).body).toMatchObject({ areas: expect.arrayContaining([expect.objectContaining({ id: "jira", enabled: true, sites: ["acme.atlassian.net", "beta.atlassian.net"] })]) as never });
    await call("GET", "/jira/projects");
    const basic = (email: string, token: string) => `Basic ${Buffer.from(`${email}:${token}`).toString("base64")}`;
    for (const [host, secret] of [["acme.atlassian.net", basic("me@acme.com", "acme-token-0123456789")], ["beta.atlassian.net", basic("me@beta.com", "beta-token-0123456789")]] as const) {
      const asked = calls.filter((c) => c.host === host && c.path.endsWith("/project/search"));
      expect(asked.length, host).toBeGreaterThan(0);
      expect(asked.every((c) => c.authorization === secret), host).toBe(true);
    }
    // Two sites and no mapping: not a guess, on the old routes and the new ones alike.
    const task = await m.pipeline.createTask({ title: "PLAT-1 Login", repoPath: "/r/a" });
    expect(task.jira).toBeNull();
    expect(await call("POST", `/tasks/${task.id}/jira`, { key: "PLAT-1" })).toMatchObject({ status: 409, body: { error: "site_required" } });
    // A repository's Jira is its project's own settings (RFC 0015, B9): settings/jira takes no repos.
    const mapped = { values: { repos: { "github.com/acme/app": { site: "beta.atlassian.net", project: "OPS" } } } };
    expect(await call("PATCH", "/settings/jira", mapped, { "if-match": String(m.settings.get("jira").rev) })).toMatchObject({ status: 400 });
    await m.policies.settings.save(await m.policies.settings.keyOf("/r/a"), { jira: { site: "beta.atlassian.net", project: "OPS" } }, "person");
    expect((await m.pipeline.policyFor("/r/a")).jira).toMatchObject({ project: "OPS" });
    expect((await m.jira.forReview("/r/a"))?.site).toBe("beta.atlassian.net");
  });

  it("pushes with the account the API uses, stored under the environment's id or with none in the environment, and says nothing else of it", async () => {
    const led = () => Object.values(process.env).some((value) => value?.includes("credential-helper.mjs"));
    const first = await machine({ GITHUB_TOKEN: OLD });
    // Any GitHub account of the machine's: git asks the machine, never the person's own login, which knows one account and would push as it.
    expect(led()).toBe(true);
    await first.call("PUT", "/settings/credentials/env-github", { kind: "github", host: "github.com", token: NEW });
    expect(led()).toBe(true);
    expect((await first.call("GET", "/health")).text).not.toMatch(/git pushes with/);
    await first.stop();
    expect(led()).toBe(false);
    const { call, stop } = await machine();
    expect((await call("GET", "/health")).text).toMatch(/no GitHub account/);
    expect((await call("POST", "/settings/credentials", { kind: "github", host: "github.com", token: NEW })).status).toBe(201);
    expect((await call("GET", "/health")).text).not.toMatch(/GH_TOKEN is empty|no GitHub account|git can push no card/);
    expect(led()).toBe(true);
    await stop();
  });

  it("polls no workspace while the area is off, though a person refreshes the list, and polls it once it is on", async () => {
    const { m, call, calls, domains } = await machine({ MACHINE_SLACK_USER_TOKEN: "xoxp-env-0123456789" });
    await vi.waitFor(() => expect(domains.running().slack).toEqual(["T1"]));
    // The machine writes the workspace it found into the same settings: the rev is read after that write, or the PATCH is stale.
    await vi.waitFor(() => expect(m.slack.settings.current().imported?.workspace).toBe("T1"));
    expect(await call("PATCH", "/settings/slack", { enabled: false }, { "if-match": String(m.settings.get("slack").rev) })).toMatchObject({ status: 200 });
    await vi.waitFor(() => expect(domains.running().slack).toEqual([]));
    await m.slack.hub.settled();
    const before = calls.length;
    expect((await call("POST", "/slack/refresh")).status).toBe(200);
    expect(calls.slice(before)).toEqual([]);
    expect(await call("PATCH", "/settings/slack", { enabled: true }, { "if-match": String(m.settings.get("slack").rev) })).toMatchObject({ status: 200 });
    await vi.waitFor(() => expect(domains.running().slack).toEqual(["T1"]));
  });

  it("asks Slack nothing while its area is off: at boot, for a credential, or by the minute; only for a person's click, a test, or the switch", async () => {
    const first = await machine({ MACHINE_SLACK_USER_TOKEN: "xoxp-env-0123456789" });
    await vi.waitFor(() => expect(first.domains.running().slack).toEqual(["T1"]));
    await vi.waitFor(() => expect(first.m.slack.settings.current().imported?.workspace).toBe("T1"));
    expect(await first.call("PATCH", "/settings/slack", { enabled: false }, { "if-match": String(first.m.settings.get("slack").rev) })).toMatchObject({ status: 200 });
    await first.stop();
    const { m, call, calls, domains } = await machine({ MACHINE_SLACK_USER_TOKEN: "xoxp-env-0123456789" }, { keep: first.dir, fresh: false });
    const asked = () => calls.filter((c) => c.host === "slack.com").map((c) => `${c.path} ${c.authorization.includes("second") ? "second" : c.authorization.includes("third") ? "third" : "env"}`);
    await m.slack.hub.settled();
    await call("POST", "/settings/credentials", { kind: "slack", userToken: "xoxp-second-0123456789" });
    await m.slack.hub.tick();
    await m.slack.hub.settled();
    expect(asked()).toEqual([]);
    expect(((await call("GET", "/slack/workspaces")).body as unknown as { workspaces: Array<{ error: string | null }> }).workspaces.some((w) => /settings\/slack is off/.test(w.error ?? ""))).toBe(true);
    // A click that needs to know asks, and then does what was asked.
    expect(await call("POST", "/slack/watches", { kind: "keyword", value: "deploy" })).toMatchObject({ status: 201, body: { workspace: "T2" } });
    expect(asked().filter((one) => one.startsWith("/api/auth.test"))).toEqual(["/api/auth.test second"]);
    expect(domains.running().slack).toEqual([]);
    // So does a test of a credential; the hub goes by what it found, and asks nothing more.
    const { id } = (await call("POST", "/settings/credentials", { kind: "slack", userToken: "xoxp-third-0123456789" })).body as unknown as { id: string };
    const before = asked().length;
    expect(await call("POST", `/settings/credentials/${id}/test`)).toMatchObject({ status: 200, body: { ok: true } });
    await m.slack.hub.settled();
    expect(asked().slice(before)).toEqual(["/api/auth.test third"]);
    expect(m.slack.hub.senderFor("T3")).not.toBeNull();
    // On, it asks who each is, and polls.
    await call("PATCH", "/settings/slack", { enabled: true }, { "if-match": String(m.settings.get("slack").rev) });
    await vi.waitFor(() => expect(domains.running().slack.sort()).toEqual(["T2", "T3"]));
  });

  it("applies settings/machine at once: the environment's values are the first ones, and a change of concurrency, ceilings and clocks takes effect with no restart", async () => {
    const { m, call } = await machine({ MACHINE_MAX_CONCURRENT: "2", MACHINE_TASK_BUDGET_USD: "4" });
    expect(m.settings.get("machine")).toMatchObject({ enabled: true, decided: true, values: { maxConcurrent: 2, taskBudgetUsd: 4 } });
    expect(m.pipeline.slots.max).toBe(2);
    const changed = await call("PATCH", "/settings/machine", { values: { maxConcurrent: 5, maxPerRepo: 1, taskBudgetUsd: 3, dayBudgetUsd: 9, sla: { gate: "4h" }, intervals: { graphMinutes: null } } }, { "if-match": String(m.settings.get("machine").rev) });
    expect(changed).toMatchObject({ status: 200, body: { values: { maxConcurrent: 5 }, fixed: expect.arrayContaining([{ name: "DATABASE_URL", value: null, restart: true }]) as never } });
    expect(m.pipeline.slots.max).toBe(5);
    expect(m.pipeline.budget).toEqual({ taskUsd: 3, dailyUsd: 9 });
    expect(m.config).toMatchObject({ maxPerRepo: 1, graphIntervalSecs: null, sla: { gateSecs: 14_400 } });
    const refused = await call("PATCH", "/settings/machine", { values: { maxConcurrent: 0 } }, { "if-match": String(m.settings.get("machine").rev) });
    expect(refused).toMatchObject({ status: 422, body: { error: "invalid", issues: [{ path: ["maxConcurrent"], message: expect.any(String) }] } });
    const floor = await call("PATCH", "/settings/machine", { values: { intervals: { githubPrsSeconds: 5 } } }, { "if-match": String(m.settings.get("machine").rev) });
    expect(floor).toMatchObject({ status: 422, body: { error: "invalid", issues: [{ path: ["intervals", "githubPrsSeconds"], message: "must be at least 30" }] } });
  });

  it("says why to a click that needs a workspace which Slack did not name", async () => {
    const { m, call, calls } = await machine({ MACHINE_SLACK_USER_TOKEN: "xoxp-silent-0123456789" });
    // Slack was asked, and its refusal is what the hub kept: switching the area off before that leaves it nothing to say.
    await vi.waitFor(() => expect(calls.some((c) => c.host === "slack.com" && c.authorization.includes("silent"))).toBe(true));
    await m.slack.hub.settled();
    await call("PATCH", "/settings/slack", { enabled: false }, { "if-match": String(m.settings.get("slack").rev) });
    expect(await call("POST", "/slack/watches", { kind: "keyword", value: "deploy" })).toMatchObject({ status: 409, body: { error: "workspace_unknown", message: expect.stringMatching(/token|auth/) } });
  });

  it("has every Slack workspace with its own token, refuses a write that names none, and a person's settings stay", async () => {
    const { m, call, calls } = await machine({ MACHINE_SLACK_USER_TOKEN: "xoxp-env-0123456789" });
    await vi.waitFor(() => expect(m.slack.settings.current().imported?.workspace).toBe("T1"));
    const { rev } = m.settings.get("slack");
    expect(await call("PATCH", "/settings/slack", { values: { vips: ["ada"], workspaces: { T2: { vips: ["bo"] } } } }, { "if-match": String(rev) })).toMatchObject({ status: 200, body: { values: { vips: ["ada"], workspaces: { T2: { vips: ["bo"] } } } } });
    await call("PUT", "/settings/credentials/env-slack", { kind: "slack", userToken: "xoxp-env-0123456789" });
    expect((await call("POST", "/settings/credentials", { kind: "slack", userToken: "xoxp-second-0123456789" })).status).toBe(201);
    await vi.waitFor(async () => expect(((await call("GET", "/slack/workspaces")).body as unknown as { workspaces: Array<{ id: string }> }).workspaces.map((w) => w.id).sort()).toEqual(["T1", "T2"]));
    await vi.waitFor(() => expect(calls.filter((c) => c.host === "slack.com" && c.authorization.includes("second") && c.path.includes("conversations")).length).toBeGreaterThan(0));
    expect(await call("POST", "/slack/watches", { kind: "keyword", value: "deploy" })).toMatchObject({ status: 409, body: { error: "workspace_required" } });
    expect(await call("POST", "/slack/watches", { kind: "keyword", value: "deploy", workspace: "T2" })).toMatchObject({ status: 201, body: { workspace: "T2" } });
    expect(m.slack.hub.senderFor(null)).toBeNull();
    expect(m.slack.settings.current().vips).toEqual(["ada"]);
    // Each credential knows whose it is, and no answer shows a secret.
    expect(m.serviceCredentials.list().map((c) => (c.identity as { teamId?: string } | null)?.teamId).sort()).toEqual(["T1", "T2"]);
    expect((await call("GET", "/slack/items")).text + (await call("GET", "/slack/workspaces")).text).not.toMatch(/xoxp-/);
  });

  it("mounts every area, stops though a pass is under way, and calls neither the database nor a service after that", async () => {
    const { m, stop, calls } = await machine({ GITHUB_TOKEN: OLD, MACHINE_SLACK_USER_TOKEN: "xoxp-env-0123456789", MACHINE_SLACK_SCOPE: "all", ...JIRA });
    expect(m.areas.map((area) => area.id)).toContain("settings");
    const query = vi.spyOn(m.db, "query");
    const at = Date.now();
    await stop();
    expect(Date.now() - at).toBeLessThan(5_000);
    const [asked, called] = [query.mock.calls.length, calls.length];
    await new Promise((resolve) => setTimeout(resolve, 300));
    expect([query.mock.calls.length, calls.length]).toEqual([asked, called]);
    expect(m.db.isInitialized).toBe(false);
    expect(outside).toEqual([]);
  });

  it("sends no search to GitHub once stop was called, though the poll's first search was still waiting for its answer", async () => {
    let release = (): void => {};
    const held = new Promise<void>((resolve) => void (release = resolve));
    let asked = false;
    const { stop, sent } = await machine({ GITHUB_TOKEN: OLD }, { holdSearch: () => ((asked = true), held) });
    await until(() => asked);
    // The search is one method of two requests: the second waits its turn behind the first, and stop does not wait that long.
    const stopping = stop();
    release();
    await stopping;
    await new Promise((resolve) => setTimeout(resolve, 300));
    expect(sent.filter((c) => c.path === "/search/issues" && c.afterStop)).toEqual([]);
  });
});

describe("git's credentials when the machine stops", () => {
  it("are answered while the runs under way stop, and only then put away", async () => {
    const { m, stop } = await machine({ GITHUB_TOKEN: OLD });
    const seen: boolean[] = [];
    const shutdown = m.pipeline.shutdown.bind(m.pipeline);
    m.pipeline.shutdown = async () => {
      seen.push(Boolean(process.env.LUNA_GIT_CREDENTIAL_SOCKET));
      await shutdown();
      seen.push(Boolean(process.env.LUNA_GIT_CREDENTIAL_SOCKET));
    };
    await stop();
    expect(seen).toEqual([true, true]);
    expect(process.env.LUNA_GIT_CREDENTIAL_SOCKET).toBeUndefined();
  });
});

describe("the ceiling in money a ticket has", () => {
  it("is on what the stream says of it and on what an area answers with", async () => {
    const { m } = await machine({ MACHINE_TASK_BUDGET_USD: "40" });
    const said: Array<{ id: string; budget?: unknown }> = [];
    const off = m.bus.subscribe((message) => void (message.type === "task.updated" && said.push(message.task)));
    const task = await m.pipeline.createTask({ title: "Login" });
    await vi.waitFor(() => expect(said.some((t) => t.id === task.id)).toBe(true));
    off();
    const budget = { ceilingUsd: 40, exempt: false };
    expect(said.find((t) => t.id === task.id)?.budget).toMatchObject(budget);
    expect((await m.serialize(task)).budget).toMatchObject(budget);
  });
});

describe("a ticket's card facts on the stream", () => {
  it("re-sends the ticket when a stage says what its card shows (what Ship waits for, the running line, a Build step), and not for any other event", async () => {
    const { m } = await machine({});
    const updates: string[] = [];
    const off = m.bus.subscribe((message) => void (message.type === "task.updated" && updates.push(message.task.id)));
    const task = await m.pipeline.createTask({ title: "Login" });
    await vi.waitFor(() => expect(updates).toContain(task.id));
    // Making the task says it more than once (made, then its first move): those settle before the count starts. Settled is a count that holds for 100 ms, within a time limit.
    const settled = async () => {
      let last = -1;
      let since = Date.now();
      await vi.waitFor(() => {
        if (updates.length !== last) [last, since] = [updates.length, Date.now()];
        expect(Date.now() - since).toBeGreaterThanOrEqual(100);
      }, { timeout: 10_000, interval: 20 });
    };
    // What does not happen needs a real wait.
    const quiet = () => new Promise((resolve) => setTimeout(resolve, 300));
    await settled();
    const log = (kind: string, payload: Record<string, unknown>) => (m.pipeline as unknown as { log(id: string, kind: string, payload: Record<string, unknown>): Promise<void> }).log(task.id, kind, payload);
    for (const [kind, payload] of [["stage.ship_waiting", { ready: true, why: "ready; a person merges it" }], ["stage.activity", { label: "Rebasing onto main" }], ["stage.slice.committed", { id: 1, title: "Parse" }]] as const) {
      const before = updates.length;
      await log(kind, payload);
      await vi.waitFor(() => expect(updates.length, kind).toBeGreaterThan(before));
    }
    await settled();
    const before = updates.length;
    await log("stage.note", { note: "a note" });
    await quiet();
    expect(updates).toHaveLength(before);
    off();
  });
});

describe("the tickets and the planner", () => {
  it("are served, take their settings' values, and reach the stream with every field of a ticket", async () => {
    const { m, call } = await machine({ MACHINE_TASK_BUDGET_USD: "40" });
    const said: StreamMessage[] = [];
    const off = m.bus.subscribe((message) => void said.push(message));
    const key = () => ({ "idempotency-key": crypto.randomUUID() });
    expect((await call("PATCH", "/settings/planner", { values: { timeZone: "America/Sao_Paulo" } }, { "if-match": "1" })).body).toMatchObject({ values: { timeZone: "America/Sao_Paulo" } });
    expect(await m.ticketStores.settings()).toMatchObject({ timeZone: "America/Sao_Paulo" });
    const project = (await call("POST", "/planner/project", { name: "Luna", prefix: "LUNA" }, key())).body as unknown as { id: string };
    const made = (await call("POST", "/tasks", { title: "Login", projectId: project.id, repo: "github.com/acme/none", source: { kind: "luna", by: "person" } }, key())).body as unknown as { id: string; number: number; projectId: string; hold: unknown; budget: unknown };
    expect(made).toMatchObject({ number: 1, projectId: project.id, hold: null, budget: { ceilingUsd: 40 } });
    // The entity through the change feed, the ticket as it is made: both as the API answers them.
    await vi.waitFor(() => expect(said).toContainEqual(expect.objectContaining({ type: "entity.updated", entity: "project", id: project.id, value: expect.objectContaining({ prefix: "LUNA" }) })));
    await vi.waitFor(() => expect(said).toContainEqual(expect.objectContaining({ type: "task.updated", task: expect.objectContaining({ id: made.id, projectId: project.id, number: 1, hold: null, budget: expect.objectContaining({ ceilingUsd: 40 }) }) })));
    // Once each: the feed and the routes do not say the same entity twice.
    expect(said.filter((message) => message.type === "entity.updated" && message.id === project.id)).toHaveLength(1);
    expect(await call("PUT", `/budgets/project/${project.id}`, { limitUsd: 5 }, { "if-match": "0" })).toMatchObject({ status: 200 });
    expect(said).toContainEqual({ type: "budgets.changed", scope: "project", id: project.id });
    expect(await call("POST", `/tasks/${made.id}/start`)).toMatchObject({ status: 409, body: { error: "no_checkout" } });
    expect((await m.pipeline.changesSince(0)).some((change) => "entity" in change && change.id === project.id && change.value !== null)).toBe(true);
    off();
  });

  it("make a recurrence's tickets only while the planner's area is on", async () => {
    const { m, call } = await machine();
    const key = () => ({ "idempotency-key": crypto.randomUUID() });
    const template = (await call("POST", "/planner/template", { title: "Standup" }, key())).body as unknown as { id: string };
    const recurrence = { rule: { kind: "daily" }, startDay: new Date().toISOString().slice(0, 10), templateId: template.id };
    expect((await call("POST", "/planner/recurrence", recurrence, key())).status).toBe(201);
    // Asked of the clock itself, so there is a pass to wait for.
    await (m.areas.find((area) => area.id === "tickets") as unknown as { clock: { pass(): Promise<void> } }).clock.pass();
    expect(await m.pipeline.list()).toEqual([]);
    expect(await call("PATCH", "/settings/planner", { enabled: true }, { "if-match": "1" })).toMatchObject({ status: 200 });
    await vi.waitFor(async () => expect((await m.pipeline.list()).map((task) => task.title)).toContain("Standup"));
  });
});

describe("the GitHub accounts", () => {
  const PR = "/github/prs/acme/web/7/comments";
  const key = (value: string) => ({ "idempotency-key": value });

  it("are routed by repository, refused where none is chosen, and swapped with no restart", async () => {
    const { m, call, calls } = await machine({ GITHUB_TOKEN: OLD });
    const body = { body: "Looks good" };
    // One account: every repository is its own.
    await call("POST", PR, body, key("a"));
    expect(calls.findLast((c) => c.path.startsWith("/repos/acme/web/issues/7"))?.authorization).toContain(OLD);
    const ids: string[] = [];
    for (const token of [NEW, "ghp_third0123456789abcdef"]) ids.push(((await call("POST", "/settings/credentials", { kind: "github", host: "github.com", token })).body as unknown as { id: string }).id);
    expect((await call("GET", "/github/accounts")).body).toMatchObject({ accounts: [{ id: ids[0] }, { id: ids[1] }, { id: "env-github" }] });
    // Two, and none chosen: not a guess. The core route of another area says the same.
    expect(await call("POST", PR, body, key("b"))).toMatchObject({ status: 409, body: { error: "no_account" } });
    expect(await call("POST", "/github/prs/acme/web/7/ready")).toMatchObject({ status: 409, body: { error: "no_account" } });
    expect(await call("PUT", "/github/accounts/owners/github.com/acme", { account: ids[0] })).toMatchObject({ status: 200 });
    const before = calls.length;
    await call("POST", PR, body, key("c"));
    const sent = calls.slice(before).filter((c) => c.path.startsWith("/repos/acme/web/issues/7"));
    expect(sent.length).toBeGreaterThan(0);
    expect(sent.every((c) => c.authorization.includes(NEW))).toBe(true);
    expect(await m.live.routed.tokenOf("acme/web")).toBe(NEW);
    // The choice is kept by the database, and git is led to the machine's own answer.
    expect((await m.live.picks.all()).owners).toEqual({ "github.com/acme": ids[0] });
    expect(process.env.LUNA_GIT_CREDENTIAL_SOCKET).toBeTruthy();
    expect(Object.values(process.env).some((value) => value?.includes("credential-helper.mjs"))).toBe(true);
    expect(JSON.stringify(process.env)).not.toContain(NEW);
  });

  it("stop every pass that writes when another account is chosen, as another credential does: no pass goes on as two accounts", async () => {
    const { m, call } = await machine({ GITHUB_TOKEN: OLD });
    await call("POST", "/settings/credentials", { kind: "github", host: "github.com", token: NEW });
    for (const [path, account] of [["owners/github.com/acme", "env-github"], ["repos/github.com/acme/web", "env-github"], ["repos/github.com/acme/web", null]] as const) {
      const passes = [m.githubFence.pass(), m.prWatch.fence.pass(), m.pulls.fence.pass(), m.replies.fence.pass()];
      expect(await call("PUT", `/github/accounts/${path}`, { account })).toMatchObject({ status: 200 });
      expect(passes.map((pass) => pass.ended), path).toEqual([true, true, true, true]);
    }
    // One that is refused changes nothing.
    const pass = m.githubFence.pass();
    expect((await call("PUT", "/github/accounts/owners/github.com/acme", { account: "nobody" })).status).toBe(404);
    expect(pass.ended).toBe(false);
  });

  it("do not end a pass that began after the change, when GitHub says late whose the new token is", async () => {
    let release = (): void => {};
    const held = new Promise<void>((resolve) => void (release = resolve));
    let hold = false;
    const { m, call } = await machine({ GITHUB_TOKEN: OLD }, { holdUser: (token) => (hold && token.includes(NEW) ? held : undefined) });
    // Whose the old token is, is known: the new one is another user's, and its answer is what will come late.
    await vi.waitFor(() => expect(m.serviceCredentials.list().find((c) => c.id === "env-github")?.identity).not.toBeNull());
    hold = true;
    const first = m.githubFence.pass();
    expect((await call("PUT", "/settings/credentials/env-github", { kind: "github", host: "github.com", token: NEW })).status).toBe(200);
    expect(first.ended).toBe(true);
    // A pass of the new configuration, begun while the identity is still being asked.
    const second = m.githubFence.pass();
    release();
    await vi.waitFor(() => expect(m.serviceCredentials.list().find((c) => c.id === "env-github")?.identity).not.toBeNull());
    await new Promise((resolve) => setTimeout(resolve, 50));
    expect(second.ended).toBe(false);
  });

  it("do end a pass that began after the change, when the late identity is another user's and took a choice away", async () => {
    let release = (): void => {};
    const held = new Promise<void>((resolve) => void (release = resolve));
    let hold = false;
    const { m, call } = await machine({ GITHUB_TOKEN: OLD }, { holdUser: (token) => (hold && token.includes(NEW) ? held : undefined) });
    await vi.waitFor(() => expect(m.serviceCredentials.list().find((c) => c.id === "env-github")?.identity).not.toBeNull());
    await m.live.picks.setRepo("github.com", "acme", "web", "env-github");
    hold = true;
    expect((await call("PUT", "/settings/credentials/env-github", { kind: "github", host: "github.com", token: NEW })).status).toBe(200);
    const second = m.githubFence.pass();
    release();
    await vi.waitFor(() => expect(second.ended).toBe(true));
    expect((await m.live.picks.all()).repos).toEqual({});
  });

  it("stop the watches' passes when one changes, and not when an area goes off: they belong to a run under way", async () => {
    const { m, call } = await machine({ GITHUB_TOKEN: OLD });
    const first = m.githubFence.pass();
    await call("PUT", "/settings/credentials/env-github", { kind: "github", host: "github.com", token: NEW });
    expect(first.ended).toBe(true);
    const second = m.githubFence.pass();
    const { rev } = m.settings.get("tickets");
    expect(await call("PATCH", "/settings/tickets", { enabled: false }, { "if-match": String(rev) })).toMatchObject({ status: 200 });
    expect(second.ended).toBe(false);
  });
});

describe("a card and the switches", () => {
  /** A card as it stands in `state`, in the queue of the slots. */
  async function cardAt(m: Awaited<ReturnType<typeof machine>>["m"], state: string): Promise<string> {
    const { id } = await m.pipeline.createTask({ title: "Login", repoPath: "/r/a", ...(state === "pr_watch" ? { route: "review" as const, source: { kind: "github_pr" as const, repo: "acme/web", number: 7, url: "https://github.com/acme/web/pull/7", headRef: "luna/login", baseRef: "main" } as never } : {}) });
    await m.db.query("update tasks set state = $2, queued = $3, queued_at = now(), branch = 'luna/login', worktree_path = '/w/login' where id = $1", [id, state, state !== "pr_watch"]);
    return id;
  }
  /** The machine's CI watch over its own GitHub port and fence, as `stages.ts` builds it (agents are off here, so it is a stub otherwise). */
  const watchCi = (m: Awaited<ReturnType<typeof machine>>["m"]) =>
    void (m.real.ci_watch = ciWatchRunner({ git: gitPort, process: processPort, github: m.github, ...githubWatchOf(m), slugOf: async () => "acme/web", parentRef: async () => null, pollMs: 5, graceMs: 0, runPack: async () => ({ outcome: "fail" }) }));
  const off = (m: Awaited<ReturnType<typeof machine>>["m"], call: Awaited<ReturnType<typeof machine>>["call"], area: "github" | "tickets", enabled = false) => call("PATCH", `/settings/${area}`, { enabled }, { "if-match": String(m.settings.get(area).rev) });
  const notes = async (m: Awaited<ReturnType<typeof machine>>["m"], id: string) => (await m.pipeline.events(id)).filter((e) => e.kind === "stage.note").map((e) => String(e.payload.note));

  it("at ci_watch goes on with every area off", async () => {
    const { m, call } = await machine({ GITHUB_TOKEN: OLD });
    watchCi(m);
    for (const area of ["tickets", "github"] as const) expect(await off(m, call, area)).toMatchObject({ status: 200 });
    const id = await cardAt(m, "ci_watch");
    await m.pipeline.budgetsChanged();
    await vi.waitFor(async () => expect((await m.pipeline.stageRuns(id)).filter((run) => run.stage === "ci_watch")).toMatchObject([{ outcome: "pass" }]));
    // The run's outcome is kept just before the card moves.
    await vi.waitFor(async () => expect((await m.pipeline.get(id)).state).not.toBe("ci_watch"));
  });

  it.each([
    ["none", {}, /no GitHub token/],
    ["two and none chosen", { second: true }, /no GitHub account is chosen/],
  ])("at ci_watch that needs an account (%s) stops and says why", async (_, given: { second?: boolean }, why) => {
    const { m, call } = await machine({ GITHUB_TOKEN: OLD });
    if (given.second) for (const token of [NEW, "ghp_third0123456789abcdef"]) await call("POST", "/settings/credentials", { kind: "github", host: "github.com", token });
    else expect((await call("DELETE", "/settings/credentials/env-github")).status).toBe(204);
    watchCi(m);
    const id = await cardAt(m, "ci_watch");
    await m.pipeline.budgetsChanged();
    await vi.waitFor(async () => expect((await m.pipeline.get(id)).state).toBe("escalated"));
    expect(JSON.stringify((await m.pipeline.approvals(id)).at(-1)?.requested)).toMatch(why);
  });

  it("at shipping that has no account says why on itself, at each try, and goes on once there is one", async () => {
    const { m, call, calls } = await machine({ GITHUB_TOKEN: OLD });
    expect((await call("DELETE", "/settings/credentials/env-github")).status).toBe(204);
    const monitor = shipMonitor({ git: gitPort, process: processPort, freezePort, github: m.github, ...githubWatchOf(m), stateDir: m.config.stateDir, policies: m.policies, evidence: { load: async () => null, save: async () => {}, publish: async () => ({ published: false }) } as never, pollMs: 5 });
    m.real.shipping = (context) => monitor(context, { slug: "acme/web", number: 7, url: "https://github.com/acme/web/pull/7" });
    const id = await cardAt(m, "shipping");
    await m.pipeline.budgetsChanged();
    await vi.waitFor(async () => expect((await notes(m, id)).filter((note) => /could not read the PR: .*no GitHub token/.test(note)).length).toBeGreaterThan(0));
    expect((await m.pipeline.get(id)).state).toBe("shipping");
    // With an account it asks GitHub again by itself.
    await call("PUT", "/settings/credentials/env-github", { kind: "github", host: "github.com", token: NEW });
    const said = (await notes(m, id)).length;
    await vi.waitFor(async () => expect(calls.some((c) => c.path.startsWith("/repos/acme/web/pulls/7") && c.authorization.includes(NEW))).toBe(true));
    expect((await notes(m, id)).slice(said + 1).join()).not.toMatch(/no GitHub token/);
  });

  it("that a session holds with an open PR says that its merge can't be seen, once per reason, and nothing with no PR", async () => {
    const { m, call } = await machine({ GITHUB_TOKEN: OLD });
    const hold = async (pr: boolean) => {
      const { id } = await m.pipeline.createTask({ title: "Login", repo: "github.com/acme/web", source: { kind: "luna", by: "person" } });
      const sessionId = crypto.randomUUID();
      expect((await call("POST", `/tasks/${id}/session`, { sessionId, agent: "codex", client: "notch" })).status).toBe(201);
      const open = () => call("PATCH", `/tasks/${id}/session`, { sessionId, reportKey: crypto.randomUUID(), branch: "luna/login", pr: { repo: "github.com/acme/web", number: pr ? 7 : 8, state: "open" } });
      if (pr) expect((await open()).status).toBe(200);
      return { id, open };
    };
    const [held, bare] = [await hold(true), await hold(false)];
    expect(await notes(m, held.id)).toEqual([]);
    await off(m, call, "github");
    await vi.waitFor(async () => expect(await notes(m, held.id)).toEqual([expect.stringMatching(/^the merge can't be seen: settings\/github is off/)]));
    await held.open();
    await off(m, call, "tickets");
    // One whose PR comes while it is off says so too.
    expect(await notes(m, bare.id)).toEqual([]);
    // Its own pull request: one another session holds is refused (M6).
    expect((await bare.open()).status).toBe(200);
    await vi.waitFor(async () => expect(await notes(m, bare.id)).toHaveLength(1));
    expect(await notes(m, held.id)).toHaveLength(1);
    await off(m, call, "github", true);
    await vi.waitFor(async () => expect((await notes(m, held.id)).at(-1)).toMatch(/^the merge can be seen again/));
    await call("DELETE", "/settings/credentials/env-github");
    await vi.waitFor(async () => expect((await notes(m, held.id)).at(-1)).toMatch(/^the merge can't be seen: there is no GitHub account/));
    expect(await notes(m, held.id)).toHaveLength(3);
    // Turning an area off waits for the pass under way, and GitHub's searches are 2 s apart.
  }, 20_000);

  it("at pr_watch says on itself that nobody watches its PR, once, and that the watch is back", async () => {
    const { m, call } = await machine({ GITHUB_TOKEN: OLD });
    const id = await cardAt(m, "pr_watch");
    await off(m, call, "github");
    await vi.waitFor(async () => expect(await notes(m, id)).toEqual([expect.stringMatching(/^paused: .*settings\/github/)]));
    await off(m, call, "tickets");
    expect(await notes(m, id)).toHaveLength(1);
    // One that comes to wait while it is off says so too.
    const later = await cardAt(m, "pr_watch");
    await m.pipeline.record(later, "transition", { from: "shipping", to: "pr_watch" });
    await vi.waitFor(async () => expect(await notes(m, later)).toEqual([expect.stringMatching(/^paused: /)]));
    await off(m, call, "github", true);
    await vi.waitFor(async () => expect((await notes(m, id)).at(-1)).toMatch(/^the PR watch is on again/));
    // Another reason is another note.
    await call("DELETE", "/settings/credentials/env-github");
    await vi.waitFor(async () => expect((await notes(m, id)).at(-1)).toMatch(/^paused: .*no GitHub account/));
    expect(await notes(m, id)).toHaveLength(3);
  });
});

describe("the inbox, the floor and the jobs", () => {
  it("are served over the machine's own parts, with what a ticket can be asked, and name a repository by its name", async () => {
    const { m, call } = await machine();
    const said: string[] = [];
    const off = m.bus.subscribe((message) => void said.push(message.type));
    const { id } = await m.pipeline.createTask({ title: "Login", repoPath: "/r/a" });
    await m.db.query("update tasks set state = 'awaiting_approval' where id = $1", [id]);
    await m.db.query("insert into approvals (task_id, kind, requested) values ($1, 'awaiting_approval', '{}')", [id]);
    const { rev } = m.settings.get("inbox");
    expect(await call("PATCH", "/settings/inbox", { enabled: true, values: { muted: ["pr"] } }, { "if-match": String(rev) })).toMatchObject({ status: 200, body: { values: { muted: ["pr"] } } });
    await vi.waitFor(async () => {
      const { items } = (await call("GET", "/inbox")).body as unknown as { items: Array<{ key: string; taskId: string; split: string; actions: Array<{ id: string; allowed: boolean }> }> };
      const item = items.find((one) => one.taskId === id);
      expect(item).toMatchObject({ key: `task:${id}`, split: "approve" });
      expect(item!.actions).toEqual((await m.serialize(await m.pipeline.get(id))).actions);
    });
    expect((await call("GET", "/digest")).status).toBe(200);
    expect((await call("GET", "/notices")).status).toBe(200);
    expect((await call("GET", "/floor")).body).toMatchObject({ slots: expect.anything(), running: [], errors: expect.anything() });
    // A key is required, and a name no checkout has is refused before anything starts.
    expect(await call("POST", "/jobs", { kind: "design_audit", input: { repo: "github.com/acme/none" } })).toMatchObject({ status: 428 });
    expect((await call("POST", "/jobs", { kind: "design_audit", input: { repo: "github.com/acme/none" } }, { "idempotency-key": "j" })).status).toBeGreaterThanOrEqual(400);
    await vi.waitFor(() => expect(said).toEqual(expect.arrayContaining(["inbox.changed"])));
    off();
  });
});
