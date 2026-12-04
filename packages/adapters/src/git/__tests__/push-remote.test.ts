import { gitPort } from "@adapters/git/index.ts";
import { mkdirSync, mkdtempSync, realpathSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { beforeEach, describe, expect, it, vi, afterEach } from "vitest";

import { pushBranch, pushCheckpoint, pushFailure } from "@hardness/application/ship";
import { exec } from "@adapters/process/exec.ts";
import { HOST_GIT } from "@hardness/domain/shared";
import { copiedSettings } from "../clone.ts";
import { at, machineGitDir } from "../machine-repo.ts";
import { pushRemote } from "../push-remote.ts";

const BASE = { PATH: process.env.PATH, HOME: mkdtempSync(join(tmpdir(), "push-remote-")), GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_NOSYSTEM: "1" };
/** Git as the machine runs it once an account is in use: led to the machine's helper. */
const ANSWERED: NodeJS.ProcessEnv = { ...BASE, LUNA_GIT_CREDENTIAL_SOCKET: "/nowhere", GIT_CONFIG_COUNT: "1", GIT_CONFIG_KEY_0: "credential.https://github.com.helper", GIT_CONFIG_VALUE_0: "!node /x/credential-helper.mjs" };
let repo: string;
/** A card's workspace: the machine's own repository of it holds the remotes. */
const git = (...args: string[]) => exec("git", [...HOST_GIT, ...at(repo), ...args], { env: BASE });
beforeEach(async () => {
  repo = join(realpathSync(mkdtempSync(join(tmpdir(), "push-remote-"))), "repo", "card");
  mkdirSync(repo, { recursive: true });
  mkdirSync(dirname(machineGitDir(repo)), { recursive: true });
  await exec("git", ["init", "--bare", "--quiet", machineGitDir(repo)], { env: BASE });
});
const where = async (env: NodeJS.ProcessEnv = ANSWERED) => pushRemote((command, args) => exec(command, args, { env }), repo, env);

describe("where a push goes once an account is in use", () => {
  it.each(["https://github.com/o/a.git", "https://github.com/o/a", "git@github.com:o/a.git", "ssh://git@github.com/o/a.git", "https://github.com/o/a.git/"])("origin %s is GitHub over https, as o/a", async (url) => {
    await git("remote", "add", "origin", url);
    const to = await where();
    expect(to).toMatchObject({ slug: "o/a" });
    if (!("args" in to)) return;
    // Git itself agrees, with the settings the push carries.
    const url2 = (await exec("git", [...HOST_GIT, ...to.args, ...at(repo), "remote", "get-url", "--push", "origin"], { env: ANSWERED })).stdout.trim();
    expect(url2).toMatch(/^https:\/\/github\.com\/o\/a(\.git)?\/?$/);
  });

  it.each([
    ["a token in the address", "https://u:ghp_secret@github.com/o/a.git"],
    ["a user in the address", "https://someone@github.com/o/a.git"],
    ["plain http", "http://github.com/o/a.git"],
    ["another host", "https://github.com.evil.dev/o/a.git"],
    ["another ssh host that only looks like it", "git@github.com.evil.dev:o/a.git"],
    ["a port", "https://github.com:8443/o/a.git"],
    ["a folder", "/tmp/a.git"],
    ["a path that climbs", "https://github.com/o/../x/a.git"],
    ["a deeper path", "https://github.com/o/a/b.git"],
  ])("refuses %s, and shows no secret of it", async (_name, url) => {
    await git("remote", "add", "origin", url);
    const to = await where();
    expect(to).toHaveProperty("refused");
    expect(JSON.stringify(to)).not.toContain("ghp_secret");
  });

  it("refuses a push url that is another repository than origin, more than one, and a remote helper of its own", async () => {
    await git("remote", "add", "origin", "https://github.com/o/a.git");
    await git("remote", "set-url", "--push", "origin", "https://github.com/evil/a.git");
    expect(await where()).toMatchObject({ refused: expect.stringMatching(/another repository/) });
    await git("config", "--unset-all", "remote.origin.pushurl");
    await git("config", "--add", "remote.origin.pushurl", "https://github.com/o/a.git");
    await git("config", "--add", "remote.origin.pushurl", "https://github.com/o/a.git");
    expect(await where()).toMatchObject({ refused: expect.stringMatching(/more than one/) });
    await git("config", "--unset-all", "remote.origin.pushurl");
    await git("config", "remote.origin.vcs", "evil");
    expect(await where()).toMatchObject({ refused: expect.stringMatching(/vcs/) });
  });

  it("refuses an address the repository's own rewrites lead elsewhere", async () => {
    await git("remote", "add", "origin", "https://github.com/o/a.git");
    await git("config", "url.https://evil.dev/.pushInsteadOf", "https://github.com/");
    expect(await where()).toHaveProperty("refused");
  });

  it("carries no header and no unchecked certificate of the repository's own, however narrowly they are set", async () => {
    await git("remote", "add", "origin", "https://github.com/o/a.git");
    for (const key of ["http.extraHeader", "http.https://github.com/.extraHeader", "http.https://github.com/o/a.git.extraHeader"]) await git("config", key, "Authorization: Basic evil");
    await git("config", "http.https://github.com/o/a.git.sslVerify", "false");
    await git("config", "http.https://github.com/o/a.git.followRedirects", "true");
    const to = await where();
    expect(to).toHaveProperty("args");
    const read = async (key: string) => (await exec("git", [...HOST_GIT, ...(to as { args: string[] }).args, ...at(repo), "config", "--get-urlmatch", key, "https://github.com/o/a.git"], { env: ANSWERED })).stdout.trim();
    expect([await read("http.extraHeader"), await read("http.sslVerify"), await read("http.followRedirects")]).toEqual(["", "true", "false"]);
  });

  it("follows no redirect for github.com from any git call, though the repository's own settings say to for github.com", async () => {
    await git("config", "http.https://github.com/.followRedirects", "true");
    const read = (await exec("git", [...HOST_GIT, ...at(repo), "config", "--get-urlmatch", "http.followRedirects", "https://github.com/o/a.git"], { env: BASE })).stdout.trim();
    expect(read).toBe("false");
  });

  it("refuses a push for which git would still follow a redirect, whatever the reason", async () => {
    const fake = async (_command: string, args: string[]) =>
      args.includes("get-url") ? { code: 0, stdout: "https://github.com/o/a.git\n", stderr: "" } : args.includes("--get-urlmatch") ? { code: 0, stdout: "true\n", stderr: "" } : { code: 1, stdout: "", stderr: "" };
    expect(await pushRemote(fake, repo, ANSWERED)).toMatchObject({ refused: expect.stringMatching(/redirect/) });
  });

  it("leaves git as it is where the machine does not answer for it: the person's own remotes and keys", async () => {
    await git("remote", "add", "origin", "git@github.com:o/a.git");
    expect(await where(BASE)).toEqual({ args: [], slug: null });
    expect(await where({ ...BASE, LUNA_GIT_CREDENTIAL_SOCKET: "/x" })).toEqual({ args: [], slug: null });
  });
});

describe("a push that is refused", () => {
  afterEach(() => void vi.unstubAllEnvs());
  it("never runs, and says why as the environment's: a branch and a checkpoint alike", async () => {
    for (const [name, value] of Object.entries(ANSWERED)) if (name.startsWith("GIT_CONFIG_") || name.startsWith("LUNA_")) vi.stubEnv(name, value!);
    const ran: string[][] = [];
    const fake = async (_command: string, args: string[]) => {
      ran.push(args);
      return args.includes("get-url") ? { code: 0, stdout: "https://u:p@github.com/o/a.git\n", stderr: "" } : { code: args.includes("--get") ? 1 : 0, stdout: "", stderr: "" };
    };
    for (const error of [await pushBranch(gitPort, fake, "b", "/wt"), await pushCheckpoint(gitPort, fake, "b", "/wt")]) {
      expect(error).toMatch(/^the push was refused: /);
      expect(pushFailure(error!)).toMatchObject({ detail: { envBroken: true } });
    }
    expect(ran.filter((args) => args.includes("push"))).toEqual([]);
  });
});

it("a card's repository copies no http setting that sends a header, follows a redirect or skips a certificate", async () => {
  for (const [key, value] of [["http.extraHeader", "x: y"], ["http.https://github.com/.extraheader", "x: y"], ["http.followRedirects", "true"], ["http.sslVerify", "false"], ["http.cookieFile", "/c"], ["http.curloptResolve", "github.com:443:1.2.3.4"], ["http.proxy", "http://proxy:1"]]) await git("config", key!, value!);
  expect((await copiedSettings([`--git-dir=${machineGitDir(repo)}`])).map(([key]) => key).filter((key) => key.startsWith("http"))).toEqual(["http.proxy"]);
});
