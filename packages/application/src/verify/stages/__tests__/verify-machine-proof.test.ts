// A criterion the reviewer left to the machine's checks is tied, in the stage's own verdict, to what that check did.
import { fsPort } from "@hardness/testing/adapters/fs";
import { gitPort } from "@hardness/testing/adapters/git";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import type { ExecResult } from "@application/shared/ports/process.ts";
import type { StageContext } from "@application/shared/ports.ts";
import { verifyRunner } from "../verify.ts";

const BASE = "b".repeat(40);
const LINT_RED = "packages/domain/src/Task/index.ts:8:1 organizeImports\n  × The imports and exports are not sorted.";
const fail = (stdout: string): ExecResult => ({ code: 1, stdout, stderr: "" });
const ok: ExecResult = { code: 0, stdout: "ok\n", stderr: "" };
const proved = { title: "lint passes for the whole repo", criterion: "C3", approach: "proved by the machine's checks", outcome: "pass", proved_by: "machine_checks", check: "lint" };

function rig(opts: { lint: ExecResult; base?: ExecResult; check?: string; checks?: Array<{ name: string; run: string; paths?: string[] }>; changed?: string[] | null }) {
  const runner = verifyRunner({ git: gitPort, fs: fsPort,
    exec: async (_c, _a, options) => (options.cwd === "/base-clone" ? (opts.base ?? ok) : opts.lint),
    runPack: async () => ({ outcome: "pass", detail: { answer: { verdict: "pass", findings: [], results: [{ ...proved, check: opts.check ?? "lint" }], summary: "ok" } } }),
    stateDir: mkdtempSync(join(tmpdir(), "verify-proof-")),
    gitIdentity: async () => ({ name: "a", email: "a@b" }),
    changedPaths: async () => ("changed" in opts ? opts.changed! : null),
    imageOf: async () => "sha256:image",
    policy: async () => ({ checks: (opts.checks ?? [{ name: "lint", run: "pnpm run lint" }]).map((c) => ({ ...c, minutes: 1 })) as never, services: {} }),
    baseline: { base: async () => BASE, clone: async () => ({ path: "/base-clone" }), remove: async () => {}, cache: new Map() as never },
  });
  const context = { task: { id: "t1", branch: "task/x", worktreePath: "/card", repoPath: "/repo" }, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal } as unknown as StageContext;
  return { runner, context };
}
const resultsOf = (r: { detail?: Record<string, unknown> }) => (r.detail?.results ?? []) as Array<{ outcome: string }>;

describe("a criterion proved by the machine's checks", () => {
  it("fails with the check: the stage fails, and the criterion's result says fail, whatever the reviewer wrote", async () => {
    const { runner, context } = rig({ lint: fail("error: boom") });
    const result = await runner(context);
    expect(result.outcome).toBe("fail");
    expect(resultsOf(result)[0]!.outcome).toBe("fail");
    expect(result.detail).toMatchObject({ machineProof: [{ title: proved.title, check: "lint", status: "failed" }] });
  });

  it("is met when the check passes, and the report names the check that proved it", async () => {
    const { runner, context } = rig({ lint: ok });
    const result = await runner(context);
    expect(result.outcome).toBe("pass");
    expect(resultsOf(result)[0]!.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ machineProof: [{ check: "lint", status: "passed" }] });
  });

  it("is met, with the base named, when the check fails on the base the same way: not the change's", async () => {
    const { runner, context } = rig({ lint: fail(LINT_RED), base: fail(LINT_RED) });
    const result = await runner(context);
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ machineProof: [{ check: "lint", status: "base" }] });
  });

  it("is left unproven, with a should_fix finding that does not fail the stage, when the check it names did not run", async () => {
    const skipped = rig({ lint: ok, check: "types", checks: [{ name: "lint", run: "pnpm run lint" }, { name: "types", run: "pnpm run types", paths: ["types/**"] }], changed: ["src/a.ts"] });
    const result = await skipped.runner(skipped.context);
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ machineProof: [{ check: "types", status: "not_run" }] });
    expect((result.findings ?? []).filter((f) => f.severity === "should_fix" && f.category === "missing_criterion")).toHaveLength(1);
    const unknown = rig({ lint: ok, check: "no-such-check" });
    expect((await unknown.runner(unknown.context)).detail).toMatchObject({ machineProof: [{ status: "unknown" }] });
  });
});

describe("the second opinion on the report", () => {
  const withHelpers = async (helpers: unknown) => {
    const runner = verifyRunner({ git: gitPort, fs: fsPort,
      exec: async () => ok,
      runPack: async () => ({ outcome: "pass", detail: { answer: { verdict: "pass", findings: [], results: [], summary: "ok" }, ...(helpers === undefined ? {} : { helpers }) } }),
      stateDir: mkdtempSync(join(tmpdir(), "verify-opinion-")),
      gitIdentity: async () => ({ name: "a", email: "a@b" }),
      changedPaths: async () => null,
      imageOf: async () => "sha256:image",
      policy: async () => ({ checks: [{ name: "lint", run: "pnpm run lint", minutes: 1 }] as never, services: {} }),
    });
    return runner(rig({ lint: ok }).context);
  };

  it("is a note when the reviewer had none, and the stage still passes", async () => {
    const result = await withHelpers([{ role: "second-opinion", engine: "claude:opus", status: "failed", error: "Reached maximum number of turns (25)" }]);
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ secondOpinion: { status: "missing" } });
    expect(result.findings).toMatchObject([{ severity: "nit", title: "this review had no second opinion" }]);
  });

  it("says nothing for a whole one, or when the run had no helper to ask", async () => {
    expect((await withHelpers([{ role: "second-opinion", engine: "claude:opus", status: "answered" }])).findings ?? []).toEqual([]);
    const none = await withHelpers(undefined);
    expect(none.findings ?? []).toEqual([]);
    expect(none.detail!.secondOpinion).toBeUndefined();
  });
});
