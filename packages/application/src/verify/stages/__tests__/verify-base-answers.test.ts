// Verify keeps what the base answered on the machine's disk (not in the process), and says in its events whether each answer was kept or asked.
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
const RED = "packages/domain/src/Task/index.ts:8:1 organizeImports\n  × The imports and exports are not sorted.";
const fail = (stdout: string): ExecResult => ({ code: 1, stdout, stderr: "" });

/** A runner on `stateDir` (a new one each call: a machine that restarted) whose lint is red on the change and on the base. */
function machine(stateDir: string, run = "pnpm run lint") {
  const clone = vi.fn(async (_card: string, _branch: string, _run: string, _sha: string) => ({ path: "/card.base-bbbbbbbbbbbb" }));
  const emitted: Array<{ kind: string; payload: Record<string, unknown> }> = [];
  const runner = verifyRunner({ git: gitPort, fs: fsPort,
    exec: async () => fail(RED),
    runPack: async () => ({ outcome: "pass", detail: { answer: { verdict: "pass", findings: [], results: [], summary: "ok" } } }),
    stateDir,
    gitIdentity: async () => ({ name: "a", email: "a@b" }),
    changedPaths: async () => null,
    imageOf: async () => "sha256:image",
    policy: async () => ({ checks: [{ name: "lint", run, minutes: 1 }] as never, services: {} }),
    baseline: { base: async () => BASE, clone, remove: async () => {} },
  });
  const context = {
    task: { id: "t1", branch: "task/x", worktreePath: "/card", repoPath: "/repos/app" },
    stage: "verifying",
    attempt: 1,
    runId: "run-1",
    approvals: [],
    signal: new AbortController().signal,
    emit: async (kind: string, payload: Record<string, unknown>) => void emitted.push({ kind, payload }),
  } as unknown as StageContext;
  return { runner, context, clone, emitted };
}

describe("Verify's answers from the base", () => {
  it("are kept on disk: a machine that restarted does not clone or run the base again for a question it already asked", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "verify-answers-"));
    const first = machine(stateDir);
    expect((await first.runner(first.context)).detail).toMatchObject({ redOnBase: [{ name: "lint" }] });
    expect(first.clone).toHaveBeenCalledTimes(1);
    const second = machine(stateDir);
    expect((await second.runner(second.context)).detail).toMatchObject({ redOnBase: [{ name: "lint" }] });
    expect(second.clone).not.toHaveBeenCalled();
  });

  it("are recorded in the stage's events, a miss when the base was asked and a hit when the answer was kept", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "verify-answers-"));
    const first = machine(stateDir);
    await first.runner(first.context);
    const second = machine(stateDir);
    await second.runner(second.context);
    const of = (m: { emitted: Array<{ kind: string; payload: Record<string, unknown> }> }) => m.emitted.filter((e) => e.kind === "verify.base_answer").map((e) => e.payload);
    expect(of(first)).toEqual([expect.objectContaining({ check: "lint", base: BASE, result: "miss", red: true })]);
    expect(of(second)).toEqual([expect.objectContaining({ check: "lint", base: BASE, result: "hit", red: true })]);
  });

  it("belong to the check's command: the same name with another command is another question", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "verify-answers-"));
    const first = machine(stateDir, "pnpm run lint");
    await first.runner(first.context);
    const other = machine(stateDir, "pnpm run lint:all");
    await other.runner(other.context);
    expect(other.clone).toHaveBeenCalledTimes(1);
  });
});
