import { describe, expect, it } from "vitest";

import { CredentialRefused } from "../../application/service-credentials.ts";
import { givenCredential } from "../../test/credentials.ts";
import { identify } from "./identify.ts";

const TOKEN = "tok_0123456789abcdefghij";
function ask(answer: Response | Error, credential: Parameters<ReturnType<typeof identify>>[0], now = new Date("2026-06-01")) {
  const calls: Array<{ url: string; authorization: string | null; redirect: string | undefined }> = [];
  const fake = (async (url: string, init: RequestInit) => {
    calls.push({ url, authorization: new Headers(init.headers).get("authorization"), redirect: init.redirect });
    if (answer instanceof Error) throw answer;
    return answer;
  }) as unknown as typeof fetch;
  return { calls, result: identify({ fetch: fake, now: () => now })(credential) };
}
const json = (body: unknown, init: ResponseInit = {}) => new Response(JSON.stringify(body), { status: 200, ...init });
const github = givenCredential("github", { token: TOKEN });
const jira = givenCredential("jira", { token: TOKEN });
const slack = givenCredential("slack", { userToken: TOKEN });

describe("identify", () => {
  it("reads a GitHub account, its scopes and when the token expires, from api.github.com", async () => {
    const { calls, result } = ask(json({ id: 7, login: "ada" }, { headers: { "x-oauth-scopes": "repo, read:org", "github-authentication-token-expiration": "2027-01-31 00:00:00 UTC" } }), github);
    expect(await result).toEqual({ identity: { id: 7, login: "ada" }, scopes: ["repo", "read:org"], expiresAt: "2027-01-31T00:00:00.000Z" });
    expect(calls).toEqual([{ url: "https://api.github.com/user", authorization: `Bearer ${TOKEN}`, redirect: "manual" }]);
  });

  it("reads a Jira account at its site, or at api.atlassian.com with a cloud id", async () => {
    const one = ask(json({ accountId: "a1", displayName: "Ada", timeZone: "America/Sao_Paulo" }), jira);
    expect(await one.result).toEqual({ identity: { site: "https://acme.atlassian.net", accountId: "a1", displayName: "Ada", timeZone: "America/Sao_Paulo" }, scopes: null, expiresAt: null });
    expect(one.calls[0]?.url).toBe("https://acme.atlassian.net/rest/api/3/myself");
  });

  it("believes a cloud id only when Atlassian says it is the site's", async () => {
    const scoped = (baseUrl: string) => {
      const urls: string[] = [];
      const fake = (async (url: string) => (urls.push(url), json(url.endsWith("/serverInfo") ? { baseUrl } : { accountId: "a1" }))) as unknown as typeof fetch;
      return { urls, result: identify({ fetch: fake })({ ...jira, cloudId: "c-1" }) };
    };
    const good = scoped("https://acme.atlassian.net/");
    expect((await good.result).identity).toMatchObject({ site: "https://acme.atlassian.net", accountId: "a1" });
    expect(good.urls).toEqual(["https://api.atlassian.com/ex/jira/c-1/rest/api/3/serverInfo", "https://api.atlassian.com/ex/jira/c-1/rest/api/3/myself"]);
    await expect(scoped("https://other.atlassian.net").result).rejects.toMatchObject({ code: "unauthorized", message: expect.stringContaining("other.atlassian.net") });
  });

  it("reads a Slack workspace", async () => {
    const { calls, result } = ask(json({ ok: true, team_id: "T1", team: "Acme", user_id: "U1", user: "ada" }, { headers: { "x-oauth-scopes": "search:read" } }), slack);
    expect(await result).toEqual({ identity: { teamId: "T1", teamName: "Acme", userId: "U1", userName: "ada" }, scopes: ["search:read"], expiresAt: null });
    expect(calls[0]?.url).toBe("https://slack.com/api/auth.test");
  });

  it.each([
    ["unauthorized", github, json({}, { status: 401 })],
    ["expired", { ...github, expiresAt: "2026-01-01" }, json({}, { status: 401 })],
    ["missing_scope", github, json({}, { status: 403 })],
    ["rate_limited", github, json({}, { status: 403, headers: { "x-ratelimit-remaining": "0" } })],
    ["rate_limited", jira, json({}, { status: 429 })],
    ["unreachable", jira, json({}, { status: 502 })],
    ["unreachable", jira, new Response("<html>")],
    ["unreachable", github, new Error("ECONNREFUSED")],
    ["unauthorized", slack, json({ ok: false, error: "invalid_auth" })],
    ["expired", slack, json({ ok: false, error: "token_expired" })],
    ["missing_scope", slack, json({ ok: false, error: "missing_scope" })],
    ["rate_limited", slack, json({ ok: false, error: "ratelimited" })],
    ["unreachable", slack, json({ ok: false, error: "<script>" })],
  ] as const)("says %s", async (code, credential, answer) => {
    const error = await ask(answer, credential).result.catch((e: unknown) => e);
    expect(error).toBeInstanceOf(CredentialRefused);
    expect((error as CredentialRefused).code).toBe(code);
    expect((error as CredentialRefused).message).not.toContain(TOKEN);
  });

  it("follows no redirect, so the token goes nowhere else", async () => {
    for (const credential of [github, jira, slack]) {
      const { calls, result } = ask(new Response(null, { status: 302, headers: { location: "https://evil.com/" } }), credential);
      await expect(result).rejects.toMatchObject({ code: "unreachable" });
      expect(calls).toHaveLength(1);
    }
  });
});
