// A failure in test files the change does not touch is not Build's to fix: those files run again, alone, up to twice before anyone is blamed.
import { fsPort } from "@hardness/testing/adapters/fs";
import { gitPort } from "@hardness/testing/adapters/git";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it, vi } from "vitest";

import type { ExecResult } from "@application/shared/ports/process.ts";
import type { StageContext } from "@application/shared/ports.ts";
import { verifyRunner } from "../verify.ts";

const BASE = "b".repeat(40);
const RED = " FAIL  src/boot.test.ts > boots in time\nError: Test timed out in 20000ms\n";
const fail = (stdout: string): ExecResult => ({ code: 1, stdout, stderr: "" });
const ok: ExecResult = { code: 0, stdout: "ok\n", stderr: "" };

/** `again` answers each narrowed run on the change, in order (the last one repeats); `base` answers the run on the base commit. */
function rig(opts: { changed: string[] | null; again: ExecResult[]; base?: ExecResult; cwd?: string }) {
  const stateDir = mkdtempSync(join(tmpdir(), "verify-flaky-"));
  let reruns = 0;
  const onBase: string[] = [];
  const clone = vi.fn(async () => ({ path: "/base-clone" }));
  const runner = verifyRunner({ git: gitPort, fs: fsPort,
    exec: async (_c, args, options) => {
      const script = args[args.length - 1]!;
      if (options.cwd === "/base-clone") return (onBase.push(script), opts.base ?? ok);
      if (script.includes("'src/boot.test.ts'")) return opts.again[Math.min(reruns++, opts.again.length - 1)]!;
      return fail(RED);
    },
    runPack: async () => ({ outcome: "pass", detail: { answer: { verdict: "pass", findings: [], results: [], summary: "ok" } } }),
    stateDir,
    gitIdentity: async () => ({ name: "a", email: "a@b" }),
    changedPaths: async () => opts.changed,
    imageOf: async () => "sha256:image",
    policy: async () => ({ checks: [{ name: "unit tests", run: "pnpm test", minutes: 1, ...(opts.cwd ? { cwd: opts.cwd } : {}) }] as never, services: {} }),
    baseline: { base: async () => BASE, clone, remove: async () => {}, cache: new Map() as never },
  });
  const context = { task: { id: "t1", branch: "task/x", worktreePath: "/card", repoPath: "/repo" }, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal } as unknown as StageContext;
  return { runner, context, reruns: () => reruns, onBase };
}

describe("a failing test file the change does not touch", () => {
  it("is run again alone up to twice: one that passes the second time is a flake, the check passes, and the report names the files and the runs it took", async () => {
    const { runner, context, reruns } = rig({ changed: ["src/other.ts"], again: [fail(RED), ok] });
    const result = await runner(context);
    expect(result.outcome).toBe("pass");
    expect(reruns()).toBe(2);
    expect(result.detail).toMatchObject({ flaky: [{ name: "unit tests", tests: ["src/boot.test.ts"], reruns: 2, outsideChange: true }] });
  });

  it("goes to the base when it fails both runs, and is the base's when it fails there the same way", async () => {
    const { runner, context, reruns, onBase } = rig({ changed: ["src/other.ts"], again: [fail(RED)], base: fail(RED) });
    const result = await runner(context);
    expect(reruns()).toBe(2);
    expect(onBase).toHaveLength(1);
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ redOnBase: [{ name: "unit tests", tests: ["src/boot.test.ts"] }] });
  });

  it("stays a finding for Build when it fails both runs and passes on the base", async () => {
    const { runner, context, reruns } = rig({ changed: ["src/other.ts"], again: [fail(RED)], base: ok });
    const result = await runner(context);
    expect(reruns()).toBe(2);
    expect(result.outcome).toBe("fail");
    expect(result.findings).toMatchObject([{ title: "unit tests failed" }]);
  });
});

describe("a failing test file the change touches, or one that cannot be placed", () => {
  it("is run again once, as before: the change may have broken it", async () => {
    const touched = rig({ changed: ["src/boot.test.ts"], again: [fail(RED), ok] });
    expect((await touched.runner(touched.context)).outcome).toBe("fail");
    expect(touched.reruns()).toBe(1);
  });

  it("is run again once when the change's files are unknown", async () => {
    const unknown = rig({ changed: null, again: [fail(RED), ok] });
    expect((await unknown.runner(unknown.context)).outcome).toBe("fail");
    expect(unknown.reruns()).toBe(1);
  });

  it("is placed under the check's own folder: a changed path there is the change's", async () => {
    const inFolder = rig({ changed: ["packages/app/src/boot.test.ts"], again: [fail(RED), ok], cwd: "packages/app" });
    expect((await inFolder.runner(inFolder.context)).outcome).toBe("fail");
    expect(inFolder.reruns()).toBe(1);
  });
});
