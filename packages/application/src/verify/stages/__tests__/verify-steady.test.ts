// The checks start in a clean clone of their own while the reviewer works: the ones that read only the code (lint, types, format) and the test checks.
import { fsPort } from "@hardness/testing/adapters/fs";
import { gitPort } from "@hardness/testing/adapters/git";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it, vi } from "vitest";

import type { ExecResult } from "@application/shared/ports/process.ts";
import type { StageContext, StageResult } from "@application/shared/ports.ts";
import { BESIDE_TEST_SHARE, STEADY_SHARE } from "../verify-steady.ts";
import { verifyRunner } from "../verify.ts";

const COMMIT = "a".repeat(40);
const ok: ExecResult = { code: 0, stdout: "ok\n", stderr: "" };
const passed: StageResult = { outcome: "pass", detail: { answer: { verdict: "pass", findings: [], results: [], summary: "ok" } } };
const blocker = { path: "a.ts", line: 1, start_line: null, severity: "blocker", category: "correctness", title: "broken", body: "b", suggestion_code: null, confidence: 0.95 };
const CHECKS = [{ name: "lint", run: "pnpm run lint" }, { name: "typecheck", run: "pnpm run typecheck" }, { name: "unit tests", run: "pnpm test" }];

interface Call { cwd: string; script: string; share?: unknown; at: number }

function rig(opts: { pack?: (context: StageContext) => Promise<StageResult>; head?: (path: string) => string; answer?: (call: Call) => ExecResult | Promise<ExecResult>; nameStatus?: string; checks?: Array<Record<string, unknown>>; noFresh?: boolean; execThrowsIn?: string; base?: string; services?: Record<string, unknown>; verify?: Record<string, unknown> } = {}) {
  const calls: Call[] = [];
  const made: string[] = [];
  const removed: string[] = [];
  const broughtBack: string[] = [];
  let clock = 0;
  const runner = verifyRunner({ git: { ...gitPort, diffNameStatus: async () => opts.nameStatus ?? "A\tsrc/__tests__/added.test.ts" }, fs: fsPort,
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
    policy: async () => ({ checks: (opts.checks ?? CHECKS).map((c) => ({ ...c, minutes: 1 })) as never, services: (opts.services ?? {}) as never, ...(opts.verify ? { verify: opts.verify as never } : {}) }),
    headOf: async (path) => (opts.head ? opts.head(path) : COMMIT),
    ...(opts.base
      ? { baseline: { base: async () => "b".repeat(40), clone: async () => ({ path: "/card.base" }), remove: async () => {} } as never }
      : {}),
    ...(opts.noFresh
      ? {}
      : {
          fresh: {
            make: async (_card: string, _branch: string, runId: string) => {
              const path = `/card.verify-${runId.replace(/[^A-Za-z0-9]/g, "")}`;
              made.push(path);
              return { path, commit: COMMIT };
            },
            bringBack: async (_card: string, path: string) => (broughtBack.push(path), { ok: true }),
            remove: async (path: string) => void removed.push(path),
          },
        }),
  });
  const context = { task: { id: "t1", branch: "task/x", worktreePath: "/card", repoPath: "/repo" }, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal } as unknown as StageContext;
  return { runner, context, calls, made, removed, broughtBack };
}
const scripts = (calls: Call[], cwd: string) => calls.filter((c) => c.cwd === cwd).map((c) => c.script);

describe("checks beside the review", () => {
  it("run in a clean clone of their own while the reviewer is working, and each runs once: the review's clone runs none", async () => {
    let seenWhileReviewing: string[] = [];
    const t = rig({
      pack: async (context) => {
        await context.started?.({ container: "c-1", inputCommit: null });
        // The review ends only after the three steady checks ran.
        await vi.waitFor(() => expect(scripts(t.calls, "/card.verify-run1steady")).toHaveLength(3), { timeout: 2_000, interval: 5 });
        seenWhileReviewing = [...scripts(t.calls, "/card.verify-run1steady")];
        return passed;
      },
    });
    const result = await t.runner(t.context);
    expect(result.outcome).toBe("pass");
    expect(seenWhileReviewing).toEqual(["pnpm run lint", "pnpm run typecheck", "pnpm test"]);
    expect(scripts(t.calls, "/card.verify-run1")).toEqual([]);
    expect(t.calls.filter((c) => c.script === "pnpm run lint")).toHaveLength(1);
    expect(t.made).toContain("/card.verify-run1steady");
    expect(t.removed).toContain("/card.verify-run1steady");
    // The report lists every check once, in the repository's own order.
    expect((result.detail!.checks as Array<{ name?: string; answered?: string }>).map((c) => [c.name, c.answered])).toEqual([["lint", "beside"], ["typecheck", "beside"], ["unit tests", "beside"]]);
  });

  it("take a share of the sandbox's size, not the repository's full limits a second time: a quarter of the CPUs for the steady checks, half for the tests", async () => {
    const t = rig();
    await t.runner(t.context);
    const steady = t.calls.filter((c) => c.cwd.endsWith("steady"));
    expect(steady.map((c) => c.share)).toEqual([STEADY_SHARE, STEADY_SHARE, BESIDE_TEST_SHARE]);
    expect(BESIDE_TEST_SHARE).toEqual({ cpu: 0.5, memory: 0.5 });
    for (const c of t.calls.filter((x) => !x.cwd.endsWith("steady"))) expect(c.share).toBeUndefined();
  });

  it("run a test check again alone at full size in the review's clone when a signal killed it beside the reviewer", async () => {
    const t = rig({ answer: (call) => (call.script === "pnpm test" && call.cwd.endsWith("steady") ? { code: 137, stdout: "", stderr: "" } : ok) });
    const result = await t.runner(t.context);
    expect(result.outcome).toBe("pass");
    expect(scripts(t.calls, "/card.verify-run1")).toEqual(["pnpm test"]);
    expect((result.detail!.checks as Array<{ name?: string; answered?: string }>).find((c) => c.name === "unit tests")!.answered).toBe("whole");
  });

  it("leave a test check that writes a coverage report to the review's clone, where the report is read", async () => {
    const t = rig({ checks: [...CHECKS.slice(0, 2), { name: "unit tests", run: "pnpm test", coverage: "coverage/lcov.info" }] });
    await t.runner(t.context);
    expect(scripts(t.calls, "/card.verify-run1steady")).toEqual(["pnpm run lint", "pnpm run typecheck"]);
    expect(scripts(t.calls, "/card.verify-run1")).toEqual(["pnpm test"]);
  });

  it("are still reported when the reviewer returns a blocker, and no test check runs", async () => {
    const t = rig({ pack: async (context) => (await context.started?.({ container: "c-1", inputCommit: null }), { outcome: "pass" as const, detail: { answer: { verdict: "fail", summary: "bad", findings: [blocker], results: [] } } }) });
    const result = await t.runner(t.context);
    expect(result.outcome).toBe("fail");
    expect(result.detail).toMatchObject({ step: "review" });
    expect((result.detail!.checks as Array<{ name?: string; ok?: boolean }>).map((c) => [c.name, c.ok])).toEqual([["lint", true], ["typecheck", true], ["unit tests", true]]);
    expect(scripts(t.calls, "/card.verify-run1")).toEqual([]);
    expect(t.removed).toContain("/card.verify-run1steady");
  });

  it("run again in the review's clone when the reviewer committed (its tests must be linted too), and the test check only for the reviewer's test files", async () => {
    const t = rig({ head: (path) => (path.endsWith("steady") ? COMMIT : "c".repeat(40)) });
    const result = await t.runner(t.context);
    expect(result.outcome).toBe("pass");
    expect(scripts(t.calls, "/card.verify-run1")).toEqual(["pnpm run lint", "pnpm run typecheck", "pnpm test 'src/__tests__/added.test.ts'"]);
    expect((result.detail!.checks as Array<{ name?: string; answered?: string }>).map((c) => [c.name, c.answered])).toEqual([["lint", "whole"], ["typecheck", "whole"], ["unit tests", "narrowed"]]);
  });

  it("run a test check whole when the reviewer's commit holds more than new or changed test files (a fixture, a snapshot, a helper, a removed test)", async () => {
    for (const extra of ["M\tsrc/__fixtures__/data.json", "M\tsrc/__tests__/helpers.ts", "M\tsrc/__tests__/a.test.ts.snap", "D\tsrc/__tests__/old.test.ts", "R100\tsrc/__tests__/a.test.ts\tsrc/__tests__/b.test.ts"]) {
      const t = rig({ head: (path) => (path.endsWith("steady") ? COMMIT : "c".repeat(40)), nameStatus: `A\tsrc/__tests__/added.test.ts\n${extra}` });
      const result = await t.runner(t.context);
      expect(result.outcome, extra).toBe("pass");
      expect(scripts(t.calls, "/card.verify-run1"), extra).toEqual(["pnpm run lint", "pnpm run typecheck", "pnpm test"]);
      expect((result.detail!.checks as Array<{ name?: string; answered?: string }>).find((c) => c.name === "unit tests")!.answered, extra).toBe("whole");
    }
  });

  it("run a test check whole when its narrowed run fails, so the reviewer's failing test is judged as before", async () => {
    const t = rig({ head: (path) => (path.endsWith("steady") ? COMMIT : "c".repeat(40)), answer: (call) => (call.script.startsWith("pnpm test") && !call.cwd.endsWith("steady") ? { code: 1, stdout: "No test files found", stderr: "" } : ok) });
    const result = await t.runner(t.context);
    expect(scripts(t.calls, "/card.verify-run1").slice(2)).toEqual(["pnpm test 'src/__tests__/added.test.ts'", "pnpm test"]);
    expect(result.outcome).toBe("fail");
    expect(result.findings).toMatchObject([{ title: "unit tests failed" }]);
  });

  it("run a test check whole when it failed beside the review and the reviewer committed", async () => {
    const t = rig({ head: (path) => (path.endsWith("steady") ? COMMIT : "c".repeat(40)), answer: (call) => (call.script === "pnpm test" && call.cwd.endsWith("steady") ? { code: 1, stdout: "FAIL src/a.test.ts", stderr: "" } : ok) });
    const result = await t.runner(t.context);
    expect(scripts(t.calls, "/card.verify-run1").slice(2)).toEqual(["pnpm test"]);
    expect(result.outcome).toBe("pass");
  });

  it("run a test check whole when the repository has services and the reviewer committed: a new test can disturb another through shared state", async () => {
    const t = rig({ head: (path) => (path.endsWith("steady") ? COMMIT : "c".repeat(40)), services: { postgres: { image: "postgres:16" } } });
    const result = await t.runner(t.context);
    expect(result.outcome).toBe("pass");
    expect(scripts(t.calls, "/card.verify-run1")).toEqual(["pnpm run lint", "pnpm run typecheck", "pnpm test"]);
    expect((result.detail!.checks as Array<{ name?: string; answered?: string }>).map((c) => [c.name, c.answered])).toEqual([["lint", "whole"], ["typecheck", "whole"], ["unit tests", "whole"]]);
  });

  it("run a test check whole with services even when the reviewer's files are outside its folder", async () => {
    const t = rig({ head: (path) => (path.endsWith("steady") ? COMMIT : "c".repeat(40)), services: { postgres: { image: "postgres:16" } }, checks: [{ name: "unit tests", run: "pnpm test", cwd: "web" }], nameStatus: "A\tapi/src/y.test.ts" });
    const result = await t.runner(t.context);
    expect(scripts(t.calls, "/card.verify-run1")).toEqual(["cd 'web' && pnpm test"]);
    expect((result.detail!.checks as Array<{ answered?: string }>)[0]!.answered).toBe("whole");
  });

  it("run the test checks after the review, as before, when verify.beside_tests is off, and keep the steady checks beside it", async () => {
    const t = rig({ verify: { beside_tests: "off" } });
    const result = await t.runner(t.context);
    expect(result.outcome).toBe("pass");
    expect(scripts(t.calls, "/card.verify-run1steady")).toEqual(["pnpm run lint", "pnpm run typecheck"]);
    expect(scripts(t.calls, "/card.verify-run1")).toEqual(["pnpm test"]);
    expect((result.detail!.checks as Array<{ name?: string; answered?: string }>).map((c) => [c.name, c.answered])).toEqual([["lint", "beside"], ["typecheck", "beside"], ["unit tests", "whole"]]);
  });

  it("give the test checks beside the review the share verify.beside_tests names", async () => {
    const t = rig({ verify: { beside_tests: { cpu: 0.75, memory: 0.25 } } });
    await t.runner(t.context);
    expect(t.calls.filter((c) => c.cwd.endsWith("steady")).map((c) => c.share)).toEqual([STEADY_SHARE, STEADY_SHARE, { cpu: 0.75, memory: 0.25 }]);
  });

  it("narrow a check that runs in a folder to the reviewer's files under it, with the folder taken off, and keep its beside answer when none is under it", async () => {
    const folder = (cwd: string) => ({ name: "unit tests", run: "pnpm test", cwd });
    const inside = rig({ head: (path) => (path.endsWith("steady") ? COMMIT : "c".repeat(40)), checks: [folder("web")], nameStatus: "A\tweb/src/x.test.ts\nA\tapi/src/y.test.ts" });
    await inside.runner(inside.context);
    expect(scripts(inside.calls, "/card.verify-run1")).toEqual(["cd 'web' && pnpm test 'src/x.test.ts'"]);
    const outside = rig({ head: (path) => (path.endsWith("steady") ? COMMIT : "c".repeat(40)), checks: [folder("web")], nameStatus: "A\tapi/src/y.test.ts" });
    const result = await outside.runner(outside.context);
    expect(scripts(outside.calls, "/card.verify-run1")).toEqual([]);
    expect((result.detail!.checks as Array<{ answered?: string }>)[0]!.answered).toBe("beside");
  });

  // The reviewer's own test broke lint: the card's code was clean, its test is not on the branch, and Build was sent a failure it could not find.
  const committed = (path: string) => (path.endsWith("steady") ? COMMIT : "c".repeat(40));
  const lintRed = (stdout: string): ExecResult => ({ code: 1, stdout, stderr: "" });
  const OLD = "old/a.ts:1:1 lint/imports ━━━━━━━━\n  × The imports are not sorted.\n";
  const OWN = "test/reviewer.test.ts format ━━━━━━━━\n  × Formatter would have printed the following content:\n";
  const MINE = "src/mine.ts:4:1 lint/unused ━━━━━━━━\n  × This variable is unused.\n";

  it("answer for the card when only the reviewer's commit fails one: the stage passes, and the reviewer's tests are left out of the branch and said so", async () => {
    const t = rig({ head: committed, answer: (call) => (call.script === "pnpm run lint" && call.cwd === "/card.verify-run1" ? lintRed(OWN) : ok) });
    const result = await t.runner(t.context);
    expect(result.outcome).toBe("pass");
    expect(t.broughtBack).toEqual([]);
    expect(result.detail!.reviewerTests).toMatchObject({ leftOut: true, checks: ["lint"] });
    expect(result.findings).toMatchObject([{ severity: "nit", title: "the reviewer's own tests fail lint, so they were left out of the branch" }]);
    expect(result.findings![0]!.body).toContain("test/reviewer.test.ts format");
  });

  it("answer for the card when the base is red too: the reviewer's own lines on top of it are not the change's", async () => {
    const t = rig({
      base: "red",
      head: committed,
      answer: (call) => (call.script !== "pnpm run lint" ? ok : lintRed(call.cwd === "/card.verify-run1" ? OLD + OWN : OLD)),
    });
    const result = await t.runner(t.context);
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ redOnBase: [{ name: "lint" }], reviewerTests: { leftOut: true, checks: ["lint"] } });
    expect(t.broughtBack).toEqual([]);
  });

  it("still fail the stage when the card's own code fails one, whatever the reviewer committed, with the lines only the change has first", async () => {
    const t = rig({
      base: "red",
      head: committed,
      answer: (call) => (call.script !== "pnpm run lint" ? ok : lintRed(call.cwd === "/card.verify-run1" ? OLD + MINE + OWN : call.cwd === "/card.base" ? OLD : OLD + MINE)),
    });
    const result = await t.runner(t.context);
    expect(result.outcome).toBe("fail");
    expect(result.findings).toMatchObject([{ title: "lint failed" }]);
    const body = result.findings![0]!.body;
    expect(body.startsWith("Only on this change")).toBe(true);
    expect(body.split("\n\n")[0]).toContain("src/mine.ts");
    expect(body).not.toContain("test/reviewer.test.ts");
    expect(body.split("\n\n")[0]).not.toContain("old/a.ts");
  });

  it("bring the reviewer's tests back when its commit adds no failing line of its own", async () => {
    const t = rig({ base: "red", head: committed, answer: (call) => (call.script === "pnpm run lint" ? lintRed(OLD) : ok) });
    const result = await t.runner(t.context);
    expect(result.outcome).toBe("pass");
    expect(t.broughtBack).toEqual(["/card.verify-run1"]);
    expect(result.detail!.reviewerTests).toBeUndefined();
  });

  it("make no second clone when the reviewer never started a container: every check runs in the review's clone", async () => {
    const t = rig({ pack: async () => passed });
    const result = await t.runner(t.context);
    expect(result.outcome).toBe("pass");
    expect(t.made).toEqual(["/card.verify-run1"]);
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
