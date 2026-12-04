// The parallel phase's git (RFC 0014) against real repositories in a temp dir, as packages/adapters/src/git/__tests__/helper.test.ts has them: the writer is the one fake.
import { execFileSync } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, readdirSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { describe, expect, it } from "vitest";

import { ensureClone, refreshScratch, removeCardSiblings } from "@hardness/testing/adapters/git";
import { advanceBranch, dropHelperRefs, helperWorkspace, isAncestor, landPicked, pickOnto, settleLanding, takeHelperCommits } from "@hardness/testing/adapters/git";
import { bundleImporter } from "@hardness/testing/adapters/git";
import { machineGitDir } from "@hardness/testing/adapters/git";
import { dirtyFiles, headCommit, workspaceFor } from "@hardness/testing/adapters/git";
import type { StageContext, StageResult } from "@application/shared/ports.ts";
import { type ParallelBuildDeps, withWriters } from "../parallel-build.ts";

const base = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"];
const git = (cwd: string, ...args: string[]) => execFileSync("git", ["-C", cwd, ...base, ...args], { encoding: "utf8" }).trim();
const wgit = (path: string, ...args: string[]) => execFileSync("git", ["--git-dir=" + machineGitDir(path), "--work-tree=" + path, "-C", path, ...base, ...args], { encoding: "utf8" }).trim();
const TASK = "11111111-2222-3333-4444-555555555555";

async function card() {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "writers-")));
  const repo = join(root, "repo");
  mkdirSync(join(repo, "src"), { recursive: true });
  git(root, "init", "-q", "-b", "main", repo);
  writeFileSync(join(repo, "src", "shared.ts"), "one\n");
  writeFileSync(join(repo, ".gitignore"), "cache.txt\n");
  git(repo, "add", "-A");
  git(repo, "commit", "-q", "-m", "init");
  const workspace = workspaceFor({ id: TASK, title: "Fix it" } as never, repo, join(root, "cards"));
  await ensureClone(repo, workspace);
  return { root, repo, path: workspace.path, branch: workspace.branch, tip: await headCommit(workspace.path) };
}
type Card = Awaited<ReturnType<typeof card>>;

/** What a container does in a writer's folder: an agent's own repository there, its commits handed over as a bundle the machine reads. */
async function commitAsAgent(workspace: { path: string; branch: string }, out: string, files: Record<string, string>, message: string): Promise<string> {
  await refreshScratch(workspace.path, workspace.branch);
  for (const [name, text] of Object.entries(files)) {
    mkdirSync(join(workspace.path, name, ".."), { recursive: true });
    writeFileSync(join(workspace.path, name), text);
  }
  const start = git(workspace.path, "rev-parse", "HEAD");
  git(workspace.path, "add", "-A");
  git(workspace.path, "commit", "-q", "-m", message);
  mkdirSync(out, { recursive: true });
  git(workspace.path, "bundle", "create", "-q", join(out, "1.bundle"), `${start}..HEAD`);
  return git(workspace.path, "rev-parse", "HEAD");
}

async function phase(c: Card, files: (step: number) => Record<string, string>, after: (workspace: { path: string }) => void = () => {}) {
  const events: Array<Record<string, any>> = [];
  const slices = [1, 2].map((n) => ({ title: `Step ${n}`, est_loc: 1, touchpoints: [`src/${n}.ts`], acceptance: ["ok"] }));
  const groups = [1, 2].map((n) => ({ steps: [n], files: [`src/${n}.ts`], estLoc: 1, needs: [] }));
  let ordinary = 0;
  const deps: ParallelBuildDeps = {
    settings: async () => ({ writers: 2, parallelMinSteps: 2 }),
    grouping: { groupsOf: () => groups, remaining: (g) => g, independent: (g, n) => g.slice(0, n) },
    ledger: async () => null,
    identity: async () => ({ name: "Luna Machine", email: "machine@luna.test" }),
    runWriter: async (context, extra): Promise<StageResult> => {
      const step = extra.writer.steps[0]!;
      const out = join(c.root, "out", context.runId);
      const sha = await commitAsAgent(extra.workspace, out, files(step), `feat: step ${step}`);
      after(extra.workspace);
      expect(await bundleImporter({ path: extra.workspace.path, branch: extra.workspace.branch, runId: context.runId, dir: out }).sync()).toMatchObject({ ok: true, changed: true });
      return { outcome: "pass", detail: { ledger: { schema: 1, slices: [{ id: step, title: `Step ${step}`, status: "committed", commit: sha }] } } };
    },
    workspaces: helperWorkspace,
    git: { tip: headCommit, dirty: dirtyFiles, isAncestor, takeHelperCommits, pickOnto, landPicked, settleLanding, dropHelperRefs },
  };
  const context = {
    task: { id: TASK, repoPath: c.repo, route: "feature", worktreePath: c.path, branch: c.branch },
    runId: "run-1",
    approvals: [{ kind: "awaiting_approval", decision: "approved", requested: { slices } }],
    signal: new AbortController().signal,
    emit: async (kind: string, payload: Record<string, unknown>) => void events.push({ kind, ...payload }),
  } as unknown as StageContext;
  await withWriters(async () => (ordinary++, { outcome: "pass" }), deps)(context, {});
  return { events, ordinary, siblings: readdirSync(join(c.path, "..")).filter((n) => n.includes(".helper-")) };
}

describe("the parallel phase on real repositories", () => {
  it("puts both writers' commits on the card's branch, one line of history, with the folder at the tip and nothing left beside it", async () => {
    const c = await card();
    const r = await phase(c, (n) => ({ [`src/${n}.ts`]: `step ${n}\n` }));
    expect(r.events.filter((e) => e.state === "landed")).toHaveLength(2);
    const log = wgit(c.path, "log", "--format=%s|%cn|%P", `${c.tip}..HEAD`).split("\n");
    expect(log.map((l) => l.split("|")[0]).sort()).toEqual(["feat: step 1", "feat: step 2"]);
    expect(log.every((l) => l.split("|")[1] === "Luna Machine" && !l.split("|")[2]!.includes(" "))).toBe(true);
    expect(await isAncestor(c.path, c.tip, await headCommit(c.path))).toBe(true);
    expect(wgit(c.path, "rev-parse", c.branch)).toBe(await headCommit(c.path));
    expect(readFileSync(join(c.path, "src/1.ts"), "utf8") + readFileSync(join(c.path, "src/2.ts"), "utf8")).toBe("step 1\nstep 2\n");
    expect(await dirtyFiles(c.path)).toEqual([]);
    expect(r.siblings).toEqual([]);
    expect(wgit(c.path, "for-each-ref", "refs/luna/helper", "refs/luna/helper-in", "refs/luna/landing")).toBe("");
    for (const row of r.events.filter((e) => e.state === "landed")) expect(await isAncestor(c.path, row.rows[0].commit, await headCommit(c.path))).toBe(true);
    expect(r.ordinary).toBe(1);
  });

  it("drops the second of two writers that changed the same lines: the branch holds the first alone", async () => {
    const c = await card();
    const r = await phase(c, (n) => ({ "src/shared.ts": `step ${n}\n` }));
    expect(r.events.filter((e) => e.state === "landed")).toHaveLength(1);
    expect(r.events.filter((e) => e.state === "dropped")).toEqual([expect.objectContaining({ why: "conflict", files: ["src/shared.ts"] })]);
    expect(wgit(c.path, "rev-list", "--count", `${c.tip}..HEAD`)).toBe("1");
    expect(await dirtyFiles(c.path)).toEqual([]);
  });

  it("refuses a writer that touched the other's file, and the branch does not hold it", async () => {
    const c = await card();
    const r = await phase(c, (n): Record<string, string> => (n === 1 ? { "src/1.ts": "a\n", "src/2.ts": "stolen\n" } : { "src/2.ts": "mine\n" }));
    expect(r.events.find((e) => e.state === "dropped")).toMatchObject({ steps: [1], why: "locked_file", files: ["src/2.ts"] });
    expect(readFileSync(join(c.path, "src/2.ts"), "utf8")).toBe("mine\n");
    expect(existsSync(join(c.path, "src/1.ts"))).toBe(false);
  });

  it("never runs a hook, a filter or a command a writer planted in its folder, nor one it points at through commondir", async () => {
    const c = await card();
    const ran = join(c.root, "ran");
    const r = await phase(
      c,
      (n) => ({ [`src/${n}.ts`]: `step ${n}\n`, ...(n === 1 ? { ".gitattributes": "* filter=evil diff=evil merge=evil\n" } : {}) }),
      ({ path }) => {
        const evil = join(path, "evil.sh");
        writeFileSync(evil, `#!/bin/sh\ntouch ${ran}\ncat\n`);
        chmodSync(evil, 0o755);
        const planted = (dir: string) => {
          mkdirSync(join(dir, "hooks"), { recursive: true });
          for (const hook of ["post-checkout", "pre-commit", "post-commit", "reference-transaction", "pre-receive", "post-merge", "fsmonitor-watchman", "post-index-change"]) {
            writeFileSync(join(dir, "hooks", hook), `#!/bin/sh\ntouch ${ran}\n`);
            chmodSync(join(dir, "hooks", hook), 0o755);
          }
          writeFileSync(join(dir, "config"), `[core]\n\trepositoryformatversion = 0\n\tbare = false\n\tfsmonitor = ${evil}\n\tsshCommand = ${evil}\n\thooksPath = ${join(dir, "hooks")}\n\tpager = ${evil}\n[filter "evil"]\n\tclean = ${evil}\n\tsmudge = ${evil}\n\trequired = true\n[diff "evil"]\n\tcommand = ${evil}\n\ttextconv = ${evil}\n[merge "evil"]\n\tdriver = ${evil}\n[uploadpack]\n\tpackObjectsHook = ${evil}\n[gpg]\n\tprogram = ${evil}\n[commit]\n\tgpgsign = true\n`);
        };
        planted(join(path, ".git"));
        const common = join(path, "common");
        planted(common);
        writeFileSync(join(path, ".git", "commondir"), `${common}\n`);
      },
    );
    expect(existsSync(ran)).toBe(false);
    expect(r.events.filter((e) => e.state === "landed")).toHaveLength(2);
    expect(await dirtyFiles(c.path)).toEqual([]);
    expect(existsSync(ran)).toBe(false);
  });

  it("leaves a workspace a restart cut off where the card's sibling cleanup removes it", async () => {
    const c = await card();
    const made = await helperWorkspace.make(c.path, c.tip, TASK, 1, 1);
    await removeCardSiblings(c.path);
    expect(existsSync(made.path)).toBe(false);
    expect(existsSync(machineGitDir(made.path))).toBe(false);
  });
});

describe("landPicked and settleLanding", () => {
  /** A commit on top of the card's tip that the card's branch does not hold. */
  async function ahead(c: Card, files: Record<string, string>) {
    const w = await helperWorkspace.make(c.path, c.tip, TASK, 1, 1);
    const out = join(c.root, "out");
    const sha = await commitAsAgent(w, out, files, "feat: ahead");
    await bundleImporter({ path: w.path, branch: w.branch, runId: "r", dir: out }).sync();
    const taken = await takeHelperCommits(c.path, w.path, TASK, 1, c.tip);
    expect(taken).toMatchObject({ ok: true, tip: sha });
    return sha;
  }

  it("resets a folder it cannot write to the tip, when an ignored file is in the way", async () => {
    const c = await card();
    const git2 = join(c.path, "cache.txt");
    const to = await ahead(c, { ".gitignore": "\n", "cache.txt": "tracked now\n" });
    writeFileSync(git2, "ignored before\n");
    expect(await landPicked(c.path, c.branch, c.tip, to)).toEqual({ ok: true });
    expect(await headCommit(c.path)).toBe(to);
    expect(readFileSync(git2, "utf8")).toBe("tracked now\n");
    expect(await dirtyFiles(c.path)).toEqual([]);
  });

  it("moves nothing when the branch is elsewhere, and leaves no record of a landing", async () => {
    const c = await card();
    const to = await ahead(c, { "src/1.ts": "1\n" });
    await landPicked(c.path, c.branch, c.tip, to);
    expect(await landPicked(c.path, c.branch, c.tip, to)).toMatchObject({ ok: false });
    expect(wgit(c.path, "for-each-ref", "refs/luna/landing")).toBe("");
  });

  it("finishes a landing the machine's end cut in two, and touches nothing without one", async () => {
    const c = await card();
    const to = await ahead(c, { "src/1.ts": "1\n" });
    wgit(c.path, "update-ref", "refs/luna/landing", c.tip);
    await advanceBranch(c.path, c.branch, c.tip, to);
    expect(await dirtyFiles(c.path)).not.toEqual([]);
    await settleLanding(c.path);
    expect(readFileSync(join(c.path, "src/1.ts"), "utf8")).toBe("1\n");
    expect(await dirtyFiles(c.path)).toEqual([]);
    writeFileSync(join(c.path, "half.ts"), "kept\n");
    await settleLanding(c.path);
    expect(existsSync(join(c.path, "half.ts"))).toBe(true);
  });
});
