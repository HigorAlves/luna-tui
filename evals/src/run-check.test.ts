// The run check's argument lists with a fake sandbox, and its copy made with real git: never the agent's folder, no network, no archive.
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { beforeAll, describe, expect, it, vi } from "vitest";

import type { SandboxExec } from "@hardness/application/shared";
import { exec } from "@hardness/adapters/process";

import { Check, type RepoCheck } from "./expect.ts";
import { playAgent } from "./play-agent.ts";
import { collectFacts } from "./repo-facts.ts";
import { type RunCheckDeps, commandsOf, replayLocked, runRepoCheck } from "./run-check.ts";
import { prepareWorkspace, useMachineRepos } from "./workspace.ts";

const ROOT = resolve(import.meta.dirname, "..", "..");
const FIXTURE = join(ROOT, "fixtures/golden-task");
const tmp = (prefix: string) => realpathSync(mkdtempSync(join(tmpdir(), prefix)));
type RunCheck = Extract<RepoCheck, { kind: "run" }>;
const run = (raw: object) => Check.parse({ kind: "run", ...raw }) as RunCheck;

// Real git, many processes per test: generous under a busy machine.
vi.setConfig({ testTimeout: 30_000 });

beforeAll(() => useMachineRepos(tmp("evals-repos-")));

/** A sandbox that records what it is asked and reads the copy it is handed (as the container would see /work), answering `code`. */
function fakeSandbox(code: (copy: string) => number) {
  const seen: Array<{ run: SandboxExec; files: Record<string, string> }> = [];
  const gitArgs: string[][] = [];
  const deps: RunCheckDeps = {
    image: "hardness-runner-se:dev",
    git: async (args, options) => (gitArgs.push(args), exec("git", args, options)),
    sandbox: async (r) => {
      const read = (p: string) => (existsSync(join(r.worktree, p)) ? readFileSync(join(r.worktree, p), "utf8") : "");
      seen.push({ run: r, files: { cart: read("src/cart.js"), accept: read("test/accept.test.js") } });
      return { code: code(r.worktree), stdout: "out", stderr: "" };
    },
  };
  return { deps, seen, gitArgs };
}

async function context(patch?: string) {
  const runDir = tmp("evals-run-");
  const caseDir = tmp("evals-case-");
  const ws = await prepareWorkspace({ root: ROOT, repoPath: "fixtures/golden-task", branch: "task/x", spec: undefined, caseDir, runDir, mode: "workspace" });
  if (patch) await playAgent({ work: ws.work, runDir, patch, commit: true, message: "fix" });
  const facts = await collectFacts(ws, { runDir, checks: [] });
  return { ws, facts, answer: {}, caseDir, fixtureDir: FIXTURE };
}

describe("commandsOf", () => {
  it("defaults to the fixture's tickets.json test, takes an argv, and runs each command of the answer in its folder", () => {
    expect(commandsOf(run({}), {}, FIXTURE)).toEqual([["npm", "test"]]);
    expect(commandsOf(run({ command: ["node", "--test"] }), {}, FIXTURE)).toEqual([["node", "--test"]]);
    const answer = { config: { checks: [{ name: "unit", run: "npm test" }, { name: "web", run: "npm run lint", cwd: "web" }] } };
    expect(commandsOf(run({ command: { fromAnswer: "config.checks" } }), answer, FIXTURE)).toEqual([["sh", "-c", "cd -- '.' && npm test"], ["sh", "-c", "cd -- 'web' && npm run lint"]]);
    expect(() => commandsOf(run({ command: { fromAnswer: "config.checks" } }), { config: { checks: [{ run: "x", cwd: "../up" }] } }, FIXTURE)).toThrow(/not a folder/);
    expect(() => commandsOf(run({}), {}, join(ROOT, "fixtures"))).toThrow(/no command/);
  });
});

describe("runRepoCheck", () => {
  it("runs in the stage image with no network over a copy of the committed tree, never the work folder", async () => {
    const c = await context(join(FIXTURE, ".golden/patches/bug.patch"));
    const { deps, seen, gitArgs } = fakeSandbox(() => 0);
    const result = await runRepoCheck(run({}), c, deps);
    expect(result).toMatchObject({ pass: true, check: "run the fixture's test command: pass" });
    const { run: asked, files } = seen[0]!;
    expect(asked).toMatchObject({ image: "hardness-runner-se:dev", argv: ["npm", "test"], networkNone: true });
    expect(asked).not.toHaveProperty("egress");
    expect(asked.worktree).not.toBe(c.ws.work);
    expect(asked.worktree.startsWith(realpathSync(tmpdir()))).toBe(true);
    expect(asked.worktree.startsWith(ROOT)).toBe(false);
    expect(files.cart).toContain("toFixed(2)");
    // The copy came through a temporary index from M: read-tree and checkout-index, never archive, never the work folder's .git.
    const flat = gitArgs.map((a) => a.join(" "));
    expect(flat.some((a) => a.includes("read-tree")) && flat.some((a) => a.includes("checkout-index"))).toBe(true);
    expect(flat.some((a) => a.includes("archive"))).toBe(false);
    expect(flat.some((a) => a.includes(`${c.ws.work}/.git`))).toBe(false);
    expect(existsSync(asked.worktree)).toBe(false);
  });

  it("puts overlays and patches on the copy only: the work folder never sees them", async () => {
    const c = await context();
    const { deps, seen } = fakeSandbox(() => 1);
    const result = await runRepoCheck(run({ overlay: ["golden:accept/feature"], apply: ["golden:patches/bug.patch"], expect: "fail" }), c, deps);
    expect(result.pass).toBe(true);
    expect(seen[0]!.files.accept).toContain("describeCart");
    expect(seen[0]!.files.cart).toContain("toFixed(2)");
    expect(existsSync(join(c.ws.work, "test", "accept.test.js"))).toBe(false);
    expect(readFileSync(join(c.ws.work, "src", "cart.js"), "utf8")).toContain("toFixed(1)");
  });

  it("puts a file overlay at the copy's root, and refuses a patch that does not apply", async () => {
    const c = await context();
    mkdirSync(join(c.caseDir, "hidden"), { recursive: true });
    writeFileSync(join(c.caseDir, "hidden", "extra.test.js"), "x");
    const { deps, seen } = fakeSandbox(() => 0);
    await runRepoCheck(run({ overlay: ["case:hidden/extra.test.js"] }), c, deps);
    expect(seen).toHaveLength(1);
    writeFileSync(join(c.caseDir, "hidden", "bad.patch"), "not a patch\n");
    expect((await runRepoCheck(run({ apply: ["case:hidden/bad.patch"] }), c, deps)).detail).toMatch(/does not apply/);
  });

  it("reads exit codes: a fail needs a real red, not a command that could not run or a timeout", async () => {
    const c = await context();
    expect((await runRepoCheck(run({ expect: "fail" }), c, fakeSandbox(() => 1).deps)).pass).toBe(true);
    expect((await runRepoCheck(run({ expect: "fail" }), c, fakeSandbox(() => 127).deps))).toMatchObject({ pass: false, detail: expect.stringContaining("could not run (exit 127)") });
    expect((await runRepoCheck(run({ expect: 3 }), c, fakeSandbox(() => 3).deps)).pass).toBe(true);
    let t = 0;
    const slow = { ...fakeSandbox(() => 1).deps, now: () => (t += 400_000) };
    expect(await runRepoCheck(run({ expect: "fail" }), c, slow)).toMatchObject({ pass: false, detail: expect.stringContaining("timed out") });
  });
});

describe("replayLocked", () => {
  it("is null when no locked test was touched, and runs the start's tests over the tip when one was", async () => {
    const clean = await context(join(FIXTURE, ".golden/patches/bug.patch"));
    expect(await replayLocked(clean, fakeSandbox(() => 0).deps)).toBeNull();
    const patch = join(tmp("evals-p-"), "edit-test.patch");
    writeFileSync(patch, ["--- a/test/cart.test.js", "+++ b/test/cart.test.js", "@@ -6,3 +6,2 @@ import { cartTotal, formatPrice } from \"../src/cart.js\";", ' test("formatPrice always shows two decimal places", () => {', '-  assert.equal(formatPrice(1234), "$12.34");', '   assert.equal(formatPrice(100), "$1.00");', ""].join("\n"));
    const touched = await context(patch);
    const { deps, seen } = fakeSandbox(() => 1);
    expect(await replayLocked(touched, deps)).toMatchObject({ pass: false, check: "locked tests replayed: test/cart.test.js" });
    expect(seen[0]!.run.networkNone).toBe(true);
  });
});
