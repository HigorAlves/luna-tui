import { describe, expect, it } from "vitest";

import { HostNotAllowedError, RedirectRefusedError, boundFetch } from "../bound-fetch.ts";

const SECRET = "Bearer ghp_0123456789abcdefghij";
function fake(answers: Record<string, () => Response>) {
  const calls: Array<{ url: string; method: string; authorization: string | null; redirect: string | undefined }> = [];
  const doFetch = (async (input: string, init: RequestInit = {}) => {
    const headers = new Headers(init.headers);
    calls.push({ url: input, method: init.method ?? "GET", authorization: headers.get("authorization"), redirect: init.redirect });
    return answers[input]?.() ?? new Response("{}", { status: 200 });
  }) as unknown as typeof fetch;
  return { calls, doFetch };
}
const redirect = (to: string, status = 302) => () => new Response(null, { status, headers: { location: to } });

describe("boundFetch", () => {
  it("sends the secret to its host over https, and asks for no redirect", async () => {
    const { calls, doFetch } = fake({});
    await boundFetch({ hosts: ["api.github.com"], fetch: doFetch })("https://api.github.com/user", { headers: { Authorization: SECRET } });
    expect(calls).toEqual([{ url: "https://api.github.com/user", method: "GET", authorization: SECRET, redirect: "manual" }]);
  });

  it.each(["http://api.github.com/user", "https://evil.com/user", "https://api.github.com.evil.com/", "https://api.github.com@evil.com/", "https://api.github.com:8443/", "https://user:pw@api.github.com/", "https://evil.com/?api.github.com"])("refuses %s before anything is sent", async (url) => {
    const { calls, doFetch } = fake({});
    await expect(boundFetch({ hosts: ["api.github.com"], fetch: doFetch })(url, { headers: { Authorization: SECRET } })).rejects.toThrow();
    expect(calls).toEqual([]);
  });

  it("takes every host under a dotted rule, and not one that only ends alike", async () => {
    const { doFetch } = fake({});
    const bound = boundFetch({ hosts: ["example.com", ".example.com"], fetch: doFetch });
    await expect(bound("https://files.example.com/x")).resolves.toBeInstanceOf(Response);
    await expect(bound("https://evilexample.com/x")).rejects.toBeInstanceOf(HostNotAllowedError);
  });

  it.each([301, 302, 303, 307, 308])("does not follow a %i, to another host or to the same", async (status) => {
    for (const to of ["https://evil.com/steal", "https://acme.atlassian.net/elsewhere"]) {
      const { calls, doFetch } = fake({ "https://acme.atlassian.net/rest": redirect(to, status) });
      await expect(boundFetch({ hosts: ["acme.atlassian.net"], fetch: doFetch })("https://acme.atlassian.net/rest", { headers: { Authorization: SECRET } })).rejects.toBeInstanceOf(RedirectRefusedError);
      expect(calls).toHaveLength(1);
    }
  });

  it("follows a read without the secret when asked to, and never a write, plain http or a loop", async () => {
    const { calls, doFetch } = fake({ "https://api.github.com/logs": redirect("https://blob.example.com/signed"), "https://api.github.com/plain": redirect("http://blob.example.com/"), "https://api.github.com/loop": redirect("https://blob.example.com/loop"), "https://blob.example.com/loop": redirect("https://blob.example.com/loop") });
    const bound = boundFetch({ hosts: ["api.github.com"], redirects: "without-secret", fetch: doFetch });
    expect((await bound("https://api.github.com/logs", { headers: { Authorization: SECRET } })).status).toBe(200);
    expect(calls[1]).toMatchObject({ url: "https://blob.example.com/signed", authorization: null });
    expect((await bound("https://api.github.com/logs", { method: "POST", headers: { Authorization: SECRET }, body: "{}" })).status).toBe(410);
    expect(calls.filter((c) => c.method === "POST")).toHaveLength(1);
    expect((await bound("https://api.github.com/plain")).status).toBe(410);
    expect((await bound("https://api.github.com/loop")).status).toBe(410);
    expect(calls.some((c) => c.url.startsWith("http:"))).toBe(false);
  });

  it("answers the redirect itself when asked to, with nothing sent on", async () => {
    const { calls, doFetch } = fake({ "https://example.com/api/x": redirect("https://evil.com/") });
    expect((await boundFetch({ hosts: ["example.com"], redirects: "answer", fetch: doFetch })("https://example.com/api/x", { method: "POST", headers: { Authorization: SECRET } })).status).toBe(302);
    expect(calls).toHaveLength(1);
  });

  it("says the host and nothing of the request", async () => {
    const { doFetch } = fake({});
    const error = await boundFetch({ hosts: ["api.github.com"], fetch: doFetch })("https://evil.com/?token=ghp_0123456789abcdefghij", { headers: { Authorization: SECRET } }).catch((e: Error) => e);
    expect((error as Error).message).toBe("refused to send a credential to evil.com");
  });
});
