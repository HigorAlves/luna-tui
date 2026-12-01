// Checks that read only the code (lint, types, format) start in a clean clone of their own while the reviewer works; the test checks run after the review.
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import type { ExecResult } from "../../adapters/process/exec.ts";
import type { StageContext, StageResult } from "../ports.ts";
import { verifyRunner } from "./verify.ts";

const COMMIT = "a".repeat(40);
const ok: ExecResult = { code: 0, stdout: "ok\n", stderr: "" };
const passed: StageResult = { outcome: "pass", detail: { answer: { verdict: "pass", findings: [], results: [], summary: "ok" } } };
const blocker = { path: "a.ts", line: 1, start_line: null, severity: "blocker", category: "correctness", title: "broken", body: "b", suggestion_code: null, confidence: 0.95 };
const CHECKS = [{ name: "lint", run: "pnpm run lint" }, { name: "typecheck", run: "pnpm run typecheck" }, { name: "unit tests", run: "pnpm test" }];

interface Call { cwd: string; script: string; share?: unknown; at: number }

function rig(opts: { pack?: (context: StageContext) => Promise<StageResult>; head?: (path: string) => string; answer?: (call: Call) => ExecResult | Promise<ExecResult>; noFresh?: boolean; execThrowsIn?: string } = {}) {
  const calls: Call[] = [];
  const made: string[] = [];
  const removed: string[] = [];
  let clock = 0;
  const runner = verifyRunner({
    exec: async (_c, args, options) => {
      const call: Call = { cwd: options.cwd!, script: args[args.length - 1]!, share: (options as { share?: unknown }).share, at: clock++ };
      calls.push(call);
      if (opts.execThrowsIn && options.cwd === opts.execThrowsIn) throw new Error("the second container could not start");
      return opts.answer ? opts.answer(call) : ok;
    },
    runPack: opts.pack ?? (async (context) => (await context.started?.({ container: "c-1", inputCommit: null }), passed)),
    stateDir: mkdtempSync(join(tmpdir(), "verify-steady-")),
    gitIdentity: async () => ({ name: "a", email: "a@b" }),
    changedPaths: async () => null,
    imageOf: async () => "sha256:image",
    policy: async () => ({ checks: CHECKS.map((c) => ({ ...c, minutes: 1 })) as never, services: {} }),
    headOf: async (path) => (opts.head ? opts.head(path) : COMMIT),
    ...(opts.noFresh
      ? {}
      : {
          fresh: {
            make: async (_card: string, _branch: string, runId: string) => {
              const path = `/card.verify-${runId.replace(/[^A-Za-z0-9]/g, "")}`;
              made.push(path);
              return { path, commit: COMMIT };
            },
            bringBack: async () => ({ ok: true }),
            remove: async (path: string) => void removed.push(path),
          },
        }),
  });
  const context = { task: { id: "t1", branch: "task/x", worktreePath: "/card", repoPath: "/repo" }, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal } as unknown as StageContext;
  return { runner, context, calls, made, removed };
}
const scripts = (calls: Call[], cwd: string) => calls.filter((c) => c.cwd === cwd).map((c) => c.script);

describe("steady checks beside the review", () => {
  it("run in a clean clone of their own while the reviewer is working, and each runs once: the review's clone runs only the test checks", async () => {
    let seenWhileReviewing: string[] = [];
    const t = rig({
      pack: async (context) => {
        await context.started?.({ container: "c-1", inputCommit: null });
        // Give the steady checks time to run before the review ends.
        await new Promise((r) => setTimeout(r, 30));
        seenWhileReviewing = [...scripts(t.calls, "/card.verify-run1steady")];
        return passed;
      },
    });
    const result = await t.runner(t.context);
    expect(result.outcome).toBe("pass");
    expect(seenWhileReviewing).toEqual(["pnpm run lint", "pnpm run typecheck"]);
    expect(scripts(t.calls, "/card.verify-run1")).toEqual(["pnpm test"]);
    expect(t.calls.filter((c) => c.script === "pnpm run lint")).toHaveLength(1);
    expect(t.made).toContain("/card.verify-run1steady");
    expect(t.removed).toContain("/card.verify-run1steady");
    // The report lists every check once, in the repository's own order.
    expect((result.detail!.checks as Array<{ name?: string }>).map((c) => c.name)).toEqual(["lint", "typecheck", "unit tests"]);
  });

  it("take a share of the sandbox's size, not the repository's full limits a second time; the test checks keep all of it", async () => {
    const t = rig();
    await t.runner(t.context);
    const steady = t.calls.filter((c) => c.cwd.endsWith("steady"));
    expect(steady.length).toBeGreaterThan(0);
    for (const c of steady) expect(c.share).toEqual({ cpu: 0.25, memory: 0.5 });
    for (const c of t.calls.filter((x) => !x.cwd.endsWith("steady"))) expect(c.share).toBeUndefined();
  });

  it("are still reported when the reviewer returns a blocker, and no test check runs", async () => {
    const t = rig({ pack: async (context) => (await context.started?.({ container: "c-1", inputCommit: null }), { outcome: "pass" as const, detail: { answer: { verdict: "fail", summary: "bad", findings: [blocker], results: [] } } }) });
    const result = await t.runner(t.context);
    expect(result.outcome).toBe("fail");
    expect(result.detail).toMatchObject({ step: "review" });
    expect((result.detail!.checks as Array<{ name?: string; ok?: boolean }>).map((c) => [c.name, c.ok])).toEqual([["lint", true], ["typecheck", true]]);
    expect(scripts(t.calls, "/card.verify-run1")).toEqual([]);
    expect(t.removed).toContain("/card.verify-run1steady");
  });

  it("are run again in the review's clone when the reviewer committed (its tests must be linted too), and the early answers are dropped", async () => {
    const t = rig({ head: (path) => (path.endsWith("steady") ? COMMIT : "c".repeat(40)) });
    const result = await t.runner(t.context);
    expect(result.outcome).toBe("pass");
    expect(scripts(t.calls, "/card.verify-run1")).toEqual(["pnpm run lint", "pnpm run typecheck", "pnpm test"]);
  });

  it("go back to the review's clone when the second clone cannot run them, as if they had never started", async () => {
    const t = rig({ execThrowsIn: "/card.verify-run1steady" });
    const result = await t.runner(t.context);
    expect(result.outcome).toBe("pass");
    expect(scripts(t.calls, "/card.verify-run1")).toEqual(["pnpm run lint", "pnpm run typecheck", "pnpm test"]);
  });

  it("fail the stage like any red check, in the repository's order, with the base asked as usual", async () => {
    const t = rig({ answer: (call) => (call.script === "pnpm run lint" ? { code: 1, stdout: "error: unsorted imports", stderr: "" } : ok) });
    const result = await t.runner(t.context);
    expect(result.outcome).toBe("fail");
    expect(result.findings).toMatchObject([{ title: "lint failed" }]);
  });

  it("do not start without a fresh clone to run them in: the checks run after the review, as before", async () => {
    const t = rig({ noFresh: true });
    await t.runner(t.context);
    expect(t.made).toEqual([]);
    expect(t.calls.map((c) => c.script)).toEqual(["pnpm run lint", "pnpm run typecheck", "pnpm test"]);
  });
});
