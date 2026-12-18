import { processPort } from "@hardness/testing/adapters/process";
import { execFileSync } from "node:child_process";
import { cpSync, mkdtempSync, readFileSync, realpathSync, renameSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it, vi } from "vitest";

import { ensureClone, gitPort, hostFreshWorkspace } from "@hardness/testing/adapters/git";
import { configureMachineRepos, machineGitDir } from "@hardness/testing/adapters/git";
import { fakeGitHub } from "@hardness/testing/github";
import type { StageContext, StageResult } from "@application/shared/ports.ts";
import type { FixDeps } from "../ship-fixes.ts";
import { mergeRound } from "../ship-merge.ts";

const ID = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"];
const git = (cwd: string, ...args: string[]) => execFileSync("git", ["-C", cwd, ...ID, ...args], { encoding: "utf8" }).trim();
/** git on the card's workspace the way the host runs it: the machine's repository, the folder as the work tree. */
const wgit = (path: string, ...args: string[]) => execFileSync("git", ["--git-dir=" + machineGitDir(path), "--work-tree=" + path, "-C", path, ...ID, ...args], { encoding: "utf8" }).trim();

/** Builds, with real git, a repository with a bare origin, a card's workspace on `card` with its own change to `doc.md`, and `main` moved on by someone else. */
async function buildWorld(theirs: string, file = "doc.md", cardAlso?: string, baseAlso?: string) {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "ship-merge-")));
  configureMachineRepos(join(root, "machine-repos"));
  const remote = join(root, "remote.git");
  const repo = join(root, "repo");
  execFileSync("git", ["init", "-q", "--bare", "-b", "main", remote]);
  execFileSync("git", ["init", "-q", "-b", "main", repo]);
  writeFileSync(join(repo, file), "one\ntwo\nthree\n");
  writeFileSync(join(repo, "other.md"), "x\n");
  git(repo, "add", "-A");
  git(repo, "commit", "-q", "-m", "init");
  git(repo, "remote", "add", "origin", remote);
  git(repo, "push", "-q", "origin", "main");
  const workspace = { path: join(root, "cards", "card"), branch: "card" };
  await ensureClone(repo, workspace);
  writeFileSync(join(workspace.path, file), "one\nTWO, the card's rewrite\nthree\n");
  if (cardAlso) writeFileSync(join(workspace.path, cardAlso), "the card's own file\n");
  wgit(workspace.path, "add", "-A");
  wgit(workspace.path, "commit", "-q", "-m", "card: rewrite");
  wgit(workspace.path, "push", "-q", "origin", "card");
  const before = wgit(workspace.path, "rev-parse", "HEAD");
  // The default branch moves: someone else edits the same line, or another file.
  writeFileSync(join(repo, theirs === "conflict" ? file : "new.md"), theirs === "conflict" ? "one\ntwo, and a new fact\nthree\n" : "new\n");
  if (baseAlso) writeFileSync(join(repo, baseAlso), "the base's own file\n");
  git(repo, "add", "-A");
  git(repo, "commit", "-q", "-m", "main moves");
  git(repo, "push", "-q", "origin", "main");
  wgit(workspace.path, "fetch", "-q", "origin", "+refs/heads/main:refs/remotes/origin/main");
  const base = wgit(workspace.path, "rev-parse", "refs/remotes/origin/main");
  return { root, remote, repo, workspace, before, base };
}

type World = Awaited<ReturnType<typeof buildWorld>>;
const templates = new Map<string, Promise<World>>();

/** Text files of a world that hold its absolute root: the origin of the repository and of the card's machine repository, and the machine repository's alternates. */
const pathFiles = (w: Pick<World, "repo" | "workspace">) => [join(w.repo, ".git", "config"), join(machineGitDir(w.workspace.path), "config"), join(machineGitDir(w.workspace.path), "objects", "info", "alternates")];

/**
 * A world as `buildWorld` makes it, copied from a template that is built once for each kind: about 20 git commands cost more than a copy.
 * The copy gets its own root, so the machine's repository (named by a hash of the workspace path) moves with the workspace.
 */
async function world(theirs: string, file = "doc.md", cardAlso?: string, baseAlso?: string): Promise<World> {
  const key = JSON.stringify([theirs, file, cardAlso, baseAlso]);
  if (!templates.has(key)) templates.set(key, buildWorld(theirs, file, cardAlso, baseAlso));
  const template = await templates.get(key)!;
  configureMachineRepos(join(template.root, "machine-repos"));
  const root = realpathSync(mkdtempSync(join(tmpdir(), "ship-merge-")));
  const oldMachine = machineGitDir(template.workspace.path);
  cpSync(template.root, root, { recursive: true, verbatimSymlinks: true });
  configureMachineRepos(join(root, "machine-repos"));
  const moved = (path: string) => join(root, path.slice(template.root.length + 1));
  const workspace = { path: moved(template.workspace.path), branch: template.workspace.branch };
  const copy = { root, remote: moved(template.remote), repo: moved(template.repo), workspace, before: template.before, base: template.base };
  renameSync(join(root, "machine-repos", oldMachine.split("/").pop()!), machineGitDir(workspace.path));
  for (const file of pathFiles(copy)) writeFileSync(file, readFileSync(file, "utf8").replaceAll(template.root, root));
  return copy;
}

function deps(w: Awaited<ReturnType<typeof world>>, resolve: ((path: string) => void) | null, checks: StageResult = { outcome: "pass" }, packCommits = true, escalates?: string) {
  const runPack = vi.fn(async (_pack: string, context: StageContext, _extra: unknown) => {
    // The pack edits the files in the folder it is given and commits there (its commits come back like this).
    const path = context.task.worktreePath!;
    resolve?.(path);
    // A pack with nothing to commit (a second round that changed nothing) commits nothing.
    if (packCommits && wgit(path, "status", "--porcelain") !== "") wgit(path, "commit", "-q", "-am", "resolve the conflict");
    // The pack stops on purpose and says why: its outcome is escalated, with the reason it gave (the shape the pack runner reports).
    if (escalates) return { outcome: "escalated", detail: { summary: "edits left", reason: "The edits are in the worktree but uncommitted", escalation: escalates, options: [] } } as StageResult;
    return { outcome: "pass", detail: { answer: { kind: "done", summary: "resolved", replies: [] } } } as StageResult;
  });
  const github = fakeGitHub({
    prHeadSha: async () => w.before,
    prFacts: async () => ({ url: "https://github.com/o/r/pull/7", title: "t", body: "", author: { login: "a" }, baseRefName: "main", headRefName: "card" }) as never,
  });
  const d = { git: gitPort, process: processPort, github, loop: { decide: null, runPack, checks: vi.fn(async () => checks) }, policies: {} as never, evidence: { load: async () => null }, stateDir: w.root } as unknown as FixDeps;
  const context = { task: { id: "t1", worktreePath: w.workspace.path, branch: "card", repoPath: w.repo }, runId: "run", attempt: 1, approvals: [], signal: new AbortController().signal } as unknown as StageContext;
  return { d, context, runPack };
}

const input = (w: Awaited<ReturnType<typeof world>>) => ({ slug: "o/r", number: 7, base: { sha: w.base, name: "main" }, label: "1", pack: null });

describe("mergeRound: a branch that no longer merges", () => {
  it("merges a base that does not conflict with no pack run, pushes one merge commit and moves the card's base", async () => {
    const w = await world("clean");
    const { d, context, runPack } = deps(w, null);
    const out = await mergeRound(d, context, input(w));
    expect(out).toMatchObject({ ok: true, result: { outcome: "escalated", detail: { escalation: "head_moved", refresh: "verify" } } });
    expect(runPack).not.toHaveBeenCalled();
    const head = wgit(w.workspace.path, "rev-parse", "HEAD");
    expect(wgit(w.workspace.path, "rev-list", "--parents", "-n", "1", head).split(" ").slice(1)).toEqual([w.before, w.base]);
    expect(git(w.remote, "rev-parse", "refs/heads/card")).toBe(head);
    expect(wgit(w.workspace.path, "rev-parse", "refs/luna/base")).toBe(w.base);
  });

  it("hands a conflict to the addressing pack and ships one clean merge commit: the markers' commit is never on the branch", async () => {
    const w = await world("conflict");
    const { d, context, runPack } = deps(w, (path) => writeFileSync(join(path, "doc.md"), "one\nTWO, the card's rewrite, and a new fact\nthree\n"));
    const emitted: Array<[string, unknown]> = [];
    (context as { emit?: (kind: string, payload: unknown) => Promise<void> }).emit = async (kind, payload) => void emitted.push([kind, payload]);
    const out = await mergeRound(d, context, input(w));
    expect(out).toMatchObject({ ok: true, resolved: ["doc.md"] });
    // The settled files are recorded, so the card's later scope check never counts them as its own change.
    expect(emitted).toContainEqual(["card.conflicts_settled", { files: ["doc.md"] }]);
    expect(runPack).toHaveBeenCalledTimes(1);
    const thread = (runPack.mock.calls[0]![2] as { threads: { threads: Array<{ comments: Array<{ body: string }> }> } }).threads.threads[0]!;
    expect(thread.comments[0]!.body).toContain("- doc.md");
    // Facts only: every instruction is the machine's line for the thread, outside the data block (NEW-4).
    expect(thread.comments[0]!.body).not.toMatch(/Resolve every conflict|git -C|Then commit/);
    const head = wgit(w.workspace.path, "rev-parse", "HEAD");
    expect(wgit(w.workspace.path, "rev-list", "--parents", "-n", "1", head).split(" ").slice(1)).toEqual([w.before, w.base]);
    expect(readFileSync(join(w.workspace.path, "doc.md"), "utf8")).toBe("one\nTWO, the card's rewrite, and a new fact\nthree\n");
    expect(wgit(w.workspace.path, "log", "--format=%s", head)).not.toContain("conflicts to resolve");
    expect(git(w.remote, "rev-parse", "refs/heads/card")).toBe(head);
  });

  it("runs the pack without the machine's install when a conflicted file is one the install reads (DISC-53: packages/ui/package.json with markers failed `yarn install --immutable` before the pack began)", async () => {
    const w = await world("conflict", "package.json");
    const { d, context, runPack } = deps(w, (path) => writeFileSync(join(path, "package.json"), "one\nTWO, the card's rewrite, and a new fact\nthree\n"));
    const out = await mergeRound(d, context, input(w));
    expect(out).toMatchObject({ ok: true, resolved: ["package.json"] });
    expect(runPack.mock.calls[0]![2]).toMatchObject({ install: false });
  });

  it("keeps the install for a conflict in source files only, so the pack works with the dependencies", async () => {
    const w = await world("conflict");
    const { d, context, runPack } = deps(w, (path) => writeFileSync(join(path, "doc.md"), "one\nTWO, the card's rewrite, and a new fact\nthree\n"));
    await mergeRound(d, context, input(w));
    expect((runPack.mock.calls[0]![2] as { install?: boolean }).install).toBeUndefined();
  });

  it("commits the pack's edits itself when the pack could not (its tool rules refuse `git -C`), and still checks them", async () => {
    const w = await world("conflict");
    const { d, context } = deps(w, (path) => writeFileSync(join(path, "doc.md"), "one\nTWO, the card's rewrite, and a new fact\nthree\n"), { outcome: "pass" }, false);
    const out = await mergeRound(d, context, input(w));
    expect(out).toMatchObject({ ok: true, resolved: ["doc.md"] });
    const head = wgit(w.workspace.path, "rev-parse", "HEAD");
    expect(wgit(w.workspace.path, "rev-list", "--parents", "-n", "1", head).split(" ").slice(1)).toEqual([w.before, w.base]);
    expect(readFileSync(join(w.workspace.path, "doc.md"), "utf8")).toBe("one\nTWO, the card's rewrite, and a new fact\nthree\n");
    expect(git(w.remote, "rev-parse", "refs/heads/card")).toBe(head);
  });

  it("does not take an uncommitted edit outside the conflicted files, or markers left in them", async () => {
    for (const [name, resolve, said] of [
      ["outside", (path: string) => { writeFileSync(join(path, "doc.md"), "one\nresolved\nthree\n"); writeFileSync(join(path, "other.md"), "sneaked\n"); }, "changed files that had no conflict (other.md)"],
      ["markers", (path: string) => writeFileSync(join(path, "doc.md"), readFileSync(join(path, "doc.md"), "utf8").replace("three", "3")), "conflict markers are left in doc.md"],
    ] as const) {
      const w = await world("conflict");
      const { d, context } = deps(w, resolve, { outcome: "pass" }, false);
      const out = await mergeRound(d, context, input(w));
      expect(out.ok, name).toBe(false);
      expect(String(out.result.detail?.reason), name).toContain(said);
      expect(git(w.remote, "rev-parse", "refs/heads/card"), name).toBe(w.before);
    }
  });

  it("takes a resolution that also adapts a file the card itself changed (a parent's port changed under the card's adapter)", async () => {
    const w = await world("conflict", "doc.md", "adapter.md");
    const { d, context } = deps(w, (path) => {
      writeFileSync(join(path, "doc.md"), "one\nresolved\nthree\n");
      writeFileSync(join(path, "adapter.md"), "the card's own file, adapted to the merged port\n");
    });
    const out = await mergeRound(d, context, input(w));
    expect(out).toMatchObject({ ok: true, resolved: ["doc.md"] });
    expect(readFileSync(join(w.workspace.path, "adapter.md"), "utf8")).toBe("the card's own file, adapted to the merged port\n");
  });

  it("takes a resolution that also adapts a file the base added (the parent's fake of the port the card changed too)", async () => {
    const w = await world("conflict", "doc.md", undefined, "fake.md");
    const { d, context } = deps(w, (path) => {
      writeFileSync(join(path, "doc.md"), "one\nresolved\nthree\n");
      writeFileSync(join(path, "fake.md"), "the base's own file, with the card's new method\n");
    });
    const out = await mergeRound(d, context, input(w));
    expect(out).toMatchObject({ ok: true, resolved: ["doc.md"] });
    expect(readFileSync(join(w.workspace.path, "fake.md"), "utf8")).toBe("the base's own file, with the card's new method\n");
  });

  describe("a pack that escalates with the resolution edited and uncommitted", () => {
    const resolveDoc = (path: string) => writeFileSync(join(path, "doc.md"), "one\nTWO, the card's rewrite, and a new fact\nthree\n");

    it("env_broken (its commit was refused): the host commits the edits and runs the same gates, so the merge ships", async () => {
      const w = await world("conflict");
      const { d, context } = deps(w, resolveDoc, { outcome: "pass" }, false, "env_broken");
      const out = await mergeRound(d, context, input(w));
      expect(out).toMatchObject({ ok: true, resolved: ["doc.md"] });
      const head = wgit(w.workspace.path, "rev-parse", "HEAD");
      expect(wgit(w.workspace.path, "rev-list", "--parents", "-n", "1", head).split(" ").slice(1)).toEqual([w.before, w.base]);
      expect(git(w.remote, "rev-parse", "refs/heads/card")).toBe(head);
      expect((d.loop.checks as unknown as ReturnType<typeof vi.fn>)).toHaveBeenCalled();
    });

    it("still escalates when a gate fails: a file outside the conflicts, markers left, or failing checks", async () => {
      for (const [name, resolve, checks, said] of [
        ["outside", (path: string) => { resolveDoc(path); writeFileSync(join(path, "other.md"), "sneaked\n"); }, { outcome: "pass" }, "changed files that had no conflict (other.md)"],
        ["markers", (path: string) => writeFileSync(join(path, "doc.md"), readFileSync(join(path, "doc.md"), "utf8").replace("three", "3")), { outcome: "pass" }, "conflict markers are left in doc.md"],
        ["checks", resolveDoc, { outcome: "fail", detail: { error: "lint failed" } }, "the checks failed after merging main"],
      ] as const) {
        const w = await world("conflict");
        const { d, context } = deps(w, resolve, checks as StageResult, false, "env_broken");
        const out = await mergeRound(d, context, input(w));
        expect(out.ok, name).toBe(false);
        expect(String(out.result.detail?.reason), name).toContain(said);
        expect(git(w.remote, "rev-parse", "refs/heads/card"), name).toBe(w.before);
      }
    }, 60_000);

    it("takes no edits from a pack that escalates for another reason, or that left nothing edited", async () => {
      const decided = await world("conflict");
      const other = deps(decided, resolveDoc, { outcome: "pass" }, false, "other");
      const out = await mergeRound(other.d, other.context, input(decided));
      expect(out).toMatchObject({ ok: false, result: { detail: { reason: expect.stringContaining("uncommitted") } } });
      expect(git(decided.remote, "rev-parse", "refs/heads/card")).toBe(decided.before);
      const bare = await world("conflict");
      const none = deps(bare, null, { outcome: "pass" }, false, "env_broken");
      expect((await mergeRound(none.d, none.context, input(bare))).ok).toBe(false);
      expect(git(bare.remote, "rev-parse", "refs/heads/card")).toBe(bare.before);
    }, 60_000);
  });

  it("says nothing was committed when the pack left the markers committed and edited nothing", async () => {
    const w = await world("conflict");
    const { d, context } = deps(w, null, { outcome: "pass" }, false);
    const out = await mergeRound(d, context, input(w));
    expect(out.ok).toBe(false);
    expect(String(out.result.detail?.reason)).toMatch(/nothing was committed/);
  });

  it("gives the pack a second round with the failures when the checks fail only on the merged tree, and ships the fix in one merge commit (DISC-53)", async () => {
    const w = await world("conflict");
    let calls = 0;
    const { d, context, runPack } = deps(w, (path) => {
      calls++;
      writeFileSync(join(path, "doc.md"), calls === 1 ? "one\nresolved\nthree\n" : "one\nresolved, with the base's audit carried in\nthree\n");
    });
    const red: StageResult = { outcome: "fail", detail: { error: "1 check failed" }, findings: [{ title: "unit tests failed", body: "S3 documents exactly the registered routes: - GET /docs" }] as never };
    (d.loop.checks as ReturnType<typeof vi.fn>).mockResolvedValueOnce(red).mockResolvedValueOnce({ outcome: "pass" });
    const out = await mergeRound(d, context, input(w));
    expect(out).toMatchObject({ ok: true, resolved: ["doc.md"] });
    expect(runPack).toHaveBeenCalledTimes(2);
    const second = (runPack.mock.calls[1]![2] as { threads: { threads: Array<{ id: string; comments: Array<{ body: string }> }> } }).threads.threads[0]!;
    expect(second.id).toBe("merge-fix");
    expect(second.comments[0]!.body).toContain("GET /docs");
    // The moved-code rule is the machine's line for `merge-fix` (render.ts), not text in the thread's data block (NEW-4).
    expect(second.comments[0]!.body).not.toContain("carry the base's change");
    const head = git(w.remote, "rev-parse", "refs/heads/card");
    expect(wgit(w.workspace.path, "rev-list", "--parents", "-n", "1", head).split(" ").slice(1)).toEqual([w.before, w.base]);
    expect(wgit(w.workspace.path, "show", `${head}:doc.md`)).toBe("one\nresolved, with the base's audit carried in\nthree");
    expect(d.loop.checks).toHaveBeenCalledTimes(2);
  });

  it("says why when the checks could not answer (the budget ran out), and runs no second round for it", async () => {
    const w = await world("conflict");
    const { d, context, runPack } = deps(w, (path) => writeFileSync(join(path, "doc.md"), "one\nresolved\nthree\n"), { outcome: "escalated", detail: { escalation: "env_broken", reason: "the 60 minute checks budget ran out before admin unit tests finished, so they say nothing about the change" } });
    const out = await mergeRound(d, context, input(w));
    expect(out.ok).toBe(false);
    expect(String(out.result.detail?.reason)).toContain("the 60 minute checks budget ran out before admin unit tests finished");
    expect(runPack).toHaveBeenCalledTimes(1);
  });

  it("keeps repairing, up to three rounds, while the merged tree still fails, and hands each round the repo's lint and failing checks to run first (DISC-53: the /docs fix added an import Biome orders elsewhere)", async () => {
    const w = await world("conflict");
    let calls = 0;
    const { d, context, runPack } = deps(w, (path) => {
      calls++;
      writeFileSync(join(path, "doc.md"), `one\nresolved, round ${calls}\nthree\n`);
    });
    (d as { policies: unknown }).policies = { for: async () => ({ decisions: {}, checks: [{ name: "lint", run: "yarn lint" }, { name: "unit tests", run: "yarn test" }, { name: "e2e", run: "yarn e2e" }] }) };
    (d.loop.checks as ReturnType<typeof vi.fn>)
      .mockResolvedValueOnce({ outcome: "fail", findings: [{ title: "unit tests failed", body: "S3 documents exactly the registered routes" }] })
      .mockResolvedValueOnce({ outcome: "fail", findings: [{ title: "lint failed", body: "app.test.ts:1:1 assist/source/organizeImports" }] })
      .mockResolvedValueOnce({ outcome: "pass" });
    const out = await mergeRound(d, context, input(w));
    expect(out).toMatchObject({ ok: true });
    expect(runPack).toHaveBeenCalledTimes(3);
    const body = (n: number) => (runPack.mock.calls[n]![2] as { threads: { threads: Array<{ comments: Array<{ body: string }> }> } }).threads.threads[0]!.comments[0]!.body;
    expect(body(1)).toContain("- unit tests: `yarn test`");
    expect(body(1)).toContain("- lint: `yarn lint`");
    expect(body(1)).not.toContain("yarn e2e");
    expect(body(1)).toContain("Checks to run before the commit:");
    expect(body(1)).not.toMatch(/git rm|git -C|Fix them/);
    expect(body(2)).toContain("organizeImports");
    expect(wgit(w.workspace.path, "show", `${git(w.remote, "rev-parse", "refs/heads/card")}:doc.md`)).toBe("one\nresolved, round 3\nthree");
  });

  it("stops after three repair rounds that leave the merged tree red, and says so", async () => {
    const w = await world("conflict");
    let calls = 0;
    const { d, context, runPack } = deps(w, (path) => writeFileSync(join(path, "doc.md"), `one\nresolved, round ${++calls}\nthree\n`));
    (d.loop.checks as ReturnType<typeof vi.fn>).mockResolvedValue({ outcome: "fail", detail: { error: "lint failed" } });
    const out = await mergeRound(d, context, input(w));
    expect(out.ok).toBe(false);
    expect(runPack).toHaveBeenCalledTimes(4);
    expect(String(out.result.detail?.reason)).toContain("3 rounds with the pack did not fix them");
    expect(git(w.remote, "rev-parse", "refs/heads/card")).toBe(w.before);
  });

  describe("a merge Build must finish (keepUnfinished: DISCOVER-307's parent added port methods its stores lack)", () => {
    it("keeps the resolved merge on the card's branch, moves the card's base, pushes nothing and names what Build must do", async () => {
      const w = await world("conflict");
      let calls = 0;
      const { d, context } = deps(w, (path) => writeFileSync(join(path, "doc.md"), `one\nresolved, round ${++calls}\nthree\n`));
      (d.loop.checks as ReturnType<typeof vi.fn>).mockResolvedValue({ outcome: "fail", detail: { error: "typecheck failed" }, findings: [{ title: "typecheck failed", body: "Store lacks recordNotifiedKeys" }] });
      const out = await mergeRound(d, context, { ...input(w), keepUnfinished: true });
      expect(out.ok).toBe(false);
      if (out.ok || !("needsBuild" in out) || !out.needsBuild) throw new Error("no needsBuild");
      const head = wgit(w.workspace.path, "rev-parse", "HEAD");
      expect(out.needsBuild.head).toBe(head);
      expect(wgit(w.workspace.path, "rev-list", "--parents", "-n", "1", head).split(" ").slice(1)).toEqual([w.before, w.base]);
      expect(wgit(w.workspace.path, "rev-parse", "refs/luna/base")).toBe(w.base);
      expect(out.needsBuild.findings.map((f) => f.title)).toContain("typecheck failed");
      expect(git(w.remote, "rev-parse", "refs/heads/card")).toBe(w.before);
    });

    it("keeps the resolved merge when a repair round needs a file outside its limits (a new migration)", async () => {
      const w = await world("conflict");
      let calls = 0;
      const { d, context } = deps(w, (path) => {
        calls++;
        if (calls === 1) writeFileSync(join(path, "doc.md"), "one\nresolved\nthree\n");
        else writeFileSync(join(path, "other.md"), "a file the repair may not touch\n");
      });
      (d.loop.checks as ReturnType<typeof vi.fn>).mockResolvedValueOnce({ outcome: "fail", detail: { error: "1 check failed" } });
      const out = await mergeRound(d, context, { ...input(w), keepUnfinished: true });
      if (out.ok || !("needsBuild" in out) || !out.needsBuild) throw new Error("no needsBuild");
      expect(out.needsBuild.reason).toContain("other.md");
      expect(wgit(w.workspace.path, "show", "HEAD:doc.md")).toBe("one\nresolved\nthree");
      expect(wgit(w.workspace.path, "show", "HEAD:other.md")).toBe("x");
    });

    it("keeps nothing when the base is red without the card: that is the environment's, not Build's", async () => {
      const w = await world("conflict");
      const { d, context } = deps(w, (path) => writeFileSync(join(path, "doc.md"), "one\nresolved\nthree\n"));
      (d.loop.checks as ReturnType<typeof vi.fn>).mockResolvedValue({ outcome: "escalated", detail: { red_on_base: true, reason: "lint fails on main" } });
      const out = await mergeRound(d, context, { ...input(w), keepUnfinished: true });
      expect(out.ok).toBe(false);
      expect("needsBuild" in out && out.needsBuild).toBeFalsy();
      expect(wgit(w.workspace.path, "rev-parse", "HEAD")).toBe(w.before);
    });
  });

  it("starts the next round from the kept resolution after a failed one: the same conflicts are not resolved again", async () => {
    const w = await world("conflict");
    let calls = 0;
    const first = deps(w, (path) => writeFileSync(join(path, "doc.md"), `one\nresolved, call ${++calls}\nthree\n`));
    // The first round's resolution stands, its checks stay red through every repair round: the round stops.
    (first.d.loop.checks as ReturnType<typeof vi.fn>).mockResolvedValue({ outcome: "fail", detail: { error: "unit tests failed" } });
    const stopped = await mergeRound(first.d, first.context, input(w));
    expect(stopped.ok).toBe(false);
    expect(first.runPack).toHaveBeenCalledTimes(4);
    // Back on the card's own head, the remote untouched; the resolution is kept under the base's name.
    expect(wgit(w.workspace.path, "rev-parse", "HEAD")).toBe(w.before);
    // The next round: the pack is never asked for the resolution again, the checks run on the kept state and pass.
    const next = deps(w, () => {
      throw new Error("the pack must not be asked to resolve the same conflicts again");
    });
    const out = await mergeRound(next.d, next.context, input(w));
    expect(out).toMatchObject({ ok: true, resolved: ["doc.md"] });
    expect(next.runPack).not.toHaveBeenCalled();
    const head = git(w.remote, "rev-parse", "refs/heads/card");
    expect(wgit(w.workspace.path, "rev-list", "--parents", "-n", "1", head).split(" ").slice(1)).toEqual([w.before, w.base]);
    // What the last repair round left is what ships, not a fresh resolution.
    expect(wgit(w.workspace.path, "show", `${head}:doc.md`)).toBe("one\nresolved, call 4\nthree");
  });

  it("ignores a kept resolution made for another head of the card", async () => {
    const w = await world("conflict");
    const first = deps(w, (path) => writeFileSync(join(path, "doc.md"), "one\nold resolution\nthree\n"));
    (first.d.loop.checks as ReturnType<typeof vi.fn>).mockResolvedValue({ outcome: "fail", detail: { error: "red" } });
    await mergeRound(first.d, first.context, input(w));
    // The card moved: a new commit of its own, so the kept merge no longer has this head as a parent.
    writeFileSync(join(w.workspace.path, "other.md"), "card change\n");
    wgit(w.workspace.path, "commit", "-q", "-am", "card: more");
    const moved = wgit(w.workspace.path, "rev-parse", "HEAD");
    const next = deps({ ...w, before: moved }, (path) => writeFileSync(join(path, "doc.md"), "one\nnew resolution\nthree\n"));
    const out = await mergeRound(next.d, next.context, input(w));
    expect(out).toMatchObject({ ok: true });
    expect(next.runPack).toHaveBeenCalledTimes(1);
  });

  it("with no PR yet (the end of Build) merges on the card alone: nothing is pushed, no PR is read, the base is recorded", async () => {
    const w = await world("conflict");
    const { d, context, runPack } = deps(w, (path) => writeFileSync(join(path, "doc.md"), "one\nresolved\nthree\n"));
    const out = await mergeRound(d, context, { ...input(w), number: null });
    expect(out).toMatchObject({ ok: true, resolved: ["doc.md"] });
    expect(runPack).toHaveBeenCalledTimes(1);
    expect(d.github.prHeadSha).not.toHaveBeenCalled();
    expect(d.github.prFacts).not.toHaveBeenCalled();
    const head = wgit(w.workspace.path, "rev-parse", "HEAD");
    expect(wgit(w.workspace.path, "rev-list", "--parents", "-n", "1", head).split(" ").slice(1)).toEqual([w.before, w.base]);
    expect(git(w.remote, "rev-parse", "refs/heads/card")).toBe(w.before);
    expect(wgit(w.workspace.path, "rev-parse", "refs/luna/base")).toBe(w.base);
  });

  it("refuses a second round's edit to a file that neither conflicted nor is the card's, and pushes nothing", async () => {
    const w = await world("conflict");
    let calls = 0;
    const { d, context } = deps(w, (path) => {
      calls++;
      if (calls === 1) writeFileSync(join(path, "doc.md"), "one\nresolved\nthree\n");
      else writeFileSync(join(path, "other.md"), "changed by the second round\n");
    });
    (d.loop.checks as ReturnType<typeof vi.fn>).mockResolvedValueOnce({ outcome: "fail", detail: { error: "1 check failed" } });
    const out = await mergeRound(d, context, input(w));
    expect(out.ok).toBe(false);
    expect(String(out.result.detail?.reason)).toContain("neither conflicted nor are the card's (other.md)");
    expect(git(w.remote, "rev-parse", "refs/heads/card")).toBe(w.before);
  });

  it("asks the checks about the base's own tip, and says the base is red when they fail there too (env_broken, not `other`)", async () => {
    const w = await world("conflict");
    const red: StageResult = { outcome: "escalated", detail: { escalation: "env_broken", red_on_base: true, reason: "machine tests fails on the base commit abc1234 too, so this change did not cause it (src/clone.test.ts)" } };
    const { d, context } = deps(w, (path: string) => writeFileSync(join(path, "doc.md"), "one\nresolved\nthree\n"), red);
    const out = await mergeRound(d, context, input(w));
    expect(out.ok).toBe(false);
    expect(out.result.detail).toMatchObject({ escalation: "env_broken", reason: expect.stringContaining("main is red without this card: machine tests fails on the base commit abc1234 too") });
    expect(d.loop.checks).toHaveBeenCalledWith(expect.anything(), w.before, input(w).base.sha, expect.any(Function));
    expect(git(w.remote, "rev-parse", "refs/heads/card")).toBe(w.before);
  });

  it("pushes nothing when markers are left, when the pack touched another file, or when the checks fail", async () => {
    for (const [name, resolve, checks, said] of [
      ["markers", (path: string) => writeFileSync(join(path, "doc.md"), readFileSync(join(path, "doc.md"), "utf8").replace("three", "3")), { outcome: "pass" }, "conflict markers are left in doc.md"],
      ["outside", (path: string) => { writeFileSync(join(path, "doc.md"), "one\nresolved\nthree\n"); writeFileSync(join(path, "other.md"), "sneaked\n"); }, { outcome: "pass" }, "changed files that had no conflict (other.md)"],
      ["checks", (path: string) => writeFileSync(join(path, "doc.md"), "one\nresolved\nthree\n"), { outcome: "fail", detail: { error: "lint failed" } }, "the checks failed after merging main"],
    ] as const) {
      const w = await world("conflict");
      const { d, context } = deps(w, resolve, checks as StageResult);
      const out = await mergeRound(d, context, input(w));
      expect(out.ok, name).toBe(false);
      expect(String(out.result.detail?.reason), name).toContain(said);
      expect(git(w.remote, "rev-parse", "refs/heads/card"), name).toBe(w.before);
      expect(wgit(w.workspace.path, "rev-parse", "HEAD"), name).toBe(w.before);
    }
  });

  it("shows what shipped in the user's repository, and only that: the markers' commit on the fresh clone never reaches it", async () => {
    const w = await world("conflict");
    const { d, context } = deps(w, (path) => writeFileSync(join(path, "doc.md"), "one\nTWO, the card's rewrite, and a new fact\nthree\n"));
    (d.loop as { fresh?: unknown }).fresh = hostFreshWorkspace;
    const out = await mergeRound(d, context, input(w));
    expect(out).toMatchObject({ ok: true });
    const head = wgit(w.workspace.path, "rev-parse", "HEAD");
    expect(git(w.repo, "rev-parse", "refs/heads/card")).toBe(head);
    expect(git(w.repo, "log", "--format=%s", "card")).not.toContain("conflicts to resolve");
  });

  it("shows the merge in the user's repository when it ran in the card's own folder too", async () => {
    const w = await world("clean");
    const { d, context } = deps(w, null);
    expect(await mergeRound(d, context, input(w))).toMatchObject({ ok: true });
    expect(git(w.repo, "rev-parse", "refs/heads/card")).toBe(wgit(w.workspace.path, "rev-parse", "HEAD"));
  });

  it("says on the card what the round does: the conflicts it resolves and each check it runs, and clears the line when the round ends", async () => {
    const w = await world("conflict");
    const { d, context } = deps(w, (path) => writeFileSync(join(path, "doc.md"), "one\nTWO, the card's rewrite, and a new fact\nthree\n"));
    const labels: Array<string | null> = [];
    (context as { emit?: (kind: string, payload: Record<string, unknown>) => Promise<void> }).emit = async (kind, payload) => void (kind === "stage.activity" && labels.push(payload.label as string | null));
    // The checks report each check as it starts: two on the merged tree, then the one that failed asked again on the base and on the branch.
    (d.loop as { checks: unknown }).checks = vi.fn(async (_context: StageContext, _since: string, _base: string, progress?: (step: { check: string; on: "change" | "base" | "also"; i: number; n: number }) => Promise<void>) => {
      await progress?.({ check: "lint", on: "change", i: 1, n: 2 });
      await progress?.({ check: "unit tests", on: "change", i: 2, n: 2 });
      await progress?.({ check: "unit tests", on: "base", i: 1, n: 1 });
      await progress?.({ check: "unit tests", on: "also", i: 1, n: 1 });
      return { outcome: "pass" } as StageResult;
    });
    const out = await mergeRound(d, context, input(w));
    expect(out).toMatchObject({ ok: true });
    expect(labels).toEqual([
      "Merging main: resolving conflicts in doc.md",
      "Merging main: lint on the merged tree (1 of 2)",
      "Merging main: unit tests on the merged tree (2 of 2)",
      "Merging main: unit tests on main (1 of 1)",
      "Merging main: unit tests on the branch (1 of 1)",
      null,
    ]);
  });

  it("names the first conflicted file and how many more, and clears the line when the round fails", async () => {
    const w = await world("conflict", "doc.md", "a.md", "a.md");
    const { d, context } = deps(w, null, { outcome: "fail", detail: { error: "lint failed" } });
    const labels: Array<string | null> = [];
    (context as { emit?: (kind: string, payload: Record<string, unknown>) => Promise<void> }).emit = async (kind, payload) => void (kind === "stage.activity" && labels.push(payload.label as string | null));
    const out = await mergeRound(d, context, input(w));
    expect(out.ok).toBe(false);
    expect(labels[0]).toBe("Merging main: resolving conflicts in a.md, +1 more");
    expect(labels.at(-1)).toBeNull();
  });

  it("does not start when someone pushed to the PR", async () => {
    const w = await world("conflict");
    const { d, context, runPack } = deps(w, null);
    (d.github.prHeadSha as unknown as ReturnType<typeof vi.fn>).mockResolvedValue("f".repeat(40));
    expect(await mergeRound(d, context, input(w))).toMatchObject({ ok: false, result: { detail: { escalation: "head_moved" } } });
    expect(runPack).not.toHaveBeenCalled();
  });

  it("starts when the PR's head is an older commit of the card's own (DISCOVER-306: the card made commits after its last push, nobody else pushed)", async () => {
    const w = await world("clean");
    const pushed = w.before;
    writeFileSync(join(w.workspace.path, "later.md"), "a commit the card made after its push\n");
    wgit(w.workspace.path, "add", "-A");
    wgit(w.workspace.path, "commit", "-q", "-m", "card: later work, not pushed yet");
    const { d, context } = deps(w, null);
    (d.github.prHeadSha as unknown as ReturnType<typeof vi.fn>).mockResolvedValue(pushed);
    const out = await mergeRound(d, context, input(w));
    expect(out.ok).toBe(true);
    expect(git(w.remote, "log", "-1", "--format=%s", "card")).toMatch(/^Merge/);
  });
});
