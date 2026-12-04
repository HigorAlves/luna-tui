// A repository that was renamed or transferred: git must not go where it moved to, with a push or with its account's token.
import { gitPort } from "@adapters/git/index.ts";
import { mkdtempSync } from "node:fs";
import { type Server, createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { pushBranch, pushFailure } from "@hardness/application/ship";
import { exec } from "@adapters/process/exec.ts";
import { HOST_GIT } from "@hardness/domain/shared";

let server: Server;
let asked: string[];
let base: string;
beforeEach(async () => {
  asked = [];
  server = createServer((request, response) => {
    asked.push(request.url ?? "");
    if (request.url?.startsWith("/old/")) response.writeHead(301, { location: request.url.replace("/old/", "/new/") });
    else response.writeHead(404);
    response.end();
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
});
afterEach(() => new Promise<void>((resolve) => void server.close(() => resolve())));

const home = mkdtempSync(join(tmpdir(), "redirect-"));
const env = { PATH: process.env.PATH, HOME: home, GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_NOSYSTEM: "1", GIT_TERMINAL_PROMPT: "0" };

describe("git on the host", () => {
  it.each([["ls-remote"], ["fetch"], ["clone"]])("%s does not follow a redirect, and says which answer it got", async (command) => {
    const repo = mkdtempSync(join(tmpdir(), "redirect-repo-"));
    await exec("git", ["init", "--quiet", repo], { env });
    const args = command === "clone" ? ["clone", "--quiet", `${base}/old/a.git`, join(repo, "c")] : ["-C", repo, command, `${base}/old/a.git`];
    const out = await exec("git", [...HOST_GIT, ...args], { env, timeoutMs: 20_000 });
    expect(out.code).not.toBe(0);
    expect(out.stderr).toMatch(/301/);
    expect(asked.filter((url) => url.startsWith("/new/"))).toEqual([]);
  });

  it("does not, whatever the repository's own settings say", async () => {
    const repo = mkdtempSync(join(tmpdir(), "redirect-repo-"));
    await exec("git", ["init", "--quiet", repo], { env });
    await exec("git", ["-C", repo, "config", "http.followRedirects", "true"], { env });
    await exec("git", [...HOST_GIT, "-C", repo, "ls-remote", `${base}/old/a.git`], { env, timeoutMs: 20_000 });
    expect(asked.filter((url) => url.startsWith("/new/"))).toEqual([]);
  });
});

describe("a push that is answered with a redirect", () => {
  it.each(["fatal: unable to access 'https://github.com/o/a.git/': The requested URL returned error: 301", "fatal: unable to update url base from redirection:\n  asked for: https://github.com/o/a.git/info/refs"])("is a repository that moved, as the environment's: %j", async (stderr) => {
    const error = await pushBranch(gitPort, async () => ({ code: 128, stdout: "", stderr }), "feat/x", "/wt");
    expect(error).toMatch(/repository moved/);
    expect(pushFailure(error!)).toMatchObject({ detail: { escalation: "env_broken", envBroken: true, error } });
  });
});
