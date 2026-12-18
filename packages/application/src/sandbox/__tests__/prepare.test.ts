// The prepare step: the repository's own commands, run once in the sandbox after an install, so a clone has what its checks and its reviewer need built.
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createHash } from "node:crypto";
import { afterAll, describe, expect, it } from "vitest";

import { sandboxPort } from "@hardness/testing/adapters/docker";
import type { SandboxExec } from "@application/shared/ports/sandbox.ts";
import type { InstallOutcome } from "../install.ts";
import { PolicyStore } from "@application/projects/policy.ts";
import { type PrepareDeps, ensurePrepared, withPrepare } from "../prepare.ts";

const root = mkdtempSync(join(tmpdir(), "prepare-"));
afterAll(() => rmSync(root, { recursive: true, force: true }));
let n = 0;

function setup(over: { prepare?: string[]; exitFor?: (argv: string[]) => number; dirty?: string[]; dirtyBefore?: string[]; nested?: string[] } = {}) {
  const runs: SandboxExec[] = [];
  const asked: unknown[] = [];
  const restored: Array<[string, string[]]> = [];
  let reads = 0;
  const policy = new PolicyStore({ warn: () => {} });
  const deps: PrepareDeps = {
    stateDir: join(root, `state-${++n}`),
    policies: { for: async () => ({ ...(await policy.for(null)), factory: { ...(await policy.for(null)).factory, sandbox: { ...(await policy.for(null)).factory.sandbox, cpu: 6, memory_gb: 12, prepare: over.prepare ?? [] } } }) },
    repoImages: { ensure: async () => ({ image: "repo-image:1" }) },
    sandbox: sandboxPort,
    exec: async (run) => {
      runs.push(run);
      const code = over.exitFor ? over.exitFor(run.argv) : 0;
      return { code, stdout: code ? "Building packages\n" : "built\n", stderr: code ? "error: Cannot find module './dist/index.js'\n" : "" };
    },
    egress: { for: async (request) => (asked.push(request), { allow: ["registry.npmjs.org:443"], allowPrivate: [], proxyImage: "machine:dev" }) },
    removeNested: () => over.nested ?? [],
    dirtyFiles: async () => (reads++ === 0 ? (over.dirtyBefore ?? []) : (over.dirty ?? [])),
    restoreFiles: async (_path, ref, files) => void restored.push([ref, files]),
  };
  const input = { taskId: "_checks", repoPath: "/user/repo", workspace: "/ws/repo/card-1.verify-run1", commit: "a".repeat(40) };
  return { deps, runs, asked, restored, input };
}

/** The stamp file the install keeps for a workspace (install.ts), as the install itself writes it. */
const stampOf = (stateDir: string, taskId: string, workspace: string) => join(stateDir, "tasks", taskId, "install", `${createHash("sha1").update(workspace).digest("hex")}.json`);

describe("ensurePrepared", () => {
  it("does nothing for a repository that sets no prepare commands: today's behaviour", async () => {
    const { deps, runs, input } = setup();
    expect(await ensurePrepared(deps, input)).toEqual({ ok: true, ran: [], notes: [], blocked: [] });
    expect(runs).toHaveLength(0);
  });

  it("runs each command through sh in the repository's image over the clone, with its size and check list, no secret and no credential", async () => {
    const { deps, runs, asked, input } = setup({ prepare: ["pnpm build:libs", "pnpm run codegen"] });
    const out = await ensurePrepared(deps, input);
    expect(out).toMatchObject({ ok: true, ran: ["pnpm build:libs", "pnpm run codegen"] });
    expect(runs.map((r) => r.argv)).toEqual([["sh", "-c", "pnpm build:libs"], ["sh", "-c", "pnpm run codegen"]]);
    expect(runs[0]).toMatchObject({ image: "repo-image:1", worktree: "/ws/repo/card-1.verify-run1", limits: { cpu: 6, memoryGb: 12 }, egress: { allow: ["registry.npmjs.org:443"], proxyImage: "machine:dev" } });
    expect(runs[0]!.cacheVolume).toBe("hardness-cache-repo");
    expect(runs[0]).not.toHaveProperty("secrets");
    expect(asked).toContainEqual({ repoPath: "/user/repo", kind: "check" });
  });

  it("says how long each command took", async () => {
    const { deps, input } = setup({ prepare: ["pnpm build:libs"] });
    let clock = 1_000;
    const real = Date.now;
    Date.now = () => clock;
    try {
      const out = await ensurePrepared({ ...deps, exec: async () => ((clock += 40_000), { code: 0, stdout: "", stderr: "" }) }, input);
      expect(out).toMatchObject({ ok: true, timings: [{ phase: "prepare", step: "pnpm build:libs", ms: 40_000 }] });
    } finally {
      Date.now = real;
    }
  });

  it("runs once per clone: the stamp kept beside the install's says it was done, and a new install (which rewrites the stamp) makes it run again", async () => {
    const { deps, runs, input } = setup({ prepare: ["pnpm build:libs"] });
    const stamp = stampOf(deps.stateDir, input.taskId, input.workspace);
    mkdirSync(join(stamp, ".."), { recursive: true });
    writeFileSync(stamp, JSON.stringify({ key: "install-key-1" }));
    await ensurePrepared(deps, input);
    await ensurePrepared(deps, input);
    expect(runs).toHaveLength(1);
    writeFileSync(stamp, JSON.stringify({ key: "install-key-2" }));
    await ensurePrepared(deps, input);
    expect(runs).toHaveLength(2);
  });

  it("runs again when the commands change, and for another clone", async () => {
    const { deps, runs, input } = setup({ prepare: ["pnpm build:libs"] });
    await ensurePrepared(deps, input);
    await ensurePrepared(deps, { ...input, workspace: "/ws/repo/card-1.base-abc" });
    expect(runs).toHaveLength(2);
    await ensurePrepared({ ...deps, policies: { for: async (repo) => { const p = await deps.policies.for(repo); return { ...p, factory: { ...p.factory, sandbox: { ...p.factory.sandbox, prepare: ["pnpm build:other"] } } }; } } }, input);
    expect(runs).toHaveLength(3);
  });

  it("never stops the run when a command fails: it says so in a note, runs no later command and keeps no stamp, so the next run tries again", async () => {
    const { deps, runs, input } = setup({ prepare: ["pnpm build:libs", "pnpm run codegen"], exitFor: (argv) => (argv[2] === "pnpm build:libs" ? 2 : 0) });
    const out = await ensurePrepared(deps, input);
    // The card's own change may be what does not build yet, and Build is who makes it build.
    expect(out).toMatchObject({ ok: true, ran: [], notes: [expect.stringMatching(/pnpm build:libs.*exit 2.*Cannot find module/)] });
    expect(runs).toHaveLength(1);
    await ensurePrepared(deps, input);
    expect(runs).toHaveLength(2);
  });

  it("says in one note that an install into the container's home is lost, and still runs every command", async () => {
    const { deps, input } = setup({ prepare: ["python3 -m pip install -r r.txt", "mkdir -p config"] });
    const out = await ensurePrepared(deps, input);
    expect(out).toMatchObject({ ok: true, ran: ["python3 -m pip install -r r.txt", "mkdir -p config"] });
    expect(out.ok && out.notes).toEqual([expect.stringMatching(/python3 -m pip install -r r\.txt.*\/work/)]);
  });

  it("says nothing about an install that goes into the clone", async () => {
    const { deps, input } = setup({ prepare: [".venv/bin/pip install -r r.txt"] });
    const out = await ensurePrepared(deps, input);
    expect(out).toMatchObject({ ok: true, notes: [] });
  });

  it("leaves a new file that a stopped run left staged, as the install does", async () => {
    const { deps, restored, input } = setup({ prepare: ["pnpm build:libs"], dirty: ["A  src/new.test.ts"] });
    expect((await ensurePrepared(deps, input)).ok).toBe(true);
    expect(restored).toEqual([]);
  });

  it("puts back a tracked file the commands changed and removes a nested repository they left, as the install does", async () => {
    const { deps, restored, input } = setup({ prepare: ["pnpm build:libs"], dirty: [" M src/generated.ts", "?? dist/"], nested: ["vendor/x"] });
    const out = await ensurePrepared(deps, input);
    expect(restored).toEqual([[input.commit, ["src/generated.ts"]]]);
    expect(out).toMatchObject({ ok: true, notes: expect.arrayContaining([expect.stringMatching(/nested repository \(vendor\/x\)/), expect.stringMatching(/restored tracked files.*src\/generated\.ts/)]) });
  });

  it("leaves the files a tests step staged or changed before the commands, and writes the stamp", async () => {
    const before = ["A  new.test.ts", " M old.test.ts"];
    const { deps, runs, restored, input } = setup({ prepare: ["pnpm build:libs"], dirtyBefore: before, dirty: before });
    const out = await ensurePrepared(deps, input);
    expect(restored).toEqual([]);
    expect(out.ok).toBe(true);
    await ensurePrepared(deps, input);
    expect(runs).toHaveLength(1);
  });

  it("puts back only the files that the commands themselves changed, and never a staged new file", async () => {
    const { deps, restored, input } = setup({ prepare: ["pnpm build:libs"], dirtyBefore: [" M old.test.ts"], dirty: [" M old.test.ts", " M src/generated.ts", "A  made.ts"] });
    await ensurePrepared(deps, input);
    expect(restored).toEqual([[input.commit, ["src/generated.ts"]]]);
  });
});

describe("withPrepare", () => {
  const installed: InstallOutcome = { ok: true, ran: ["pnpm install"], notes: ["n1"], blocked: [] };

  it("runs the prepare step after a successful install and adds what it ran to the install's", async () => {
    const order: string[] = [];
    const both = withPrepare(
      async () => (order.push("install"), installed),
      async () => (order.push("prepare"), { ok: true, ran: ["pnpm build:libs"], notes: ["n2"], blocked: [] }),
    );
    const input = { taskId: "t", repoPath: "/r", workspace: "/w", commit: "a".repeat(40) };
    expect(await both(input)).toEqual({ ok: true, ran: ["pnpm install", "pnpm build:libs"], notes: ["n1", "n2"], blocked: [] });
    expect(order).toEqual(["install", "prepare"]);
  });

  it("keeps each step's time, install first and prepare after", async () => {
    const both = withPrepare(
      async () => ({ ...installed, timings: [{ phase: "install" as const, step: "pnpm install", ms: 90_000 }] }),
      async () => ({ ok: true, ran: ["pnpm build:libs"], notes: [], blocked: [], timings: [{ phase: "prepare" as const, step: "pnpm build:libs", ms: 40_000 }] }),
    );
    const out = await both({ taskId: "t", repoPath: "/r", workspace: "/w", commit: "a".repeat(40) });
    expect(out).toMatchObject({ timings: [{ phase: "install", step: "pnpm install", ms: 90_000 }, { phase: "prepare", step: "pnpm build:libs", ms: 40_000 }] });
  });

  it("does not run it when the install failed, and returns the install's own stop", async () => {
    let prepared = false;
    const failed: InstallOutcome = { ok: false, detail: { step: "install" }, blocked: [] };
    const both = withPrepare(async () => failed, async () => ((prepared = true), { ok: true, ran: [], notes: [], blocked: [] }));
    expect(await both({ taskId: "t", repoPath: "/r", workspace: "/w", commit: "a".repeat(40) })).toBe(failed);
    expect(prepared).toBe(false);
  });

  it("returns the prepare step's stop when it fails", async () => {
    const both = withPrepare(async () => installed, async () => ({ ok: false, detail: { step: "prepare" }, blocked: [] }));
    expect(await both({ taskId: "t", repoPath: "/r", workspace: "/w", commit: "a".repeat(40) })).toMatchObject({ ok: false, detail: { step: "prepare" } });
  });
});
