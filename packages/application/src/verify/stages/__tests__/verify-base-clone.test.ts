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
    const runner = verifyRunner({ git: gitPort, fs: fsPort,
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
});
