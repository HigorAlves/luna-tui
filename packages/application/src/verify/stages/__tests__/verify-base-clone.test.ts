// Where Verify's base clone is made: from the card's own folder, one per base commit.
import { fsPort } from "@hardness/testing/adapters/fs";
import { gitPort } from "@hardness/testing/adapters/git";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it, vi } from "vitest";

import type { StageContext } from "@application/shared/ports.ts";
import { verifyRunner } from "../verify.ts";

describe("the base clone of a Verify run", () => {
  it("is made from the card's own folder, never from Verify's clone of it, so it is the card's one clone per base commit that later rounds reuse", async () => {
    const BASE = "b".repeat(40);
    const clone = vi.fn(async (_card: string, _branch: string, _run: string, _sha: string) => ({ path: "/card.base-bbbbbbbbbbbb" }));
    const runner = verifyRunner({ git: { ...gitPort, headCommit: async () => "a".repeat(40) }, fs: fsPort,
      exec: async (_c, _a, options) => (options.cwd === "/card.verify-run1" ? { code: 1, stdout: "error: broken\n", stderr: "" } : { code: 0, stdout: "", stderr: "" }),
      runPack: async () => ({ outcome: "pass", detail: { answer: { verdict: "pass", findings: [], results: [], summary: "ok" } } }),
      stateDir: mkdtempSync(join(tmpdir(), "verify-card-")),
      gitIdentity: async () => ({ name: "a", email: "a@b" }),
      changedPaths: async () => null,
      imageOf: async () => "sha256:image",
      policy: async () => ({ checks: [{ name: "lint", run: "pnpm run lint", minutes: 1 }] as never, services: {} }),
      fresh: {
        make: async () => ({ path: "/card.verify-run1", commit: "a".repeat(40) }),
        bringBack: async () => ({ ok: true }),
        remove: async () => {},
      },
      baseline: { base: async () => BASE, clone, remove: async () => {}, cache: new Map() as never },
    });
    const context = { task: { id: "t1", branch: "task/x", worktreePath: "/card", repoPath: "/repo" }, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal } as unknown as StageContext;
    await runner(context);
    expect(clone).toHaveBeenCalledTimes(1);
    expect(clone.mock.calls[0]![0]).toBe("/card");
  });

  it("asks the base at the card's own start, not where the person's checkout branch left the repository (DISCOVER-301)", async () => {
    const START = "c".repeat(40);
    const CHECKOUT_FORK = "d".repeat(40);
    const clone = vi.fn(async (_card: string, _branch: string, _run: string, _sha: string) => ({ path: "/card.base" }));
    const scopeStartOf = vi.fn(async (_wt: string, _repo: string, start: string) => start);
    const runner = verifyRunner({ git: { ...gitPort, headCommit: async () => "a".repeat(40), branchBase: async () => CHECKOUT_FORK, scopeStartOf }, fs: fsPort,
      exec: async (_c, _a, options) => (options.cwd === "/card.verify-run1" ? { code: 1, stdout: "error: broken\n", stderr: "" } : { code: 0, stdout: "", stderr: "" }),
      runPack: async () => ({ outcome: "pass", detail: { answer: { verdict: "pass", findings: [], results: [], summary: "ok" } } }),
      stateDir: mkdtempSync(join(tmpdir(), "verify-card-")),
      gitIdentity: async () => ({ name: "a", email: "a@b" }),
      changedPaths: async () => null,
      imageOf: async () => "sha256:image",
      policy: async () => ({ checks: [{ name: "lint", run: "pnpm run lint", minutes: 1 }] as never, services: {} }),
      fresh: { make: async () => ({ path: "/card.verify-run1", commit: "a".repeat(40) }), bringBack: async () => ({ ok: true }), remove: async () => {} },
      baseline: { clone, remove: async () => {}, cache: new Map() as never },
    });
    const context = { task: { id: "t1", branch: "task/x", worktreePath: "/card", repoPath: "/repo" }, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], firstInputCommit: START, signal: new AbortController().signal } as unknown as StageContext;
    await runner(context);
    // In the card's folder, where the base clone is made from: a start merged with the parent's branch is a commit `scopeStartOf` writes, and one
    // written in Verify's own clone is in no store the base clone can read (DISCOVER-306 and -307 went round Verify and Build on it).
    expect(scopeStartOf).toHaveBeenCalledWith("/card", "/repo", START);
    expect(clone.mock.calls[0]![0]).toBe("/card");
    expect(clone.mock.calls[0]![3]).toBe(START);
  });

  it("tells `progress` of each check as it starts: on the change, then a failing one on the base and on the second commit (a merge round's card line)", async () => {
    const steps: unknown[] = [];
    const runner = verifyRunner({ git: { ...gitPort, headCommit: async () => "a".repeat(40) }, fs: fsPort,
      exec: async (_c, args, options) => (options.cwd === "/card.verify-run1" && args.join(" ").includes("unit") ? { code: 1, stdout: "error: broken\n", stderr: "" } : { code: 0, stdout: "", stderr: "" }),
      runPack: null,
      stateDir: mkdtempSync(join(tmpdir(), "verify-card-")),
      gitIdentity: async () => ({ name: "a", email: "a@b" }),
      changedPaths: async () => null,
      imageOf: async () => "sha256:image",
      policy: async () => ({ checks: [{ name: "unit", run: "pnpm run unit", minutes: 1 }, { name: "e2e", run: "pnpm run e2e", minutes: 1 }] as never, services: {} }),
      fresh: { make: async () => ({ path: "/card.verify-run1", commit: "a".repeat(40) }), bringBack: async () => ({ ok: true }), remove: async () => {} },
      baseline: { base: async () => "b".repeat(40), also: async () => "c".repeat(40), clone: async (_card, _branch, _run, sha) => ({ path: `/card.base-${sha.slice(0, 4)}` }), remove: async () => {}, cache: new Map() as never },
      progress: async (step) => void steps.push(step),
    });
    const context = { task: { id: "t1", branch: "task/x", worktreePath: "/card", repoPath: "/repo" }, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal } as unknown as StageContext;
    await runner(context);
    expect(steps).toEqual([
      { check: "unit", on: "change", i: 1, n: 2 },
      { check: "e2e", on: "change", i: 2, n: 2 },
      { check: "unit", on: "base", i: 1, n: 1 },
      { check: "unit", on: "also", i: 1, n: 1 },
    ]);
  });
});
