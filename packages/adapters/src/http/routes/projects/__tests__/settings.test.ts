import { TestPipeline } from "@hardness/testing/pipeline";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { CredentialRefused, type Identify, type ServiceCredential, ServiceCredentials } from "@hardness/application/projects";
import { Pipeline } from "@hardness/application/pipeline";
import { StubStages } from "@hardness/application/pipeline";
import { DEFAULT_POLICY } from "@hardness/domain/projects";
import { givenCredential, memoryCredentials } from "@hardness/testing/credentials";
import { testSettings } from "@hardness/testing/settings";
import { createApp } from "../../../app.ts";
import type { Area } from "../../../area.ts";
import { Bus } from "../../../bus.ts";
import { createOpenApiRouter } from "../../../openapi/router.ts";
import { capabilitiesRoutes, settingsErrors, settingsRoutes } from "../settings.routes.ts";

const API = "s3cret";
const GITHUB = "ghp_0123456789abcdefWXYZ";
const JIRA = "ATATT-0123456789abcdefJIRA";
const SLACK = ["xoxp-0123456789abcdefUSER", "xapp-0123456789abcdefAPPP", "xoxb-0123456789abcdefBOTT"] as const;
const ENV = "ghp_env0123456789abcdENVV";
const SECRETS = [GITHUB, JIRA, ...SLACK, ENV];

async function setup(options: { token?: string | null; identify?: Identify; given?: ServiceCredential[]; areas?: Area[] } = {}) {
  const token = options.token === undefined ? API : options.token;
  let n = 0;
  const credentials = new ServiceCredentials({ store: memoryCredentials(), given: options.given ?? [givenCredential("github", { token: ENV })], identify: options.identify ?? (async () => ({ identity: { id: 1, login: "ada" }, scopes: ["repo"], expiresAt: null })), mint: () => `c${++n}` });
  const settings = await testSettings(["github"]);
  const routes = createOpenApiRouter();
  const own: Area = { id: "settings", routes, onError: settingsErrors };
  const areas = [...(options.areas ?? []), own];
  routes.route("/", capabilitiesRoutes({ version: "v1", settings, credentials, areas: () => areas }));
  routes.route("/", settingsRoutes({ settings, credentials, tokenConfigured: token !== null }));
  const pipeline = new TestPipeline({} as never, new StubStages().runnerFor, { inline: true, policies: { for: async () => DEFAULT_POLICY }, hasConfig: () => true });
  const app = createApp({ db: {} as never, pipeline, bus: new Bus(), access: { host: "127.0.0.1", port: 4317, token }, areas });
  const call = async (method: string, path: string, body?: unknown, headers: Record<string, string> = {}) => {
    const response = await app.request(path, { method, headers: { ...(token ? { authorization: `Bearer ${token}` } : {}), ...(body === undefined ? {} : { "content-type": "application/json" }), ...headers }, ...(body === undefined ? {} : { body: typeof body === "string" ? body : JSON.stringify(body) }) });
    const text = await response.text();
    return { status: response.status, text, body: (text ? JSON.parse(text) : null) as Record<string, never>, headers: response.headers };
  };
  return { call, credentials, settings };
}

const printed: string[] = [];
beforeEach(() => {
  printed.length = 0;
  for (const level of ["log", "warn", "error", "info", "debug"] as const) vi.spyOn(console, level).mockImplementation((...args: unknown[]) => void printed.push(args.map((a) => (a instanceof Error ? `${a.stack} ${JSON.stringify(a)}` : typeof a === "string" ? a : JSON.stringify(a))).join(" ")));
});
afterEach(() => {
  vi.restoreAllMocks();
});

describe("no secret leaves", () => {
  it("in any answer, error or log line, on every route and in every way a body can be wrong", async () => {
    let fail = false;
    const { call } = await setup({ identify: async (c) => (fail ? Promise.reject(new CredentialRefused("unauthorized", `refused ${Object.values(c.secrets).join(" ")}`)) : Promise.reject(new Error(`boom ${JSON.stringify(c)}`))) });
    const answers: string[] = [];
    const say = async (...args: Parameters<typeof call>) => {
      const answer = await call(...args);
      answers.push(answer.text);
      return answer;
    };
    await say("GET", "/settings/credentials");
    await say("POST", "/settings/credentials/env-github/test");
    const github = await say("POST", "/settings/credentials", { kind: "github", host: "github.com", token: GITHUB });
    await say("POST", "/settings/credentials", { kind: "jira", site: "acme.atlassian.net", email: "me@acme.com", token: JIRA });
    await say("POST", "/settings/credentials", { kind: "slack", userToken: SLACK[0], appToken: SLACK[1], botToken: SLACK[2] });
    for (const bad of [
      { kind: "github", host: "evil.com", token: GITHUB },
      { kind: "github", token: GITHUB },
      { kind: "github", host: "github.com", token: `${GITHUB} with space` },
      { kind: "github", host: "github.com", token: GITHUB, [JIRA]: 1 },
      { kind: "github", host: "github.com", token: GITHUB, nested: { [SLACK[0]]: GITHUB } },
      { kind: GITHUB, host: "github.com", token: GITHUB },
      { kind: "jira", site: `https://${JIRA}@evil.com`, email: "me@acme.com", token: JIRA },
      { kind: "jira", site: "acme.atlassian.net", email: JIRA, token: JIRA },
      { kind: "slack", userToken: [SLACK[0]] },
    ])
      expect((await say("POST", "/settings/credentials", bad)).status).toBe(400);
    expect((await say("POST", "/settings/credentials", `{"kind":"github","token":"${GITHUB}"`)).status).toBe(400);
    await say("PUT", `/settings/credentials/${github.body.id}`, { kind: "github", host: "github.com", token: GITHUB });
    await say("PUT", `/settings/credentials/${GITHUB}`, { kind: "github", host: "github.com", token: GITHUB });
    for (const id of ["c1", "c2", "c3", "env-github"]) await say("POST", `/settings/credentials/${id}/test`);
    fail = true;
    for (const id of ["c1", "c2", "c3", "env-github"]) await say("POST", `/settings/credentials/${id}/test`);
    await say("GET", "/settings/credentials");
    await say("GET", "/settings/github");
    await say("PATCH", "/settings/github", { values: { token: GITHUB } }, { "if-match": "1" });
    await say("GET", "/capabilities");
    await say("DELETE", "/settings/credentials/c1");
    await say("GET", "/settings/credentials");
    for (const secret of SECRETS) for (const text of [...answers, ...printed]) expect(text).not.toContain(secret);
    expect(answers.filter((text) => text.includes("invalid_request")).length).toBeGreaterThan(5);
  });

  it("and the answers are not kept by a cache", async () => {
    const { call } = await setup();
    expect((await call("GET", "/settings/credentials")).headers.get("cache-control")).toBe("no-store");
  });
});

describe("with no machine token", () => {
  it("closes every credentials route with 401 token_required, before the body is read, and leaves the rest open", async () => {
    const { call, credentials } = await setup({ token: null });
    for (const [method, path, body] of [
      ["GET", "/settings/credentials"],
      ["POST", "/settings/credentials", { kind: "github", host: "github.com", token: GITHUB }],
      ["POST", "/settings/credentials", { nothing: true }],
      ["PUT", "/settings/credentials/env-github", { kind: "github", host: "github.com", token: GITHUB }],
      ["DELETE", "/settings/credentials/env-github"],
      ["POST", "/settings/credentials/env-github/test"],
    ] as const)
      expect(await call(method, path, body), `${method} ${path}`).toMatchObject({ status: 401, body: { error: "token_required" } });
    expect(credentials.list().map((c) => c.id)).toEqual(["env-github"]);
    expect((await call("GET", "/settings/github")).status).toBe(200);
    expect((await call("GET", "/capabilities")).status).toBe(200);
  });

  it("a wrong token is still unauthorized", async () => {
    const { call } = await setup();
    expect(await call("GET", "/settings/credentials", undefined, { authorization: "Bearer no" })).toMatchObject({ status: 401, body: { error: "unauthorized" } });
  });
});

describe("the credentials routes", () => {
  it("store, show, replace and delete one", async () => {
    const { call, credentials } = await setup();
    expect((await call("GET", "/settings/credentials")).body.credentials).toMatchObject([{ id: "env-github", source: "env", last4: "ENVV", updatedAt: null }]);
    const made = await call("POST", "/settings/credentials", { kind: "github", host: "github.com", token: ` ${GITHUB}\n` });
    expect(made.status).toBe(201);
    expect(made.body).toEqual({ id: "c1", kind: "github", set: true, last4: "WXYZ", source: "store", host: "github.com", identity: null, scopes: null, updatedAt: expect.any(String), problem: null, notice: expect.stringMatching(/2 GitHub accounts.*choose/) });
    expect(credentials.primary("github")?.secrets.token).toBe(GITHUB);
    expect((await call("GET", "/settings/credentials")).body.credentials).toMatchObject([{ id: "c1" }, { id: "env-github" }]);
    expect(await call("PUT", "/settings/credentials/env-github", { kind: "github", host: "github.com", token: GITHUB })).toMatchObject({ status: 200, body: { id: "env-github", source: "store" } });
    expect(await call("PUT", "/settings/credentials/c1", { kind: "slack", userToken: SLACK[0] })).toMatchObject({ status: 400, body: { error: "kind_mismatch" } });
    expect((await call("DELETE", "/settings/credentials/c1")).status).toBe(204);
    expect(await call("DELETE", "/settings/credentials/c1")).toMatchObject({ status: 404, body: { error: "not_found" } });
    for (const [method, path] of [["PUT", "/settings/credentials/nope"], ["POST", "/settings/credentials/nope/test"]] as const) expect((await call(method, path, method === "PUT" ? { kind: "github", host: "github.com", token: GITHUB } : undefined)).status).toBe(404);
  });

  it("say at once what a second GitHub account does, and say nothing of it for the only one or for another kind", async () => {
    const alone = await setup({ given: [] });
    expect((await alone.call("POST", "/settings/credentials", { kind: "github", host: "github.com", token: GITHUB })).body).not.toHaveProperty("notice");
    expect((await alone.call("POST", "/settings/credentials", { kind: "jira", site: "acme.atlassian.net", email: "me@acme.com", token: JIRA })).body).not.toHaveProperty("notice");
    const two = await alone.call("POST", "/settings/credentials", { kind: "github", host: "github.com", token: ENV });
    expect(two.body.notice).toMatch(/until an account is chosen.*refused/);
  });

  it("refuse a host that is not the kind's own", async () => {
    const { call } = await setup();
    for (const body of [{ kind: "github", host: "ghe.acme.com", token: GITHUB }, { kind: "github", host: "", token: GITHUB }, { kind: "jira", site: "http://acme.atlassian.net", email: "a@b.co", token: JIRA }]) expect(await call("POST", "/settings/credentials", body)).toMatchObject({ status: 400, body: { error: "unsupported_host" } });
    expect(await call("POST", "/settings/credentials", { kind: "slack", userToken: SLACK[0], host: "evil.com" })).toMatchObject({ status: 400, body: { error: "invalid_request" } });
  });

  it("answer a test as the contract's table says", async () => {
    const { call } = await setup();
    await call("POST", "/settings/credentials", { kind: "github", host: "github.com", token: GITHUB });
    expect(await call("POST", "/settings/credentials/c1/test")).toMatchObject({ status: 200, body: { ok: true, identity: { id: 1, login: "ada" }, scopes: ["repo"], expiresAt: null } });
    await call("POST", "/settings/credentials", { kind: "github", host: "github.com", token: `${GITHUB}2` });
    expect(await call("POST", "/settings/credentials/c2/test")).toMatchObject({ status: 409, body: { error: "identity_taken", message: expect.stringContaining("c1") } });
    await call("POST", "/settings/credentials", { kind: "jira", site: "acme.atlassian.net", email: "me@acme.com", token: JIRA });
    await call("PUT", "/settings/credentials/c3", { kind: "jira", site: "other.atlassian.net", email: "me@acme.com" });
    expect(await call("POST", "/settings/credentials/c3/test")).toMatchObject({ status: 409, body: { error: "no_secret" } });
    const refused = await setup({ identify: async () => Promise.reject(new CredentialRefused("missing_scope", "no")) });
    expect(await refused.call("POST", "/settings/credentials/env-github/test")).toMatchObject({ status: 200, body: { ok: false, error: "missing_scope", message: "no" } });
  });
});

describe("the settings routes", () => {
  it("need If-Match, and answer a stale one with the area as it is", async () => {
    const { call } = await setup();
    expect(await call("GET", "/settings/github")).toMatchObject({ status: 200, body: { area: "github", rev: 1, enabled: true, decided: true, values: {} } });
    expect(await call("PATCH", "/settings/github", { enabled: false })).toMatchObject({ status: 428, body: { error: "precondition_required" } });
    for (const wrong of ['"1"', "W/1", "-1", "x"]) expect(await call("PATCH", "/settings/github", { enabled: false }, { "if-match": wrong }), wrong).toMatchObject({ status: 400 });
    expect(await call("PATCH", "/settings/github", { enabled: false }, { "if-match": "1" })).toMatchObject({ status: 200, body: { rev: 2, enabled: false } });
    expect(await call("PATCH", "/settings/github", { enabled: true }, { "if-match": "1" })).toMatchObject({ status: 409, body: { error: "stale_rev", current: { area: "github", rev: 2, enabled: false } } });
    expect(await call("PATCH", "/settings/github", { values: { host: "evil.com" } }, { "if-match": "2" })).toMatchObject({ status: 400, body: { error: "invalid_request" } });
    expect(await call("PATCH", "/settings/github", { rev: 9 }, { "if-match": "2" })).toMatchObject({ status: 400 });
  });

  it("know the contract's areas and no other", async () => {
    const { call } = await setup();
    for (const area of ["github", "jira", "slack", "tickets", "planner", "budgets", "inbox", "machine"]) expect((await call("GET", `/settings/${area}`)).status, area).toBe(200);
    expect((await call("GET", "/settings/nope")).status).toBe(404);
    expect((await call("PATCH", "/settings/nope", { enabled: true }, { "if-match": "1" })).status).toBe(404);
  });
});

describe("GET /capabilities", () => {
  it("has the version, each area's switch and what is configured, with an area's own entry over it", async () => {
    const { call, credentials } = await setup({ areas: [{ id: "jobs", capabilities: () => ({ id: "jobs", enabled: true }) }, { id: "quiet" }, { id: "slack", capabilities: async () => ({ id: "slack", enabled: true, workspaces: ["T9"] }) }] });
    await call("POST", "/settings/credentials", { kind: "jira", site: "acme.atlassian.net", email: "me@acme.com", token: JIRA });
    expect(credentials.active("jira")).toHaveLength(1);
    const { status, body } = await call("GET", "/capabilities");
    expect(status).toBe(200);
    expect(body).toEqual({
      version: "v1",
      areas: [
        { id: "github", enabled: true, accounts: ["env-github"] },
        { id: "jira", enabled: false, sites: ["https://acme.atlassian.net"] },
        { id: "slack", enabled: true, workspaces: ["T9"] },
        { id: "tickets", enabled: false }, { id: "planner", enabled: false }, { id: "budgets", enabled: false }, { id: "inbox", enabled: false }, { id: "machine", enabled: false },
        { id: "docker", enabled: false },
        { id: "jobs", enabled: true },
      ],
    });
  });
});
