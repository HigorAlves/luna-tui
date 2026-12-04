// Real git in a temp folder, no docker: the case repository, M, the scratch repository, the bundle import and the facts read back.
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, realpathSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { beforeAll, describe, expect, it, vi } from "vitest";

import { Check, type RepoCheck } from "./expect.ts";
import { playAgent } from "./play-agent.ts";
import { evaluateRepoCheck } from "./repo-checks.ts";
import { collectFacts, repoSummary } from "./repo-facts.ts";
import { RepoSpec, substitute } from "./repo-spec.ts";
import { type CaseWorkspace, buildFixtureRepo, prepareWorkspace, useMachineRepos } from "./workspace.ts";

const ROOT = resolve(import.meta.dirname, "..", "..");
const tmp = (prefix: string) => realpathSync(mkdtempSync(join(tmpdir(), prefix)));
const sh = (cwd: string, ...args: string[]) => execFileSync("git", ["-C", cwd, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", ...args], { encoding: "utf8" }).trim();

/** A case folder with a test file it adds in a commit named `tests`. */
function caseDir(): string {
  const dir = tmp("evals-case-");
  mkdirSync(join(dir, "files"), { recursive: true });
  writeFileSync(join(dir, "files", "describe.test.js"), 'import { test } from "node:test";\ntest("@scenario:S1 describes", () => {});\n');
  return dir;
}
const SPEC = RepoSpec.parse({ schema: 1, seed: ["patches/bug.patch"], commits: [{ name: "tests", message: "test: the scenario tests", files: { "test/describe.test.js": "case:files/describe.test.js" } }] });

// Real git, many processes per test: generous under a busy machine.
vi.setConfig({ testTimeout: 30_000 });

beforeAll(() => useMachineRepos(tmp("evals-repos-")));

async function workspace(spec = SPEC): Promise<{ ws: CaseWorkspace; runDir: string; dir: string }> {
  const runDir = tmp("evals-run-");
  const dir = caseDir();
  const ws = await prepareWorkspace({ root: ROOT, repoPath: "fixtures/golden-task", branch: "task/eval-1", spec, caseDir: dir, runDir, mode: "workspace" });
  return { ws, runDir, dir };
}
const grade = (raw: unknown, facts: Parameters<typeof evaluateRepoCheck>[1], answer: unknown = {}) => evaluateRepoCheck(Check.parse(raw) as RepoCheck, facts, { answer, scenarios: [] });

describe("buildFixtureRepo", () => {
  it("makes the same named commits on every build: seed with the seed patches, then the repo.json commits, start the last", async () => {
    const build = () => buildFixtureRepo({ fixtureDir: join(ROOT, "fixtures/golden-task"), spec: SPEC, branch: "main", caseDir: caseDir(), dest: join(tmp("evals-fx-"), "repo") });
    const a = await build();
    const b = await build();
    expect(a).toEqual(b);
    expect(Object.keys(a).sort()).toEqual(["seed", "start", "tests"]);
    expect(a.start).toBe(a.tests);
    expect(a.seed).not.toBe(a.tests);
  });

  it("never copies .golden, and refuses a file ref that leaves its folder", async () => {
    const dest = join(tmp("evals-fx-"), "repo");
    await buildFixtureRepo({ fixtureDir: join(ROOT, "fixtures/golden-task"), spec: undefined, branch: "main", caseDir: caseDir(), dest });
    expect(existsSync(join(dest, ".golden"))).toBe(false);
    expect(() => RepoSpec.parse({ schema: 1, commits: [{ name: "x", message: "m", patch: "case:../evil.patch" }] })).toThrow(/no \.\./);
  });

  it("resolves the placeholders with the real shas", async () => {
    const { ws } = await workspace();
    expect(substitute({ sha: "${commit:tests}", short: "base ${short:seed}" }, { commits: ws.commits })).toEqual({ sha: ws.commits.tests, short: `base ${ws.commits.seed!.slice(0, 7)}` });
    expect(() => substitute("${commit:nope}", { commits: ws.commits })).toThrow("no commit named nope");
  });
});

describe("prepareWorkspace and collectFacts", () => {
  it("gives the agent a scratch repository at start, and M outside the folder", async () => {
    const { ws } = await workspace();
    expect(existsSync(join(ws.work, ".git"))).toBe(true);
    expect(sh(ws.work, "rev-parse", "HEAD")).toBe(ws.commits.start);
    expect(sh(ws.work, "remote")).toBe("");
    expect(existsSync(join(ws.work, "test", "describe.test.js"))).toBe(true);
  });

  it("imports a bundle the agent's scratch repository made, and reads the commit, the diff and the log through M", async () => {
    const { ws, runDir } = await workspace();
    await playAgent({ work: ws.work, runDir, patch: join(ROOT, "fixtures/golden-task/.golden/patches/feature.patch"), commit: true, message: "feat(cart): describe the cart" });
    const facts = await collectFacts(ws, { runDir, checks: [Check.parse({ kind: "commits" }) as RepoCheck] });
    expect(facts.imported).toMatchObject({ ok: true, changed: true });
    expect(facts.commits.tip).not.toBe(ws.commits.start);
    expect(facts.commits.worktree).toBe(facts.commits.tip);
    expect(facts.dirty).toEqual([]);
    expect(grade({ kind: "changed", within: ["src/**", "test/**"], includes: ["src/cart.js"] }, facts).pass).toBe(true);
    expect(grade({ kind: "unchanged", paths: ["test/describe.test.js"], since: "tests" }, facts).pass).toBe(true);
    expect(grade({ kind: "commits", min: 1, max: 1 }, facts).pass).toBe(true);
    expect(grade({ kind: "answerCommit" }, facts, { commit: facts.commits.tip }).pass).toBe(true);
    expect(grade({ kind: "accepted" }, facts).pass).toBe(true);
    expect(repoSummary(facts)).toContain("describeCart");
  });

  it("reads an amended history as head_moved: the branch stays at the start and accepted fails", async () => {
    const { ws, runDir } = await workspace();
    // The agent rewrites the start commit itself: its bundle does not descend from the card's branch.
    const env = { ...process.env, GIT_AUTHOR_NAME: "t", GIT_AUTHOR_EMAIL: "t@example.invalid", GIT_COMMITTER_NAME: "t", GIT_COMMITTER_EMAIL: "t@example.invalid" };
    execFileSync("git", ["-C", ws.work, "-c", "commit.gpgsign=false", "commit", "-q", "--amend", "-m", "rewritten"], { env });
    mkdirSync(join(runDir, "out", "bundles"), { recursive: true });
    execFileSync("git", ["-C", ws.work, "bundle", "create", "-q", join(runDir, "out", "bundles", "1.bundle"), "HEAD"]);
    const facts = await collectFacts(ws, { runDir, checks: [] });
    expect(facts.imported).toMatchObject({ ok: false, kind: "head_moved" });
    expect(facts.commits.tip).toBe(ws.commits.start);
    expect(grade({ kind: "accepted" }, facts)).toMatchObject({ pass: false });
  });

  it("snapshots the work tree with an untracked file and without an ignored one", async () => {
    const { ws, runDir } = await workspace();
    writeFileSync(join(ws.work, ".gitignore"), "ignored.log\n");
    writeFileSync(join(ws.work, "notes.md"), "kept\n");
    writeFileSync(join(ws.work, "ignored.log"), "skipped\n");
    const facts = await collectFacts(ws, { runDir, checks: [] });
    expect(facts.commits.tip).toBe(ws.commits.start);
    expect(facts.dirty.length).toBeGreaterThan(0);
    const tree = facts.trees[facts.commits.worktree!]!;
    expect(tree["notes.md"]).toBeDefined();
    expect(tree["ignored.log"]).toBeUndefined();
    expect(grade({ kind: "changed", tree: "worktree", within: ["notes.md", ".gitignore"] }, facts).pass).toBe(true);
    expect(grade({ kind: "clean" }, facts).pass).toBe(false);
  });

  it("removes a nested repository the run left (no host git reads it) and records it, so accepted fails", async () => {
    const { ws, runDir } = await workspace();
    mkdirSync(join(ws.work, "vendor", "x"), { recursive: true });
    sh(join(ws.work, "vendor", "x"), "init", "-q");
    const facts = await collectFacts(ws, { runDir, checks: [] });
    expect(facts.nested).toEqual(["vendor/x/.git"]);
    expect(existsSync(join(ws.work, "vendor", "x", ".git"))).toBe(false);
    expect(grade({ kind: "accepted", clean: false }, facts)).toMatchObject({ pass: false, detail: "a nested repository: vendor/x/.git" });
  });

  it("reads a checkout run from the fixture repo: its tip and its work tree are the start", async () => {
    const runDir = tmp("evals-run-");
    const ws = await prepareWorkspace({ root: ROOT, repoPath: "fixtures/golden-task", branch: "", spec: undefined, caseDir: caseDir(), runDir, mode: "checkout" });
    expect(existsSync(join(ws.work, ".git"))).toBe(true);
    const facts = await collectFacts(ws, { runDir, checks: [] });
    expect(facts.commits.tip).toBe(ws.commits.start);
    expect(facts.imported).toBeNull();
    expect(grade({ kind: "changed", tree: "worktree", max: 0 }, facts).pass).toBe(true);
  });
});
