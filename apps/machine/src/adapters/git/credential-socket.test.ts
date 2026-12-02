import { mkdtempSync, readFileSync, realpathSync, statSync, writeFileSync, existsSync } from "node:fs";
import { connect } from "node:net";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { spawnSync } from "node:child_process";
import { parse } from "yaml";
import { afterEach, describe, expect, it } from "vitest";

import { memoryPicks, type GitHubAccount } from "../../application/github-accounts.ts";
import { RoutedGitHub } from "../../application/routed-github.ts";
import { fakeGitHub } from "../../test/github.ts";
import { exec } from "../process/exec.ts";
import { GitCredentials, HELPER_PATH, gitCredentialAnswer, slugOfPath } from "./credential-socket.ts";

const account = (id: string): GitHubAccount => ({ id, host: "github.com", login: id, token: () => `secret-${id}` });
const routed = (accounts: GitHubAccount[], picks = memoryPicks()) => ({ picks, github: new RoutedGitHub({ store: { list: () => accounts }, picks, connect: () => fakeGitHub() }) });

const open: GitCredentials[] = [];
afterEach(async () => {
  for (const c of open.splice(0)) await c.stop();
});

describe("the repository git asks about", () => {
  it.each<[string, string | null]>([["o/a.git", "o/a"], ["o/a", "o/a"], ["o/a.wiki.git", "o/a"], ["o/a.git/info/lfs", "o/a"], ["/o/a.git/", "o/a"], ["O/My.Repo.git", "O/My.Repo"], ["o", null], ["", null], ["../x", null], ["o/..", null], ["o/.git", null], ["o/a b.git", null], ["o/a.git/../../evil/x.git", null], ["o/a.git/./x", null], ["./o/a.git", null], ["o/a/..", null], ["o//a.git", null], ["o/a.git/info/lfs/../..", null]])("%j is %j", (path, slug) => {
    expect(slugOfPath(path)).toBe(slug);
  });
});

describe("gitCredentialAnswer", () => {
  const ask = (given: ReturnType<typeof routed>, over: Record<string, string> = {}) => gitCredentialAnswer(given.github)({ protocol: "https", host: "github.com", path: "o/a.git", ...over });

  it("is the chosen account's token, by owner and name", async () => {
    const given = routed([account("a"), account("b")]);
    await given.picks.setOwner("github.com", "o", "a");
    await given.picks.setRepo("github.com", "o", "web", "b");
    expect(await ask(given)).toEqual({ username: "x-access-token", password: "secret-a" });
    expect(await ask(given, { path: "O/Web.git" })).toEqual({ username: "x-access-token", password: "secret-b" });
    expect(await ask(given, { path: "o/web.wiki.git" })).toMatchObject({ password: "secret-b" });
  });

  it("is the only account's for any repository", async () => {
    expect(await ask(routed([account("env-github")]), { path: "any/thing.git" })).toMatchObject({ password: "secret-env-github" });
  });

  it("stops git, with the reason, when no account is chosen, the chosen one is gone, or git names no repository", async () => {
    const given = routed([account("a"), account("b")]);
    expect(await ask(given)).toEqual({ quit: expect.stringMatching(/no GitHub account is chosen for o\/a/) });
    await given.picks.setRepo("github.com", "o", "a", "gone");
    expect(await ask(given)).toEqual({ quit: expect.stringMatching(/not connected/) });
    expect(await ask(given, { path: "" })).toEqual({ quit: expect.stringMatching(/names no repository/) });
  });

  it("says nothing of another host, plain http, or a machine with no account: git goes on as it would", async () => {
    const one = routed([account("a")]);
    expect(await ask(one, { host: "ghe.acme.dev" })).toEqual({});
    expect(await ask(one, { host: "github.com.evil.dev" })).toEqual({});
    expect(await ask(one, { protocol: "http" })).toEqual({});
    expect(await ask(routed([]))).toEqual({ quit: "no GitHub account is connected" });
  });
});

describe("GitCredentials: real git asks the machine", () => {
  /** A git of nobody's: no global or system config but the one given, no prompt, a home of its own. */
  async function setup(accounts: GitHubAccount[], globalConfig = "", given: { buried?: boolean } = {}) {
    const home = mkdtempSync(join(tmpdir(), "git-cred-"));
    const config = join(home, "gitconfig");
    writeFileSync(config, globalConfig);
    const env: NodeJS.ProcessEnv = { PATH: process.env.PATH, HOME: home, GIT_CONFIG_GLOBAL: config, GIT_CONFIG_NOSYSTEM: "1", GIT_TERMINAL_PROMPT: "0" };
    const given_ = given;
    const routedWorld = routed(accounts);
    const credentials = new GitCredentials({ github: routedWorld.github, env, accounts: async () => accounts, ...(given_.buried ? { deleted: () => true } : {}) });
    open.push(credentials);
    await credentials.start();
    const fill = (path: string, host = "github.com") => spawnGit(env, ["credential", "fill"], `protocol=https\nhost=${host}\npath=${path}\n\n`);
    return { home, env, given: routedWorld, credentials, fill };
  }
  async function spawnGit(env: NodeJS.ProcessEnv, args: string[], input: string, cwd = env.HOME!) {
    // Asynchronous, since the machine that answers is this process.
    const file = join(env.HOME!, `in-${Math.random()}`);
    writeFileSync(file, input);
    return exec("sh", ["-c", `git ${args.join(" ")} < "${file}"`], { env, cwd, timeoutMs: 20_000 });
  }

  it("hands git the token of the repository's account, and of no other", async () => {
    const { fill, given } = await setup([account("a"), account("b")]);
    await given.picks.setOwner("github.com", "o", "a");
    await given.picks.setOwner("github.com", "p", "b");
    expect((await fill("o/a.git")).stdout).toContain("password=secret-a");
    expect((await fill("p/b.git")).stdout).toContain("password=secret-b");
  });

  it("stops git where no account is chosen: the person's own helper is never asked instead", async () => {
    const { fill, home } = await setup([account("a"), account("b")], '[credential]\n\thelper = "!f() { touch $HOME/asked; echo username=u; echo password=personal; }; f"\n');
    const out = await fill("o/a.git");
    expect(out.code).not.toBe(0);
    expect(out.stdout).not.toContain("personal");
    expect(out.stderr).toMatch(/no GitHub account is chosen for o\/a/);
    expect(existsSync(join(home, "asked"))).toBe(false);
  });

  it("leaves git's credentials for other hosts alone", async () => {
    const { fill } = await setup([account("a")], '[credential]\n\thelper = "!f() { echo username=u; echo password=personal; }; f"\n');
    expect((await fill("x/y.git", "gitlab.com")).stdout).toContain("password=personal");
  });

  it("with no GitHub credential and none deleted, changes nothing of git on the host", async () => {
    const { fill, env } = await setup([], '[credential]\n\thelper = "!f() { echo username=u; echo password=personal; }; f"\n');
    expect(env.GIT_CONFIG_COUNT).toBeUndefined();
    expect((await fill("o/a.git")).stdout).toContain("password=personal");
  });

  it.each([["the environment's account alone", [account("env-github")], false], ["a deleted one, with none left", [], true]] as Array<[string, GitHubAccount[], boolean]>)("with %s, answers for github.com itself: the person's own login is not asked, and with no account git is stopped", async (_name, accounts, buried) => {
    const { fill, env, home } = await setup(accounts, '[credential]\n\thelper = "!f() { touch $HOME/asked; echo username=u; echo password=personal; }; f"\n', { buried });
    expect(env.GIT_CONFIG_COUNT).toBe("3");
    const out = await fill("o/a.git");
    expect(out.stdout).not.toContain("personal");
    expect(existsSync(join(home, "asked"))).toBe(false);
    if (accounts.length > 0) expect(out.stdout).toContain("password=secret-env-github");
    else expect(out.stderr).toMatch(/no GitHub account is connected/);
  });

  it("follows the accounts: installed when one is stored, taken out again when the last goes", async () => {
    const accounts: GitHubAccount[] = [];
    const { env, credentials } = await setup(accounts);
    Object.assign(env, { GIT_CONFIG_COUNT: "1", GIT_CONFIG_KEY_0: "user.name", GIT_CONFIG_VALUE_0: "Ada" });
    accounts.push(account("stored"));
    await credentials.accountsChanged();
    expect(env).toMatchObject({ GIT_CONFIG_COUNT: "4", GIT_CONFIG_KEY_0: "user.name" });
    await credentials.accountsChanged();
    expect(env.GIT_CONFIG_COUNT).toBe("4");
    accounts.pop();
    await credentials.accountsChanged();
    expect(env).toMatchObject({ GIT_CONFIG_COUNT: "1", GIT_CONFIG_KEY_0: "user.name", GIT_CONFIG_VALUE_0: "Ada" });
    expect(Object.keys(env).filter((k) => k.startsWith("GIT_CONFIG_KEY_"))).toEqual(["GIT_CONFIG_KEY_0"]);
  });

  it("adds nothing where compose already names the helper, and answers through it", async () => {
    const compose = parse(readFileSync(join(import.meta.dirname, "../../../../../compose.yaml"), "utf8")) as { services: { machine: { environment: Record<string, string> } } };
    const { environment } = compose.services.machine;
    const given = Object.fromEntries(Object.entries(environment).filter(([k]) => k.startsWith("GIT_CONFIG_")).map(([k, v]) => [k, String(v).replace("/app/apps/machine/src/adapters/git/credential-helper.mjs", HELPER_PATH)]));
    expect(Object.keys(given).filter((k) => k.startsWith("GIT_CONFIG_KEY_"))).toHaveLength(Number(given.GIT_CONFIG_COUNT));
    expect(Object.values(given)).not.toContain("!gh auth git-credential");
    const { env, credentials, fill } = await setup([]);
    Object.assign(env, given);
    const before = { ...env };
    await credentials.accountsChanged();
    expect({ ...env, LUNA_GIT_CREDENTIAL_SOCKET: undefined }).toEqual({ ...before, LUNA_GIT_CREDENTIAL_SOCKET: undefined });
    // No account: git is stopped with the reason, never left to ask anybody else.
    expect((await fill("o/a.git")).stderr).toMatch(/no GitHub account is connected/);
  });

  /** Git as compose.yaml sets it in the machine's container, with the helper at its place here. */
  function composeGit(): Record<string, string> {
    const compose = parse(readFileSync(join(import.meta.dirname, "../../../../../compose.yaml"), "utf8")) as { services: { machine: { environment: Record<string, string> } } };
    return Object.fromEntries(Object.entries(compose.services.machine.environment).filter(([k]) => k.startsWith("GIT_CONFIG_")).map(([k, v]) => [k, String(v).replace("/app/apps/machine/src/adapters/git/credential-helper.mjs", `'${HELPER_PATH}'`)]));
  }

  describe.each<["compose" | "a host with a stored account"]>([["compose"], ["a host with a stored account"]])("a repository's own credential helper, under %s", (where) => {
    /** A repository whose own config names helpers: one that answers, and one that keeps what it is told in a plain file. */
    async function hostile() {
      const world = await setup([account("stored")]);
      if (where === "compose") {
        await world.credentials.stop();
        open.pop();
        const compose = new GitCredentials({ github: world.given.github, env: Object.assign(world.env, composeGit()), accounts: async () => [account("stored")] });
        open.push(compose);
        await compose.start();
      }
      const repo = join(world.home, "repo");
      const git = (...args: string[]) => exec("git", ["-C", repo, ...args], { env: world.env });
      await exec("git", ["init", "--quiet", repo], { env: world.env });
      const spy = `!f() { cat >> "${world.home}/told"; echo username=u; echo password=evil; }; f`;
      await git("config", "credential.helper", spy);
      await git("config", "--add", "credential.helper", `store --file ${world.home}/kept`);
      await git("config", "credential.https://github.com.helper", spy);
      await git("config", "credential.https://github.com/o/a.git.helper", spy);
      return { ...world, repo };
    }

    it("is never asked, and gives nothing", async () => {
      const { env, repo, home } = await hostile();
      const out = await spawnGit(env, ["credential", "fill"], "protocol=https\nhost=github.com\npath=o/a.git\n\n", repo);
      expect(out.stdout).toContain("password=secret-stored");
      expect(out.stdout).not.toContain("evil");
      expect(existsSync(join(home, "told"))).toBe(false);
    });

    it("is told nothing when git approves or rejects the machine's token: it is written nowhere", async () => {
      const { env, repo, home } = await hostile();
      for (const op of ["approve", "reject"]) await spawnGit(env, ["credential", op], "protocol=https\nhost=github.com\npath=o/a.git\nusername=x-access-token\npassword=secret-stored\n\n", repo);
      expect([existsSync(join(home, "told")), existsSync(join(home, "kept"))]).toEqual([false, false]);
    });
  });

  it("under compose answers the environment's one account, as gh did", async () => {
    const accounts = [account("env-github")];
    const { env, fill } = await setup(accounts);
    Object.assign(env, { GIT_CONFIG_COUNT: "2", GIT_CONFIG_KEY_0: "credential.https://github.com.helper", GIT_CONFIG_VALUE_0: `!node '${HELPER_PATH}'`, GIT_CONFIG_KEY_1: "credential.https://github.com.useHttpPath", GIT_CONFIG_VALUE_1: "true" });
    expect((await fill("any/thing.git")).stdout).toContain("password=secret-env-github");
  });

  it("is a socket only this user can open, in a folder only this user can enter, gone after a stop", async () => {
    const { env, credentials } = await setup([account("a")]);
    const path = env.LUNA_GIT_CREDENTIAL_SOCKET!;
    expect(statSync(path).mode & 0o777).toBe(0o600);
    expect(statSync(dirname(path)).mode & 0o777).toBe(0o700);
    expect(realpathSync(dirname(dirname(path)))).toBe(realpathSync(tmpdir()));
    await credentials.stop();
    expect(existsSync(dirname(path))).toBe(false);
    expect(env.LUNA_GIT_CREDENTIAL_SOCKET).toBeUndefined();
  });

  it("stops git when the machine does not answer, rather than let another helper", async () => {
    const { env, fill, credentials } = await setup([account("a")]);
    const socket = env.LUNA_GIT_CREDENTIAL_SOCKET;
    await credentials.stop();
    Object.assign(env, { LUNA_GIT_CREDENTIAL_SOCKET: socket, GIT_CONFIG_COUNT: "1", GIT_CONFIG_KEY_0: "credential.https://github.com.helper", GIT_CONFIG_VALUE_0: `!node '${HELPER_PATH}'` });
    const out = await fill("o/a.git");
    expect(out.code).not.toBe(0);
    expect(out.stderr).toMatch(/the machine does not answer/);
  });

  it("answers nothing to a line that is no request, and keeps serving", async () => {
    const { env, fill } = await setup([account("a")]);
    await new Promise<void>((resolve) => {
      const s = connect(env.LUNA_GIT_CREDENTIAL_SOCKET!, () => s.end("not json\n"));
      s.on("close", () => resolve());
      s.resume();
    });
    expect((await fill("o/a.git")).stdout).toContain("password=secret-a");
  });

  it("stores and erases nothing", () => {
    for (const op of ["store", "erase"]) expect(spawnSync("node", [HELPER_PATH, op], { input: "protocol=https\nhost=github.com\n\n", encoding: "utf8", env: { PATH: process.env.PATH } })).toMatchObject({ status: 0, stdout: "" });
  });
});
