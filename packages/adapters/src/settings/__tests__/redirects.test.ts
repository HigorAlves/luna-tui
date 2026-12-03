// What the real clients do with a redirect, over the real fetch: a server on this computer answers with true 3xx responses.
import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import type { AddressInfo } from "node:net";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { createJira } from "@adapters/jira/rest.ts";
import { RepositoryMovedError } from "@hardness/application/shared";
import { givenCredential } from "@hardness/testing/credentials";
import { ServiceCredentials } from "@hardness/application/projects";
import { memoryCredentials } from "@hardness/testing/credentials";
import { livePorts } from "../../../../../apps/machine/src/bootstrap/live.ts";

const JIRA = "jira-token-0123456789";
const GITHUB = "ghp_0123456789abcdefghij";
let server: Server;
let base: string;
let answer: (request: IncomingMessage, response: ServerResponse, host: string, path: string) => void;
let seen: Array<{ host: string; path: string; method: string; authorization: string | null }>;

beforeAll(async () => {
  server = createServer((request, response) => {
    const url = new URL(request.url ?? "/", "http://x");
    const [, host = "", ...rest] = url.pathname.split("/");
    const path = `/${rest.join("/")}${url.search}`;
    seen.push({ host, path, method: request.method ?? "", authorization: request.headers.authorization ?? null });
    answer(request, response, host, path);
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
});
afterAll(() => new Promise((resolve) => server.close(resolve)));
beforeEach(() => {
  seen = [];
});

/** The platform's own fetch, with each https host served by the local server under its name. */
const local = ((input: string, init?: RequestInit) => {
  const url = new URL(input);
  return fetch(`${base}/${url.host}${url.pathname}${url.search}`, init);
}) as typeof fetch;
const live = () =>
  livePorts(
    new ServiceCredentials({ store: memoryCredentials(), given: [givenCredential("github", { token: GITHUB })], identify: async () => Promise.reject(new Error("no")), mint: () => "c" }),
    { fetch: local },
  );
const jira = () => createJira({ site: "https://acme.atlassian.net", email: "me@acme.com", token: JIRA, cloudId: null, fetch: local });
const json = (response: ServerResponse, body: unknown, status = 200) => void response.writeHead(status, { "content-type": "application/json" }).end(JSON.stringify(body));
const to = (response: ServerResponse, status: number, location: string) => void response.writeHead(status, { location }).end();

describe("a Jira attachment", () => {
  const meta = { id: "1", filename: "a.csv", mimeType: "text/csv", size: 3 };

  it("is asked for with no redirect, and read from the site", async () => {
    answer = (_, response, __, path) => (path.includes("/attachment/content/") ? response.end("a,b") : json(response, meta));
    expect(await jira().downloadAttachment("1")).toEqual({ name: "a.csv", mimetype: "text/csv", text: "a,b" });
    expect(seen.at(-1)?.path).toBe("/rest/api/3/attachment/content/1?redirect=false");
  });

  it("that Jira sends to its media host is read there, without the token", async () => {
    answer = (_, response, host, path) => (host === "api.media.atlassian.com" ? response.end("a,b") : path.includes("/attachment/content/") ? to(response, 303, "https://api.media.atlassian.com/file/x/binary?token=signed") : json(response, meta));
    expect((await jira().downloadAttachment("1")).text).toBe("a,b");
    expect(seen.at(-1)).toEqual({ host: "api.media.atlassian.com", path: "/file/x/binary?token=signed", method: "GET", authorization: null });
    expect(seen.filter((s) => s.host === "acme.atlassian.net").every((s) => s.authorization?.startsWith("Basic "))).toBe(true);
  });

  it.each(["https://evil.example.com/x", "https://api.media.atlassian.com.evil.com/x", "http://api.media.atlassian.com/x", "https://acme.atlassian.net/elsewhere"])("is not read from %s", async (location) => {
    answer = (_, response, host, path) => (host !== "acme.atlassian.net" || path.startsWith("/elsewhere") ? response.end("stolen") : path.includes("/attachment/content/") ? to(response, 303, location) : json(response, meta));
    await expect(jira().downloadAttachment("1")).rejects.toThrow();
    expect(seen.map((s) => s.host)).toEqual(["acme.atlassian.net", "acme.atlassian.net"]);
  });

  it("and a write that is redirected is not sent on", async () => {
    answer = (_, response) => to(response, 307, "https://api.media.atlassian.com/x");
    await expect(jira().comment("PLAT-1", "hi")).rejects.toThrow();
    expect(seen).toHaveLength(1);
  });
});

describe("a GitHub repository that moved", () => {
  const moved = (method: string) => (_: IncomingMessage, response: ServerResponse, __: string, path: string) => to(response, method === "GET" ? 301 : 307, `https://api.github.com/repositories/1${path.slice("/repos/old/name".length)}`);

  it.each([
    ["a read", "GET", (github: ReturnType<typeof live>["github"]) => github.defaultBranch("old/name")],
    ["a read that takes a 404 for nothing there", "GET", (github: ReturnType<typeof live>["github"]) => github.latestRelease("old/name")],
    ["a file", "GET", (github: ReturnType<typeof live>["github"]) => github.fileAtRef("old/name", "main", "CODEOWNERS")],
    ["a branch to delete", "DELETE", (github: ReturnType<typeof live>["github"]) => github.deleteBranch("old/name", "b")],
    ["a comment", "POST", (github: ReturnType<typeof live>["github"]) => github.commentOnIssue("old/name", 1, "hi")],
  ] as const)("%s fails as moved: never asked for without the token, never taken for an answer", async (_, method, run) => {
    answer = moved(method);
    await expect(run(live().github)).rejects.toBeInstanceOf(RepositoryMovedError);
    expect(seen.every((s) => s.authorization !== null)).toBe(true);
    expect(seen).toHaveLength(1);
  });

  it("is said apart from a refusal", async () => {
    answer = moved("GET");
    await expect(live().github.defaultBranch("old/name")).rejects.toThrow(/old\/name.*repository moved.*new name/);
  });

  it("a log that GitHub keeps elsewhere is still read there, without the token", async () => {
    answer = (_, response, host, path) => (host === "logs.example.com" ? response.writeHead(200, { "content-type": "text/plain" }).end("line") : path.includes("/jobs/5/logs") ? to(response, 302, "https://logs.example.com/signed") : json(response, { jobs: [{ id: 5, name: "t", conclusion: "failure" }] }));
    expect(await live().github.failedRunLog("o/a", "9")).toContain("line");
    expect(seen.at(-1)).toMatchObject({ host: "logs.example.com", authorization: null });
  });
});
