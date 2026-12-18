import { fsPort } from "@hardness/testing/adapters/fs";
import { gitPort } from "@hardness/testing/adapters/git";
import { RepoImageError } from "@application/sandbox/repo-images.ts";
import { EgressUnsupportedError } from "@application/shared/ports/sandbox.ts";
import { InstallFailedError } from "@application/sandbox/install.ts";
import { mkdtempSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileCheckDurations } from "../check-durations.ts";
import { describe, expect, it, vi } from "vitest";

import type { TaskRow } from "@hardness/domain/tasks";
import type { ExecResult } from "@application/shared/ports/process.ts";
import type { StageContext, StageResult } from "@application/shared/ports.ts";
import { mkdirSync, writeFileSync } from "node:fs";
import { findingId } from "@hardness/contracts";
import type { Decide } from "../check-decide.ts";
import { verifyRunner } from "../verify.ts";
import { MEMORY_RETRY_FACTOR } from "../sweep.ts";

const finding = (over: Record<string, unknown> = {}) => ({
  path: "a.ts",
  line: 3,
  start_line: null,
  severity: "bug",
  title: "off by one",
  body: "b",
  suggestion_code: null,
  confidence: 0.9,
  ...over,
});

function setup(opts: {
  checks?: Record<string, ExecResult>;
  detected?: Record<string, unknown>;
  pack?: StageResult;
  controller?: AbortController;
  noPack?: boolean;
  identity?: { name: string; email: string } | null;
  /** The size count, to see what it was asked. */
  diffStat?: (worktreePath: string, repoPath: string | null, start?: string | null) => Promise<{ added: number; removed: number } | null>;
  /** The repo's own checks from luna.yaml; undefined means none declared. */
  lunaChecks?: Array<{ name: string; run: string; cwd?: string; paths?: string[]; coverage?: string }>;
  /** A real directory standing in for the task worktree (default /wt). */
  worktree?: string;
  diffSince?: (worktreePath: string, repoPath: string) => Promise<string | null>;
  changed?: string[] | null;
  services?: Record<string, { image: string; exports?: Record<string, string> }>;
  decide?: Decide | null;
  decisions?: Record<string, Record<string, { proceed?: number; flag?: number }>>;
  /** The repo's `verify` section as the machine reads it. */
  verify?: { coverage_drop_max?: number; mutation?: { command: string | null; min_score: number } };
  /** The counted diff of the card's own change, and the repo's `size` section. */
  counted?: { added: number; removed: number } | null;
  size?: { target_loc: [number, number]; hard_limit_loc: number; max_children: number; max_rounds: number; depth: number };
  approvals?: StageContext["approvals"];
  /** The compliance review beside the review pack. */
  compliance?: NonNullable<Parameters<typeof verifyRunner>[0]["compliance"]>;
  /** The docs-drift note beside the review pack. */
  docsDrift?: NonNullable<Parameters<typeof verifyRunner>[0]["docsDrift"]>;
  /** An exec that can open a session of checks sharing one set of services. */
  session?: () => Promise<{ exec: (command: string, args: string[], options?: unknown) => Promise<ExecResult>; close: () => Promise<void> }>;
  /** The tests commit's files the repo's formatter alone changed since, and the tests commit the context names. */
  reformatted?: string[];
  /** The commit the card's change starts from, as the git port names it; absent, it is unknown. */
  base?: string | null;
}) {
  const stateDir = mkdtempSync(join(tmpdir(), "verify-"));
  const calls: string[][] = [];
  const exec = Object.assign(vi.fn(async (command: string, args: string[], _options?: { env?: NodeJS.ProcessEnv; services?: unknown }) => {
    calls.push([command, ...args]);
    return opts.checks?.[[command, ...args].join(" ")] ?? { code: 0, stdout: "ok\n", stderr: "" };
  }), opts.session ? { session: opts.session } : {});
  const runPack = vi.fn(async () => opts.pack ?? { outcome: "pass" as const, detail: { answer: { verdict: "pass", summary: "fine", findings: [] } } });
  const run = verifyRunner({ git: { ...gitPort, branchBase: async () => opts.base ?? null }, fs: fsPort,
    exec,
    runPack: opts.noPack ? null : runPack,
    ...(opts.compliance ? { compliance: opts.compliance } : {}),
    ...(opts.docsDrift ? { docsDrift: opts.docsDrift } : {}),
    stateDir,
    detect: async () => (opts.detected ?? { manager: "pnpm", test: ["pnpm", "run", "test"], lint: ["pnpm", "run", "lint"] }) as never,
    gitIdentity: async () => ("identity" in opts ? opts.identity! : { name: "Ada L", email: "ada@x.dev" }),
    policy: async () => ({ checks: opts.lunaChecks ?? null, services: opts.services ?? {}, decisions: opts.decisions ?? {}, ...(opts.verify ? { verify: opts.verify } : {}), ...(opts.size ? { size: opts.size } : {}) }),
    ...("counted" in opts ? { diffStat: async () => opts.counted! } : {}),
    ...(opts.diffStat ? { diffStat: opts.diffStat } : {}),
    ...("decide" in opts ? { decide: opts.decide } : {}),
    changedPaths: async () => ("changed" in opts ? opts.changed! : null),
    ...(opts.diffSince ? { diffSince: opts.diffSince } : {}),
    ...(opts.reformatted ? { reformattedTests: async () => opts.reformatted! } : {}),
  });
  const controller = opts.controller ?? new AbortController();
  const context: StageContext = {
    task: { id: "t1", worktreePath: opts.worktree ?? "/wt", repoPath: "/repo" } as unknown as TaskRow,
    stage: "verifying",
    attempt: 1,
    runId: "run-1",
    approvals: opts.approvals ?? [],
    signal: controller.signal,
    ...(opts.reformatted ? { testsCommit: "c".repeat(40) } : {}),
  };
  return { run, context, exec, runPack, calls, stateDir };
}

describe("verifying stage", () => {
  describe("findings as the diagram draws them", () => {
    const answer = (findings: unknown[]): StageResult => ({ outcome: "pass", detail: { answer: { summary: "s", findings } } });

    it("gives each finding an id and merges duplicates, the highest level winning; an old-shape finding still reads", async () => {
      const old = finding({ severity: "nit", confidence: 0.4 });
      const again = finding({ severity: "blocker", confidence: 0.9 });
      const other = finding({ line: 40, title: "other", severity: "should_fix", criterion_ref: "C2", category: "missing_criterion" });
      const { run, context } = setup({ pack: answer([old, again, other]) });
      const result = await run(context);
      const found = result.findings as Array<{ id: string; severity: string; title: string; criterion_ref?: string }>;
      expect(found).toHaveLength(2);
      expect(found[0]).toMatchObject({ id: findingId(old as never), severity: "blocker", title: "off by one" });
      expect(found[1]).toMatchObject({ id: findingId(other as never), criterion_ref: "C2" });
    });

    it("fails only on a blocker; should_fix and nit ride on the report", async () => {
      const soft = setup({ pack: answer([finding({ severity: "should_fix", confidence: 1 }), finding({ line: 9, title: "n", severity: "nit", confidence: 1 })]) });
      const passed = await soft.run(soft.context);
      expect(passed.outcome).toBe("pass");
      expect(passed.findings).toHaveLength(2);
      const hard = setup({ pack: answer([finding({ severity: "blocker", confidence: 0.9 })]) });
      expect((await hard.run(hard.context)).outcome).toBe("fail");
    });
  });

  describe("a finding under the confidence bar", () => {
    const answer = (findings: unknown[]): StageResult => ({ outcome: "pass", detail: { answer: { summary: "s", findings } } });
    it("stays on the report as a note and never counts as work for Build: the prompt asks for no finding under 0.8", async () => {
      const { run, context } = setup({ pack: answer([finding({ title: "sure", severity: "should_fix", confidence: 0.9 }), finding({ line: 8, title: "unsure", severity: "should_fix", confidence: 0.5 })]) });
      const result = await run(context);
      const found = result.findings as Array<{ title: string; review_note?: boolean }>;
      expect(found.find((f) => f.title === "sure")?.review_note).toBeUndefined();
      expect(found.find((f) => f.title === "unsure")?.review_note).toBe(true);
      expect((result.detail?.findings as typeof found).find((f) => f.title === "unsure")?.review_note).toBe(true);
    });

    it("is held back too when the pack's own verdict fails the stage", async () => {
      const { run, context } = setup({ pack: { outcome: "fail", detail: { answer: { verdict: "fail", summary: "s", findings: [finding({ confidence: 0.4 })] } }, findings: [finding({ confidence: 0.4 })] } as StageResult });
      const result = await run(context);
      expect((result.findings as Array<{ review_note?: boolean }>)[0]?.review_note).toBe(true);
    });
  });

  describe("a locked test the repo's formatter reflowed", () => {
    const answer = (findings: unknown[]): StageResult => ({ outcome: "pass", detail: { answer: { summary: "s", findings } } });
    it("is not the review's to ask back: its findings are dropped, the others stand (DISC-53: 'revert this formatting edit' sent Build to undo what lint requires)", async () => {
      const locked = "apps/lambdas/evaluation/src/ui.contract.test.ts";
      const { run, context } = setup({
        pack: answer([finding({ path: locked, severity: "should_fix", title: "Forbidden locked UI-contract test was changed", confidence: 1 }), finding({ path: "src/instances.ts", severity: "should_fix", title: "real", confidence: 1 })]),
        reformatted: [locked],
      });
      const result = await run(context);
      expect((result.findings ?? []).map((f) => f.path)).toEqual(["src/instances.ts"]);
    });
  });

  describe("the compliance review", () => {
    const high = { path: "a.ts", line: 3, severity: "security", title: "Email in the log", body: "b", confidence: 0.9, regime: "gdpr", clause: "GDPR Art. 5(1)(c)", control: null };
    const compliance = (regimes: string[], run: StageResult | Error) => ({
      regimes: async () => regimes as never,
      wiki: { readPages: async () => [], writePages: async () => ({ sha: "x" }) },
      slugOf: async () => "o/a",
      run: vi.fn(async () => {
        if (run instanceof Error) throw run;
        return run;
      }),
    });
    const answered: StageResult = { outcome: "pass", detail: { answer: { summary: "One.", findings: [high], regimesRun: ["gdpr"] } } };

    it("fails the review on a high finding when a regime is declared, with the clause in its title, before any check runs", async () => {
      const deps = compliance(["gdpr"], answered);
      const { run, context, exec } = setup({ compliance: deps });
      const result = await run(context);
      expect(deps.run).toHaveBeenCalledTimes(1);
      expect(result.outcome).toBe("fail");
      expect(exec).not.toHaveBeenCalled();
      expect(result.findings).toEqual([expect.objectContaining({ severity: "security", title: "Email in the log [GDPR Art. 5(1)(c)]" })]);
    });

    it("adds the compliance sub-run's usage to the review's", async () => {
      const deps = compliance(["gdpr"], { ...answered, usage: { turns: 3, costUsd: 1, tokens: { input: 200, output: 20 } } });
      const { run, context } = setup({ compliance: deps, pack: { outcome: "pass", usage: { turns: 2, costUsd: 0.5, tokens: { input: 100, output: 10 } }, detail: { answer: { verdict: "pass", summary: "fine", findings: [] } } } });
      expect((await run(context)).usage).toMatchObject({ turns: 5, costUsd: 1.5, tokens: { input: 300, output: 30 } });
    });

    it("does not run when no regime is declared, and a failed run never blocks", async () => {
      const none = compliance([], answered);
      const first = setup({ compliance: none });
      expect((await first.run(first.context)).outcome).toBe("pass");
      expect(none.run).not.toHaveBeenCalled();
      const broken = compliance(["gdpr"], new Error("container died"));
      const second = setup({ compliance: broken });
      const result = await second.run(second.context);
      expect(result.outcome).toBe("pass");
      expect(broken.run).toHaveBeenCalledTimes(1);
    });
  });

  describe("the docs-drift note", () => {
    const stale = { doc: "docs/configuration.md", section: "Variables", why: "The change renamed MACHINE_PORT.", suggestion: "Rename the row." };
    const docsDrift = (run: StageResult | Error, docs = ["docs/configuration.md"]) => ({
      slugOf: async () => "o/a",
      docFiles: async () => docs,
      run: vi.fn(async () => {
        if (run instanceof Error) throw run;
        return run;
      }),
    });
    const answered: StageResult = { outcome: "pass", detail: { answer: { stale: [stale] } } };

    it("adds the docs-drift sub-run's usage to the review's", async () => {
      const deps = docsDrift({ ...answered, usage: { turns: 3, costUsd: 1, tokens: { input: 200, output: 20 } } });
      const { run, context } = setup({ docsDrift: deps, changed: ["src/config.ts"], pack: { outcome: "pass", usage: { turns: 2, costUsd: 0.5, tokens: { input: 100, output: 10 } }, detail: { answer: { verdict: "pass", summary: "fine", findings: [] } } } });
      expect((await run(context)).usage).toMatchObject({ turns: 5, costUsd: 1.5, tokens: { input: 300, output: 30 } });
    });

    it("adds one nit per stale section, titled for it, and the verdict stays a pass", async () => {
      const deps = docsDrift(answered);
      const { run, context } = setup({ docsDrift: deps, changed: ["src/config.ts"] });
      const result = await run(context);
      expect(deps.run).toHaveBeenCalledTimes(1);
      expect(result.outcome).toBe("pass");
      expect(result.findings).toEqual([expect.objectContaining({ severity: "nit", path: "docs/configuration.md", title: "Docs drift: docs/configuration.md Variables" })]);
    });

    it("keeps a failing review failing and a passing one passing: its notes are never what decides", async () => {
      const blocker = setup({ pack: { outcome: "pass", detail: { answer: { verdict: "fail", summary: "broken", findings: [finding()] } } }, docsDrift: docsDrift(answered), changed: ["src/config.ts"] });
      const failed = await blocker.run(blocker.context);
      expect(failed.outcome).toBe("fail");
      expect(failed.findings).toEqual(expect.arrayContaining([expect.objectContaining({ title: "off by one", severity: "bug" }), expect.objectContaining({ severity: "nit" })]));
      const clean = setup({ docsDrift: docsDrift(answered), changed: ["src/config.ts"] });
      expect((await clean.run(clean.context)).outcome).toBe("pass");
    });

    it("does not run when the repo has no docs, or when the change touches only docs", async () => {
      const noDocs = docsDrift(answered, []);
      const first = setup({ docsDrift: noDocs, changed: ["src/config.ts"] });
      expect((await first.run(first.context)).findings ?? []).toEqual([]);
      expect(noDocs.run).not.toHaveBeenCalled();
      const onlyDocs = docsDrift(answered);
      const second = setup({ docsDrift: onlyDocs, changed: ["docs/configuration.md", "README.md"] });
      expect((await second.run(second.context)).findings ?? []).toEqual([]);
      expect(onlyDocs.run).not.toHaveBeenCalled();
    });

    it("never blocks when the pack fails, throws or answers badly", async () => {
      for (const outcome of [new Error("container died"), { outcome: "fail" } as StageResult, { outcome: "pass", detail: { answer: { stale: "no" } } } as StageResult]) {
        const deps = docsDrift(outcome);
        const { run, context } = setup({ docsDrift: deps, changed: ["src/config.ts"] });
        const result = await run(context);
        expect(deps.run).toHaveBeenCalledTimes(1);
        expect(result.outcome).toBe("pass");
        expect(result.findings ?? []).toEqual([]);
      }
    });
  });

  it("reviews first: a blocker in the review ends the stage before any check runs", async () => {
    const { run, context, runPack, exec } = setup({ pack: { outcome: "pass", detail: { answer: { verdict: "fail", summary: "broken", findings: [finding()] } } } });
    const result = await run(context);
    expect(runPack).toHaveBeenCalledTimes(1);
    expect(exec).not.toHaveBeenCalled();
    expect(result.outcome).toBe("fail");
    expect((result.detail as { step: string }).step).toBe("review");
    expect(result.findings).toEqual([expect.objectContaining({ title: "off by one" })]);
  });

  it("a red check after a clean review fails with its output as a finding of category tests", async () => {
    const { run, context, runPack } = setup({ checks: { "pnpm run test": { code: 1, stdout: "boom", stderr: "" } } });
    const result = await run(context);
    expect(runPack).toHaveBeenCalledTimes(1);
    expect(result.outcome).toBe("fail");
    expect(result.findings).toEqual([expect.objectContaining({ category: "tests", body: "boom" })]);
  });

  it("fails on a red check with its tail as a test finding, after the review", async () => {
    const tail = Array.from({ length: 100 }, (_, i) => `line ${i}`).join("\n");
    const { run, context, runPack, stateDir } = setup({
      checks: { "pnpm run test": { code: 1, stdout: tail, stderr: "" } },
    });
    const result = await run(context);
    expect(result.outcome).toBe("fail");
    expect(runPack).toHaveBeenCalledTimes(1);
    const detail = result.detail as { step: string; failed: Array<{ name: string; tail: string; cmd: string }> };
    expect(detail.step).toBe("checks");
    expect(detail.failed).toHaveLength(1);
    expect(detail.failed[0]).toMatchObject({ name: "test", cmd: "pnpm run test" });
    expect(detail.failed[0]!.tail.split("\n")).toHaveLength(60);
    expect(detail.failed[0]!.tail).toContain("line 99");
    expect(result.findings).toEqual([
      expect.objectContaining({ path: "", line: 0, severity: "test", title: "test failed", confidence: 1, body: detail.failed[0]!.tail }),
    ]);
    expect((result.detail as { findings: unknown[] }).findings).toEqual(result.findings);
    expect(readFileSync(join(stateDir, "runs", "run-1", "checks.log"), "utf8")).toContain("line 99");
  });

  it("runs a check whose task a signal killed once more with twice the memory, and keeps the second answer (DISCOVER-301: check-types exited 129)", async () => {
    const { run, context, exec } = setup({});
    let tries = 0;
    exec.mockImplementation(async (command: string, args: string[]) => {
      if ([command, ...args].join(" ") === "pnpm run test" && ++tries === 1) {
        return { code: 1, stdout: "@x/app#check-types:  ERROR  command (/work/app) yarn run check-types exited (129)\n", stderr: "" };
      }
      return { code: 0, stdout: "ok\n", stderr: "" };
    });
    const result = await run(context);
    const tests = exec.mock.calls.filter(([c, a]) => [c, ...a].join(" ") === "pnpm run test");
    expect(tests).toHaveLength(2);
    expect((tests[1]![2] as { share?: { memory: number } }).share?.memory).toBe(MEMORY_RETRY_FACTOR);
    expect((result.detail as { failed?: unknown[] }).failed ?? []).toHaveLength(0);
  });

  it("escalates, never retrying, when the test command itself is missing from the runner image", async () => {
    // Exit 127 is the shell's "command not found": no implementing attempt can fix the image.
    const { run, context, runPack } = setup({
      checks: { "pnpm run test": { code: 127, stdout: "", stderr: "sh: pnpm: not found\n" } },
    });
    const result = await run(context);
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ reason: expect.stringMatching(/pnpm run test.*runner image/) });
    expect(runPack).toHaveBeenCalledTimes(1);
  });

  it("runs every check as you: the identity git resolves for the repo rides into the check container", async () => {
    const { run, context, exec } = setup({});
    await run(context);
    const env = exec.mock.calls[0]![2]!.env!;
    expect(env).toMatchObject({ GIT_AUTHOR_NAME: "Ada L", GIT_AUTHOR_EMAIL: "ada@x.dev", GIT_COMMITTER_NAME: "Ada L", GIT_COMMITTER_EMAIL: "ada@x.dev" });
  });

  it("gives every check the commit the card's change starts from as LUNA_BASE_SHA, and no check gets it when that commit is unknown", async () => {
    const known = setup({ base: "b".repeat(40) });
    await known.run(known.context);
    expect(known.exec).toHaveBeenCalledTimes(2);
    for (const [, , options] of known.exec.mock.calls) expect(options?.env).toMatchObject({ LUNA_BASE_SHA: "b".repeat(40), HARDNESS_STAGE: "verifying" });
    const unknown = setup({ base: null });
    await unknown.run(unknown.context);
    expect(unknown.exec).toHaveBeenCalledTimes(2);
    for (const [, , options] of unknown.exec.mock.calls) expect(options?.env).not.toHaveProperty("LUNA_BASE_SHA");
  });

  it("escalates before running anything when the repo has no git identity: a suite that commits would fail as nobody", async () => {
    const { run, context, exec, runPack } = setup({ identity: null });
    const result = await run(context);
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ escalation: "env_broken", envBroken: true, step: "checks", reason: expect.stringMatching(/user\.name.*user\.email/) });
    expect(exec).not.toHaveBeenCalled();
    expect(runPack).not.toHaveBeenCalled();
  });

  it("runs the repo's own checks from luna.yaml, each through sh in its cwd, instead of detecting them", async () => {
    const { run, context, calls, runPack } = setup({
      lunaChecks: [
        { name: "board tests", run: "cargo test", cwd: "board" },
        { name: "lint", run: "pnpm lint" },
      ],
    });
    const result = await run(context);
    expect(calls).toEqual([
      ["sh", "-c", "cd 'board' && cargo test"],
      ["sh", "-c", "pnpm lint"],
    ]);
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ checks: [{ name: "board tests", cmd: "cargo test (in board)", ok: true }, { name: "lint", ok: true }] });
    expect(runPack).toHaveBeenCalledOnce();
  });

  it("says how long each check took: a `ms` on its report, in the event that reports the checks", async () => {
    const { run, context } = setup({ lunaChecks: [{ name: "board tests", run: "cargo test" }, { name: "lint", run: "pnpm lint" }] });
    const result = await run(context);
    expect(result.detail).toMatchObject({ checks: [{ name: "board tests", ms: expect.any(Number) }, { name: "lint", ms: expect.any(Number) }] });
  });

  it("runs only the checks whose paths the branch touches, and says which were skipped", async () => {
    const { run, context, calls } = setup({
      lunaChecks: [
        { name: "board tests", run: "cargo test", cwd: "board", paths: ["board/**"] },
        { name: "machine tests", run: "pnpm test", cwd: "machine", paths: ["machine/**"] },
      ],
      changed: ["board/src/ui.rs"],
    });
    const result = await run(context);
    expect(calls).toEqual([["sh", "-c", "cd 'board' && cargo test"]]);
    expect(result.detail).toMatchObject({ checks: [{ name: "board tests", ok: true }, { name: "machine tests", skipped: "no change under machine/**" }] });
  });

  describe("the regression sweep", () => {
    const withGraph = (changed: string[] | null) => {
      const graphDir = mkdtempSync(join(tmpdir(), "verify-graph-"));
      mkdirSync(join(graphDir, "graphify-out"));
      writeFileSync(
        join(graphDir, "graphify-out", "graph.json"),
        JSON.stringify({ nodes: [{ id: "A", source_file: "board/src/a.rs" }, { id: "M", source_file: "machine/src/m.ts" }], links: [{ source: "M", target: "A" }] }),
      );
      const stateDir = mkdtempSync(join(tmpdir(), "verify-"));
      const calls: string[][] = [];
      const runPack = vi.fn(async (_context: StageContext, _extra?: { blastRadius?: string[] }) => ({ outcome: "pass" as const, detail: { answer: { verdict: "pass", summary: "fine", findings: [] } } }));
      const run = verifyRunner({ git: gitPort, fs: fsPort,
        exec: async (command, args) => (calls.push([command, ...args]), { code: 0, stdout: "", stderr: "" }),
        runPack,
        stateDir,
        gitIdentity: async () => ({ name: "A", email: "a@x.dev" }),
        policy: async () => ({
          checks: [
            { name: "board tests", run: "cargo test", cwd: "board", paths: ["board/**"] },
            { name: "machine tests", run: "pnpm test", cwd: "machine", paths: ["machine/**"] },
          ],
          services: {},
        }),
        changedPaths: async () => changed,
        graph: { currentDir: (repo) => (repo === "/repo" ? graphDir : null) },
      });
      return { run, calls, runPack };
    };
    const context = { task: { id: "t1", worktreePath: "/wt", repoPath: "/repo" }, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal } as unknown as StageContext;

    it("widens the check selection with the files that depend on the change, hands them to the reviewer and records them", async () => {
      const { run, calls, runPack } = withGraph(["board/src/a.rs"]);
      const result = await run(context);
      expect(calls.map((c) => c[2])).toEqual(["cd 'board' && cargo test", "cd 'machine' && pnpm test"]);
      expect(runPack).toHaveBeenCalledWith(context, { blastRadius: ["machine/src/m.ts"] });
      expect(result.detail).toMatchObject({ blastRadius: ["machine/src/m.ts"] });
    });

    it("changes nothing when the repo has no graph", async () => {
      const { run, calls, runPack } = withGraph(["board/src/a.rs"]);
      const bare = verifyRunner({ git: gitPort, fs: fsPort, exec: async (c, a) => (calls.push([c, ...a]), { code: 0, stdout: "", stderr: "" }), runPack, stateDir: mkdtempSync(join(tmpdir(), "verify-")), gitIdentity: async () => ({ name: "A", email: "a@x" }), policy: async () => ({ checks: null, services: {} }), detect: async () => ({ manager: "pnpm", test: ["t"] }) as never, changedPaths: async () => ["board/src/a.rs"], graph: { currentDir: () => null } });
      const result = await bare(context);
      expect(result.detail).not.toHaveProperty("blastRadius");
      // No luna.yaml checks: the verifier is told the check the machine detected (FV-008).
      expect(runPack).toHaveBeenLastCalledWith(context, { detectedChecks: [{ name: "test", run: "t" }] });
    });
  });

  describe("coverage of the change's added lines", () => {
    const diff = ["diff --git a/src/a.ts b/src/a.ts", "--- a/src/a.ts", "+++ b/src/a.ts", "@@ -9,1 +10,5 @@", " ctx", "+a", "+b", "+c", "+d", ""].join("\n");
    const worktree = () => {
      const dir = mkdtempSync(join(tmpdir(), "verify-wt-"));
      mkdirSync(join(dir, "coverage"), { recursive: true });
      writeFileSync(join(dir, "coverage", "lcov.info"), ["SF:/work/src/a.ts", "DA:11,1", "DA:12,0", "DA:13,2", "DA:14,1", "end_of_record", ""].join("\n"));
      return dir;
    };
    const lunaChecks = [{ name: "tests", run: "pnpm test", coverage: "coverage/lcov.info" }];

    it("reads the report after a passing check, records it, adds a test finding per file with uncovered lines and leaves the verifier to read the change first", async () => {
      const { run, context, runPack } = setup({ worktree: worktree(), lunaChecks, diffSince: async () => diff });
      const result = await run(context);
      const summary = { files: [{ path: "src/a.ts", added: 4, covered: 3, uncovered: [12] }], total: { added: 4, covered: 3 }, report: "coverage/lcov.info" };
      expect(result.outcome).toBe("pass");
      expect(result.detail).toMatchObject({ coverage: summary });
      // 3 of 4 added lines are covered: above the default bar (1 - 0.5), so the numbers ride on the report and no finding is raised.
      expect(result.findings).toEqual([]);
      expect(runPack).toHaveBeenCalledWith(context, {}); // the review runs before the suite, so it is not given the coverage
    });

    it("raises one should_fix finding of category tests naming the files when patch coverage is under 1 - verify.coverage_drop_max", async () => {
      const { run, context } = setup({ worktree: worktree(), lunaChecks, diffSince: async () => diff, verify: { coverage_drop_max: 0.1 } });
      const result = await run(context);
      expect(result.outcome).toBe("pass");
      expect(result.findings).toEqual([expect.objectContaining({ severity: "should_fix", category: "tests", path: "src/a.ts", body: expect.stringContaining("uncovered: src/a.ts (12)") })]);
    });

    it("notes a report that is missing and still passes", async () => {
      const { run, context } = setup({ worktree: mkdtempSync(join(tmpdir(), "verify-wt-")), lunaChecks, diffSince: async () => diff });
      const result = await run(context);
      expect(result.outcome).toBe("pass");
      expect((result.detail as { checks: unknown[] }).checks).toContainEqual({ name: "tests", note: "coverage report coverage/lcov.info not found" });
      expect(result.detail).not.toHaveProperty("coverage");
    });

    it("treats a report path that is a directory as not found", async () => {
      const wt = worktree();
      mkdirSync(join(wt, "coverage", "dir.info"), { recursive: true });
      const { run, context } = setup({ worktree: wt, lunaChecks: [{ name: "tests", run: "pnpm test", coverage: "coverage/dir.info" }], diffSince: async () => diff });
      const result = await run(context);
      expect(result.outcome).toBe("pass");
      expect(result.detail).not.toHaveProperty("coverage");
      expect(JSON.stringify(result.detail?.checks)).toContain("coverage report coverage/dir.info not found");
    });

    it("does not read a report path that climbs out of the worktree", async () => {
      const { run, context } = setup({ worktree: worktree(), lunaChecks: [{ name: "tests", run: "pnpm test", coverage: "../../etc/passwd" }], diffSince: async () => diff });
      const result = await run(context);
      expect(result.outcome).toBe("pass");
      expect(result.detail).not.toHaveProperty("coverage");
    });

    it("reads no report when the check failed", async () => {
      const { run, context, runPack } = setup({ worktree: worktree(), lunaChecks, diffSince: async () => diff, checks: { "sh -c pnpm test": { code: 1, stdout: "x", stderr: "" } } });
      const result = await run(context);
      expect(runPack).toHaveBeenCalledTimes(1);
      expect(result.detail).not.toHaveProperty("coverage");
    });
  });

  describe("finding_classify after the review", () => {
    const worktree = () => {
      const dir = mkdtempSync(join(tmpdir(), "verify-wt-"));
      mkdirSync(join(dir, "src"), { recursive: true });
      writeFileSync(join(dir, "src", "a.ts"), Array.from({ length: 30 }, (_, i) => `line ${i + 1}`).join("\n"));
      writeFileSync(join(dir, "..", `${dir.split("/").pop()}-secret.txt`), "outside");
      return dir;
    };
    const review = (findings: unknown[]): StageResult => ({ outcome: "pass", detail: { answer: { verdict: "pass", summary: "fine", findings } } });
    const choose = (choice: string) => ({ severity: { choice, confidence: 0.9 } });

    it("classifies each finding with an excerpt, records the rows and the calibration, and leaves the outcome alone", async () => {
      const findings = [finding({ path: "src/a.ts", line: 10, severity: "bug", title: "first", confidence: 0.9 }), finding({ path: "src/a.ts", line: 20, severity: "nit", title: "second", confidence: 0.6 })];
      const decide = vi.fn<Decide>(async (_pack, check) => choose(check.finding?.title === "first" ? "blocker" : "should_fix"));
      const base = setup({ worktree: worktree(), pack: review(findings) });
      const { run, context } = setup({ worktree: worktree(), pack: review(findings), decide });
      const result = await run(context);
      expect(result.outcome).toBe((await base.run(base.context)).outcome);
      expect(decide).toHaveBeenCalledTimes(2);
      const first = decide.mock.calls.find(([, c]) => c.finding?.title === "first")!;
      expect(first[0]).toBe("finding_classify");
      expect(first[1].kind).toBe("finding");
      expect(first[1].excerpt).toContain("line 10");
      expect(first[1].excerpt).toContain("line 2\n");
      expect(first[1].excerpt).not.toContain("line 19");
      const detail = result.detail as { classified: Array<Record<string, unknown>>; calibration: unknown };
      expect(detail.classified).toEqual([
        { id: findingId(findings[0] as never), title: "first", path: "src/a.ts", line: 10, severity: "bug", classified: "blocker", confidence: 0.9, verdict: "proceed" },
        { id: findingId(findings[1] as never), title: "second", path: "src/a.ts", line: 20, severity: "nit", classified: "should_fix", confidence: 0.9, verdict: "proceed" },
      ]);
      expect(detail.calibration).toEqual({ agree: 1, disagree: 1, skipped: 0 });
    });

    it("classifies every merged finding, twenty at most, the most severe first, each row by its id", async () => {
      const findings = Array.from({ length: 22 }, (_, i) => finding({ path: "src/a.ts", line: i * 10 + 1, title: `f${i}`, severity: i === 21 ? "blocker" : "nit", confidence: 0.5 }));
      const decide = vi.fn<Decide>(async () => choose("nit"));
      const { run, context } = setup({ worktree: worktree(), pack: review(findings), decide });
      const result = await run(context);
      expect(decide).toHaveBeenCalledTimes(20);
      const rows = (result.detail as { classified: Array<{ title: string; id: string }> }).classified;
      expect(rows[0]).toMatchObject({ title: "f21", id: findingId(findings[21] as never) });
      expect(rows.map((c) => c.title)).not.toContain("f20");
    });

    it("keeps the excerpt inside the worktree: a path that climbs out gets none", async () => {
      const wt = worktree();
      const decide = vi.fn<Decide>(async () => choose("nit"));
      const { run, context } = setup({ worktree: wt, pack: review([finding({ path: `../${wt.split("/").pop()}-secret.txt`, line: 1 })]), decide });
      await run(context);
      expect(decide.mock.calls[0]![1].excerpt ?? "").toBe("");
    });

    it("reads no excerpt from a directory or from a file over the size cap: only regular files of a sane size", async () => {
      const wt = worktree();
      writeFileSync(join(wt, "src", "big.ts"), "x".repeat(1_100_000));
      const decide = vi.fn<Decide>(async () => choose("nit"));
      const { run, context } = setup({ worktree: wt, pack: review([finding({ path: "src", line: 1, title: "dir" }), finding({ path: "src/big.ts", line: 1, title: "big" })]), decide });
      await run(context);
      for (const [, check] of decide.mock.calls) expect(check.excerpt ?? "").toBe("");
    });

    it("records nothing without a decide, and a skipped decision counts as skipped", async () => {
      const findings = [finding({ path: "src/a.ts", line: 3, severity: "nit" })];
      const none = setup({ worktree: worktree(), pack: review(findings), decide: null });
      expect((await none.run(none.context)).detail).not.toHaveProperty("classified");
      const failing = setup({ worktree: worktree(), pack: review(findings), decide: async () => { throw new Error("no jev"); } });
      const detail = (await failing.run(failing.context)).detail as { classified: Array<{ classified: unknown; verdict: string }>; calibration: unknown };
      expect(detail.classified[0]).toMatchObject({ classified: null, confidence: null, verdict: "skipped" });
      expect(detail.calibration).toEqual({ agree: 0, disagree: 0, skipped: 1 });
    });

    it("never changes the verdict, whatever the classification says", async () => {
      const findings = [finding({ path: "src/a.ts", line: 3, severity: "bug", confidence: 0.95 })];
      const failing: StageResult = { outcome: "pass", detail: { answer: { verdict: "fail", summary: "bad", findings } } };
      const a = setup({ worktree: worktree(), pack: failing, decide: async () => choose("nit") });
      const b = setup({ worktree: worktree(), pack: failing });
      expect((await a.run(a.context)).outcome).toBe("fail");
      expect((await b.run(b.context)).outcome).toBe("fail");
    });
  });

  describe("the mutation hook", () => {
    const lunaChecks = [{ name: "tests", run: "pnpm test" }];
    const mutation = (command: string | null) => ({ mutation: { command, min_score: 0.6 } });

    it("runs the repository's command in the sandbox after the checks and makes a should_fix finding of a score under the minimum", async () => {
      const { run, context, calls } = setup({ lunaChecks, verify: mutation("pnpm stryker run"), checks: { "sh -c pnpm stryker run": { code: 0, stdout: "killed 3\nmutation score: 0.4\n", stderr: "" } } });
      const result = await run(context);
      expect(calls.map((c) => c.join(" "))).toEqual(["sh -c pnpm test", "sh -c pnpm stryker run"]);
      expect(result.outcome).toBe("pass");
      expect(result.findings).toEqual([expect.objectContaining({ severity: "should_fix", category: "tests", title: "mutation score 40% is below the 60% the repository asks for" })]);
      expect(result.detail).toMatchObject({ mutation: { score: 0.4 } });
    });

    it("runs the mutation command with the base commit too, as every check", async () => {
      const { run, context, exec } = setup({ base: "c".repeat(40), lunaChecks, verify: mutation("pnpm stryker run"), checks: { "sh -c pnpm stryker run": { code: 0, stdout: "mutation score: 0.9\n", stderr: "" } } });
      await run(context);
      const mutate = exec.mock.calls.filter(([, args]) => (args as string[]).includes("pnpm stryker run"));
      expect(mutate).toHaveLength(1);
      expect(mutate[0]![2]?.env).toMatchObject({ LUNA_BASE_SHA: "c".repeat(40) });
    });

    it("gives no score for a mutation run that exits non-zero, whatever it printed", async () => {
      const s = setup({ lunaChecks, verify: mutation("m"), checks: { "sh -c m": { code: 2, stdout: "mutation score: 0.1", stderr: "" } } });
      const result = await s.run(s.context);
      expect(result.findings).toEqual([]);
      expect((result.detail as { checks: unknown[] }).checks).toContainEqual({ name: "mutation", note: "the mutation run printed no score" });
    });

    it("raises nothing at or over the minimum, and notes a run that printed no score", async () => {
      const ok = setup({ lunaChecks, verify: mutation("m"), checks: { "sh -c m": { code: 0, stdout: "mutation score: 90%", stderr: "" } } });
      expect((await ok.run(ok.context)).findings).toEqual([]);
      const none = setup({ lunaChecks, verify: mutation("m"), checks: { "sh -c m": { code: 0, stdout: "done", stderr: "" } } });
      const result = await none.run(none.context);
      expect(result.findings).toEqual([]);
      expect((result.detail as { checks: unknown[] }).checks).toContainEqual({ name: "mutation", note: "the mutation run printed no score" });
    });

    it("runs in the card's repository: its image, list and install, like every other check (no call on the machine's bare defaults)", async () => {
      const s = setup({ lunaChecks, verify: mutation("m"), checks: { "sh -c m": { code: 0, stdout: "mutation score: 90%", stderr: "" } } });
      await s.run(s.context);
      const options = s.exec.mock.calls.map((call) => call[2] as { repoPath?: string });
      expect(options.map((o) => o.repoPath)).toEqual(["/repo", "/repo"]);
    });

    it("escalates as env_broken when the install before the mutation run fails, and says what its container was refused", async () => {
      const detail = { escalation: "env_broken", envBroken: true, step: "install", reason: "x", options: [] };
      const rows = [{ host: "evil.example.com", port: 443, via: "connect", reason: "not_listed", count: 1 }];
      const emitted: Array<[string, Record<string, unknown>]> = [];
      const exec = vi.fn(async (_c: string, args: string[]) => {
        if (args.join(" ") === "-c m") throw new InstallFailedError(detail);
        return { code: 0, stdout: "ok", stderr: "", blocked: rows };
      });
      const runner = verifyRunner({ git: gitPort, fs: fsPort,
        exec: exec as never, runPack: null, stateDir: mkdtempSync(join(tmpdir(), "verify-mut-")), detect: async () => ({ test: ["t"] }) as never,
        gitIdentity: async () => ({ name: "a", email: "a@b" }), changedPaths: async () => null,
        policy: async () => ({ checks: lunaChecks, services: {}, verify: mutation("m") }),
      });
      const ctx = { task: { id: "t1", worktreePath: "/wt", repoPath: "/repo" }, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal, emit: async (kind: string, payload: Record<string, unknown>) => void emitted.push([kind, payload]) } as unknown as StageContext;
      expect(await runner(ctx)).toMatchObject({ outcome: "escalated", detail });
      expect(emitted).toContainEqual(["sandbox.egress_blocked", expect.objectContaining({ step: "check", host: "evil.example.com" })]);
    });

    it("runs nothing when the command is unset, and not at all after a red check", async () => {
      const unset = setup({ lunaChecks, verify: mutation(null) });
      await unset.run(unset.context);
      expect(unset.calls).toEqual([["sh", "-c", "pnpm test"]]);
      const red = setup({ lunaChecks, verify: mutation("m"), checks: { "sh -c pnpm test": { code: 1, stdout: "x", stderr: "" } } });
      await red.run(red.context);
      expect(red.calls.map((c) => c.join(" "))).toEqual(["sh -c pnpm test"]);
    });
  });

  it("names a failed luna.yaml check by its own name, with its tail, so the finding reads like the file", async () => {
    const { run, context, runPack } = setup({
      lunaChecks: [{ name: "board tests", run: "cargo test", cwd: "board" }],
      checks: { "sh -c cd 'board' && cargo test": { code: 101, stdout: "test x ... FAILED", stderr: "" } },
    });
    const result = await run(context);
    expect(result.outcome).toBe("fail");
    expect(result.detail).toMatchObject({ summary: "board tests failed", error: expect.stringContaining("cargo test (in board)") });
    expect(result.findings).toEqual([expect.objectContaining({ severity: "test", title: "board tests failed", body: "test x ... FAILED" })]);
    expect(runPack).toHaveBeenCalledTimes(1);
  });

  it("asks for the repo's services beside every check, so a suite that needs a database gets one", async () => {
    const services = { postgres: { image: "postgres:16", exports: { DATABASE_URL: "postgres://app@postgres:5432/app" } } };
    const { run, context, exec } = setup({ services });
    await run(context);
    expect(exec.mock.calls[0]![2]).toMatchObject({ services });
  });

  it("starts the repo's services once for all its checks, and removes them when a check fails too", async () => {
    const services = { postgres: { image: "postgres:16" } };
    const events: string[] = [];
    const opened = vi.fn(async () => ({
      exec: async (command: string, args: string[]) => (events.push(`check ${[command, ...args].join(" ")}`), { code: args.includes("lint") ? 1 : 0, stdout: "", stderr: "" }),
      close: async () => void events.push("close"),
    }));
    const { run, context, exec } = setup({ services, session: opened });
    const result = await run(context);
    expect(opened).toHaveBeenCalledTimes(1);
    expect(exec).not.toHaveBeenCalled();
    expect(events.filter((e) => e.startsWith("check")).length).toBeGreaterThan(1);
    expect(events.filter((e) => e === "close")).toHaveLength(1);
    expect(result.outcome).toBe("fail");
  });

  it("runs the review pack when checks pass and fails on its fail verdict", async () => {
    const f = finding();
    const { run, context, runPack } = setup({
      pack: { outcome: "pass", detail: { answer: { verdict: "fail", summary: "bug", findings: [f] } }, findings: [] },
    });
    const result = await run(context);
    expect(runPack).toHaveBeenCalledOnce();
    expect(result.outcome).toBe("fail");
    expect(result.findings).toEqual([expect.objectContaining({ ...f, id: findingId(f as never) })]);
    expect(result.detail).toMatchObject({ step: "review", verdict: "fail", summary: "bug", findings: [expect.objectContaining({ title: f.title })] });
    expect(result.detail).not.toHaveProperty("checks");
  });

  it("passes when checks and the review pass", async () => {
    const { run, context } = setup({});
    const result = await run(context);
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ step: "review", verdict: "pass", summary: "fine" });
  });

  it("computes the verdict mechanically when the answer has none", async () => {
    const low = finding({ confidence: 0.5 });
    const nit = finding({ severity: "nit", line: 50, title: "naming" });
    const mk = (findings: unknown[]) => ({ outcome: "pass" as const, detail: { answer: { findings } }, findings: [] });
    expect((await setup({ pack: mk([low, nit]) }).run(setup({}).context)).outcome).toBe("pass");
    const s = setup({ pack: mk([finding({ severity: "security" })]) });
    expect((await s.run(s.context)).outcome).toBe("fail");
  });

  it("falls back to the result findings when the answer has none", async () => {
    const f = finding();
    const s = setup({ pack: { outcome: "pass", detail: {}, findings: [f] } });
    const result = await s.run(s.context);
    expect(result.outcome).toBe("fail");
    expect(result.findings).toEqual([expect.objectContaining({ ...f, id: findingId(f as never) })]);
  });

  it("skips the checks with a note when no test command is detected, and still runs the pack", async () => {
    const { run, context, runPack, exec } = setup({ detected: { manager: null } });
    const result = await run(context);
    expect(exec).not.toHaveBeenCalled();
    expect(runPack).toHaveBeenCalledTimes(1);
    expect(result.outcome).toBe("pass");
    expect(String(result.detail?.note)).toContain("no test command");
  });

  it("runs lint when only lint is detected, skips the test check, and runs the pack", async () => {
    const { run, context, runPack, calls } = setup({ detected: { manager: "pnpm", lint: ["pnpm", "run", "lint"] } });
    const result = await run(context);
    expect(calls).toEqual([["pnpm", "run", "lint"]]);
    expect(runPack).toHaveBeenCalledTimes(1);
    expect(result.outcome).toBe("pass");
  });

  it("still fails on a red lint even when there is no test command", async () => {
    const { run, context, runPack } = setup({
      detected: { manager: "pnpm", lint: ["pnpm", "run", "lint"] },
      checks: { "pnpm run lint": { code: 1, stdout: "", stderr: "eslint: 3 errors" } },
    });
    const result = await run(context);
    expect(runPack).toHaveBeenCalledTimes(1);
    expect(result.outcome).toBe("fail");
  });

  it("passes without running anything when the task has no worktree", async () => {
    const { run, context, exec, runPack } = setup({});
    context.task = { id: "t1", worktreePath: null, repoPath: "/repo" } as unknown as TaskRow;
    const result = await run(context);
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ note: "no worktree; implementer was stubbed" });
    expect(exec).not.toHaveBeenCalled();
    expect(runPack).not.toHaveBeenCalled();
  });

  it("sets HARDNESS_STAGE=verifying and a 30 minute budget on every check", async () => {
    const { run, context, exec } = setup({});
    await run(context);
    expect(exec).toHaveBeenCalledTimes(2);
    for (const call of exec.mock.calls) {
      const options = (call as unknown as [string, string[], { env?: NodeJS.ProcessEnv; timeoutMs?: number; signal?: AbortSignal }])[2];
      expect(options.env?.HARDNESS_STAGE).toBe("verifying");
      expect(options.signal).toBeDefined();
      expect(options.timeoutMs).toBeGreaterThan(29 * 60_000);
      expect(options.timeoutMs).toBeLessThanOrEqual(30 * 60_000);
    }
  });

  it("skips the review with a note when agents are off (runPack null)", async () => {
    const s = setup({ noPack: true });
    const result = await s.run(s.context);
    expect(s.exec).toHaveBeenCalledTimes(2);
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ step: "checks", note: "review: skipped (agents off)" });
  });

  it("adds an error line with the failing command and its output to a red check", async () => {
    const { run, context } = setup({ checks: { "pnpm run test": { code: 1, stdout: "boom", stderr: "" } } });
    const result = await run(context);
    expect((result.detail as { error: string }).error).toBe("`pnpm run test` failed:\nboom");
  });

  it("fails on a confident blocker whatever the verifier's own verdict says, and never runs the suite", async () => {
    const s = setup({ pack: { outcome: "pass", detail: { answer: { verdict: "pass", summary: "fine", findings: [finding({ severity: "blocker", confidence: 0.95 })] } } } });
    const result = await s.run(s.context);
    expect(result.outcome).toBe("fail");
    expect(result.detail).toMatchObject({ verdict: "fail", step: "review" });
    expect(s.exec).not.toHaveBeenCalled();
  });

  it("fails on a confident blocker when the pack only asked a question", async () => {
    const s = setup({ pack: { outcome: "needs_input", detail: { answer: { findings: [finding({ severity: "security", confidence: 0.9 })] }, questions: [{ q: "?" }] } } });
    expect((await s.run(s.context)).outcome).toBe("fail");
  });

  it("treats a pack that asks questions as a pass with a note", async () => {
    const s = setup({ pack: { outcome: "needs_input", detail: { questions: [{ q: "?" }] } } });
    const result = await s.run(s.context);
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ verdict: "pass", note: expect.stringContaining("question") });
  });

  it("fails on a failing result even with zero findings", async () => {
    const results = [{ title: "t", criterion: "c", approach: "a", outcome: "fail" }];
    const { run, context } = setup({
      pack: { outcome: "pass", detail: { answer: { verdict: "pass", summary: "fine", findings: [], results } } },
    });
    const { outcome, detail } = await run(context);
    expect(outcome).toBe("fail");
    expect(detail?.results).toEqual(results);
  });

  it("passes with passing results and no findings", async () => {
    const results = [{ title: "t", criterion: "c", approach: "a", outcome: "pass" }];
    const { run, context } = setup({
      pack: { outcome: "pass", detail: { answer: { verdict: "pass", summary: "fine", findings: [], results } } },
    });
    const { outcome, detail } = await run(context);
    expect(outcome).toBe("pass");
    expect(detail?.results).toEqual(results);
  });

  it("lists one verdict per case from the pack's results, and none when the pack gave no results", async () => {
    const results = [
      { title: "shows an error", criterion: "c", approach: "a", outcome: "pass" },
      { title: "locks after three", criterion: "c", approach: "a", outcome: "fail" },
    ];
    const withResults = setup({ pack: { outcome: "pass", detail: { answer: { verdict: "pass", summary: "fine", findings: [], results } } } });
    expect((await withResults.run(withResults.context)).detail?.cases).toEqual([
      { title: "shows an error", ok: true },
      { title: "locks after three", ok: false },
    ]);
    const without = setup({ pack: { outcome: "pass", detail: { answer: { verdict: "pass", summary: "fine", findings: [] } } } });
    expect((await without.run(without.context)).detail).not.toHaveProperty("cases");
  });

  it("reads a result title that opens with the case's id as that case, as the prompt prints `- S1 <title>`", async () => {
    // A real run copied "S1 shows an error": matched by exact title only, the Evidence Pack showed the case "not run" beside a green Verify.
    const cases = [
      { title: "shows an error", criterion: "c", approach: "a" },
      { title: "locks after three", criterion: "c", approach: "a" },
    ];
    const approvals = [{ id: "ap1", kind: "awaiting_approval", decision: "approved", requested: { criteria: ["c"], cases } }] as unknown as StageContext["approvals"];
    const results = [
      { title: "S1 shows an error", criterion: "c", approach: "a", outcome: "pass" },
      { title: "S2: locks after three", criterion: "c", approach: "a", outcome: "fail" },
      { title: "a case nobody approved", criterion: "c", approach: "a", outcome: "pass" },
    ];
    const withIds = setup({ approvals, pack: { outcome: "pass", detail: { answer: { verdict: "pass", summary: "fine", findings: [], results } } } });
    expect((await withIds.run(withIds.context)).detail?.cases).toEqual([
      { title: "shows an error", ok: true },
      { title: "locks after three", ok: false },
      { title: "a case nobody approved", ok: true },
    ]);
  });

  it("passes through an escalated pack unchanged, never computing a verdict over it", async () => {
    const escalated: StageResult = { outcome: "escalated", detail: { reason: "a pre-existing failure", options: [] } };
    const { run, context } = setup({ pack: escalated });
    const { outcome, detail } = await run(context);
    expect(outcome).toBe("escalated");
    expect(detail).toMatchObject({ reason: "a pre-existing failure", step: "review" });
  });

  it("returns the pack's own failure with the checks attached", async () => {
    const s = setup({ pack: { outcome: "fail", detail: { error: "timed out" } } });
    const result = await s.run(s.context);
    expect(result.outcome).toBe("fail");
    expect(result.detail).toMatchObject({ error: "timed out", step: "review" });
  });

  it("fails as aborted when the signal fires", async () => {
    const controller = new AbortController();
    const s = setup({ controller });
    s.exec.mockImplementationOnce(async () => {
      controller.abort();
      return { code: 1, stdout: "", stderr: "" };
    });
    const result = await s.run(s.context);
    expect(result.outcome).toBe("fail");
    expect(result.detail).toMatchObject({ error: "aborted" });
    expect(s.runPack).toHaveBeenCalledTimes(1);
  });
});

describe("verify on a fresh clone", () => {
  const card = { id: "t1", branch: "task/x", worktreePath: "/card", repoPath: "/repo" };
  const build = (outcome: "pass" | "fail" | "escalated", broughtBack: { ok: boolean; reason?: string } = { ok: true }) => {
    const seen = { cwd: [] as (string | undefined)[], packPath: "", removed: [] as string[], kept: [] as string[][], back: [] as string[][], made: [] as string[][], reused: [] as boolean[] };
    const runner = verifyRunner({ git: { ...gitPort, headCommit: async () => "a".repeat(40) }, fs: fsPort,
      exec: async (_c, _a, options) => (seen.cwd.push(options.cwd), { code: 0, stdout: "", stderr: "" }),
      runPack: async (context) => {
        seen.packPath = context.task.worktreePath!;
        return { outcome, detail: outcome === "pass" ? { answer: { verdict: "pass", findings: [], results: [], summary: "ok" } } : { reason: "r" }, workspace: { branch: "task/x", worktreePath: context.task.worktreePath! } } as StageResult;
      },
      stateDir: "/tmp/state",
      detect: async () => ({ test: ["pnpm", "test"] }) as never,
      gitIdentity: async () => ({ name: "a", email: "a@b" }),
      changedPaths: async () => null,
      fresh: {
        make: async (path, branch, runId, options) => (seen.made.push([path, branch, runId]), seen.reused.push(options?.reuse === true), { path: "/card.verify", commit: "a".repeat(40) }),
        bringBack: async (path, freshPath, branch, from) => (seen.back.push([path, freshPath, branch, from]), broughtBack),
        remove: async (path) => void seen.removed.push(path),
        keep: async (path, taskId, runId) => void seen.kept.push([path, taskId, runId]),
      },
    });
    const context = { task: card, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal } as unknown as StageContext;
    return { runner, context, seen };
  };

  it("runs the checks and the review in the fresh clone, never in the card's folder, and names the commit it was made at", async () => {
    const { runner, context, seen } = build("pass");
    const result = await runner(context);
    expect(seen.made).toEqual([["/card", "task/x", "run-1"]]);
    expect(seen.cwd).toEqual(["/card.verify"]);
    expect(seen.packPath).toBe("/card.verify");
    expect(result.detail).toMatchObject({ freshClone: { commit: "a".repeat(40), ms: expect.any(Number) } });
    // The fresh folder is never the task's workspace.
    expect(result.workspace).toBeUndefined();
  });

  describe("what the reviewer committed", () => {
    const TIP = "b".repeat(40);
    const run = async (nameStatus: string | Error, tip = TIP, severity = "should_fix") => {
      const back: string[] = [];
      let checks = 0;
      const runner = verifyRunner({ git: { ...gitPort, headCommit: async () => tip, diffNameStatus: async () => { if (nameStatus instanceof Error) throw nameStatus; return nameStatus; } }, fs: fsPort,
        exec: async () => (checks++, { code: 0, stdout: "", stderr: "" }),
        runPack: async (context) => ({ outcome: "pass", detail: { answer: { verdict: "pass", findings: [finding({ severity })], results: [], summary: "ok" } }, workspace: { branch: "task/x", worktreePath: context.task.worktreePath! } }) as StageResult,
        stateDir: "/tmp/state",
        detect: async () => ({ test: ["pnpm", "test"] }) as never,
        gitIdentity: async () => ({ name: "a", email: "a@b" }),
        changedPaths: async () => null,
        fresh: { make: async () => ({ path: "/card.verify", commit: "a".repeat(40) }), bringBack: async (_c, _f, _b, from) => (back.push(from), { ok: true }), remove: async () => {} },
      });
      const result = await runner({ task: card, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal } as unknown as StageContext);
      return { result, back, checks: () => checks };
    };

    it("is brought back when it is test files only", async () => {
      const { result, back, checks } = await run("A\tsrc/__tests__/new.test.ts");
      expect(back).toEqual(["a".repeat(40)]);
      expect(checks()).toBeGreaterThan(0);
      expect(result.detail?.reviewerSourceChange).toBeUndefined();
    });

    it("ends a passing review as the reviewer's own fault before any check runs: no finding for Build, named files", async () => {
      const { result, back, checks } = await run("M\tsrc/app.ts\nA\tsrc/__tests__/new.test.ts");
      expect(checks()).toBe(0);
      expect(back).toEqual([]);
      expect(result.outcome).toBe("fail");
      expect(result.findings).toEqual([]);
      expect(result.detail).toMatchObject({ runFailed: true, reviewerSourceChange: { files: ["src/app.ts"] } });
      expect(String(result.detail?.error)).toContain("src/app.ts");
    });

    it("ends the same way when the reviewer's change cannot be read", async () => {
      const { result, back, checks } = await run(new Error("no repo"));
      expect(checks()).toBe(0);
      expect(back).toEqual([]);
      expect(result.detail).toMatchObject({ runFailed: true });
    });

    it("keeps the findings of a review that fails with a blocker, brings nothing back, and adds the note", async () => {
      const { result, back } = await run("M\tsrc/app.ts", TIP, "blocker");
      expect(back).toEqual([]);
      expect(result.outcome).toBe("fail");
      expect(result.detail?.runFailed).toBeUndefined();
      const found = result.findings as Array<{ review_note?: boolean; severity: string; body: string }>;
      expect(found.some((f) => f.severity === "blocker" && !f.review_note)).toBe(true);
      expect(found.filter((f) => f.review_note && f.body.includes("src/app.ts"))).toHaveLength(1);
    });

    it("is not read when the reviewer committed nothing", async () => {
      const { back } = await run("M\tsrc/app.ts", "a".repeat(40));
      expect(back).toEqual(["a".repeat(40)]);
    });
  });

  it("asks Verify's own cache for its checks, named for the card and the change's role, only when luna.yaml lists the variables, and never for the review pack", async () => {
    const run = async (cacheEnv: string[] | undefined) => {
      const asked: Array<unknown> = [];
      const packs: unknown[] = [];
      const runner = verifyRunner({ git: { ...gitPort, headCommit: async () => "a".repeat(40) }, fs: fsPort,
        exec: async (_c, _a, options) => (asked.push(options.verifyCache), { code: 0, stdout: "", stderr: "" }),
        runPack: async (context, extra) => {
          packs.push(extra);
          return { outcome: "pass", detail: { answer: { verdict: "pass", findings: [], results: [], summary: "ok" } }, workspace: { branch: "task/x", worktreePath: context.task.worktreePath! } } as StageResult;
        },
        stateDir: "/tmp/state",
        detect: async () => ({ test: ["pnpm", "test"] }) as never,
        gitIdentity: async () => ({ name: "a", email: "a@b" }),
        changedPaths: async () => null,
        policy: async () => ({ checks: null, services: {}, ...(cacheEnv ? { verify: { cache_env: cacheEnv } } : {}) }),
        fresh: { make: async () => ({ path: "/card.verify", commit: "a".repeat(40) }), bringBack: async () => ({ ok: true }), remove: async () => {}, keep: async () => {} },
      });
      const context = { task: card, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal } as unknown as StageContext;
      await runner(context);
      return { asked, packs };
    };
    const named = await run(["TURBO_CACHE_DIR"]);
    expect(named.asked.length).toBeGreaterThan(0);
    for (const cache of named.asked) expect(cache).toEqual({ names: ["TURBO_CACHE_DIR"], card: "/card", role: "change" });
    expect(JSON.stringify(named.packs)).not.toContain("TURBO_CACHE_DIR");
    for (const cache of (await run(undefined)).asked) expect(cache).toBeUndefined();
    for (const cache of (await run([])).asked) expect(cache).toBeUndefined();
  });

  it("reuses the fresh clone when it resumes a running container, never making it again under that container (DISC-53: a reattached review's /work was wiped)", async () => {
    const { runner, context, seen } = build("pass");
    await runner({ ...context, resume: { container: "c-1", inputCommit: null } } as StageContext);
    expect(seen.reused).toEqual([true]);
    const fresh = build("pass");
    await fresh.runner(fresh.context);
    expect(fresh.seen.reused).toEqual([false]);
  });

  it("brings the commits back after a pass, and removes the folder", async () => {
    const { runner, context, seen } = build("pass");
    expect((await runner(context)).outcome).toBe("pass");
    expect(seen.back).toEqual([["/card", "/card.verify", "task/x", "a".repeat(40)]]);
    expect(seen.removed).toEqual(["/card.verify"]);
  });

  it("fails the stage when what Verify left cannot come back as a fast-forward", async () => {
    const { runner, context } = build("pass", { ok: false, reason: "not a fast-forward" });
    const result = await runner(context);
    expect(result.outcome).toBe("fail");
    expect(JSON.stringify(result.detail)).toContain("not a fast-forward");
  });

  it("brings nothing back after a failure, and keeps the folder on an escalation", async () => {
    const failed = build("fail");
    await failed.runner(failed.context);
    expect(failed.seen.back).toEqual([]);
    expect(failed.seen.removed).toEqual(["/card.verify"]);
    const escalated = build("escalated");
    await escalated.runner(escalated.context);
    expect(escalated.seen.back).toEqual([]);
    expect(escalated.seen.removed).toEqual([]);
    // Kept folders are registered, so the keep ends after sandbox.keep_hours.
    expect(escalated.seen.kept).toEqual([["/card.verify", "t1", "run-1"]]);
    expect(failed.seen.kept).toEqual([]);
  });

  describe("the environment comparison", () => {
    const recorded = { hash: "h", image: "sha256:build", commit: "a".repeat(40), lockfiles: { "Cargo.lock": "h2" } };
    const runnerFor = (current: { image: string; lockfiles: Record<string, string> }, built: typeof recorded | null = recorded) => {
      const pack = vi.fn(async () => ({ outcome: "pass", detail: { answer: { verdict: "pass", findings: [], results: [], summary: "ok" } } }) as StageResult);
      const runner = verifyRunner({ git: { ...gitPort, headCommit: async () => "a".repeat(40) }, fs: fsPort,
        exec: async () => ({ code: 0, stdout: "", stderr: "" }),
        runPack: pack,
        stateDir: "/tmp/state",
        detect: async () => ({ test: ["t"] }) as never,
        gitIdentity: async () => ({ name: "a", email: "a@b" }),
        changedPaths: async () => null,
        fresh: { make: async () => ({ path: "/card.verify", commit: recorded.commit }), bringBack: async () => ({ ok: true }), remove: async () => {} },
        buildEnv: async () => built,
        envOf: async (_path, commit) => ({ ...current, commit, hash: "x" }),
      });
      const context = { task: { id: "t1", branch: "task/x", worktreePath: "/card", repoPath: "/repo" }, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal } as unknown as StageContext;
      return { runner, context, pack };
    };

    it("says matched when the image and the lockfiles are the ones Build recorded", async () => {
      const { runner, context } = runnerFor({ image: "sha256:build", lockfiles: { "Cargo.lock": "h2" } });
      const result = await runner(context);
      expect(result.outcome).toBe("pass");
      expect(result.detail).toMatchObject({ envReproduction: "matched" });
    });

    it("does not fail on a rebuilt runner image: it runs the review and the checks in its own image and records the change as a note", async () => {
      const { runner, context, pack } = runnerFor({ image: "sha256:other", lockfiles: { "Cargo.lock": "h2" } });
      const result = await runner(context);
      expect(result.outcome).toBe("pass");
      expect(pack).toHaveBeenCalled();
      expect(result.detail).toMatchObject({ envReproduction: expect.stringContaining("the runner image differs: Build ran on sha256:build, Verify on sha256:other") });
    });

    it("fails with a blocker finding, category env, on a lockfile that differs at the same commit, before the review runs", async () => {
      const { runner, context, pack } = runnerFor({ image: "sha256:other", lockfiles: { "Cargo.lock": "h9" } });
      const result = await runner(context);
      expect(result.outcome).toBe("fail");
      expect(pack).not.toHaveBeenCalled();
      expect(result.findings).toMatchObject([{ severity: "blocker", category: "env", body: expect.stringContaining("Cargo.lock") }]);
    });

    it("fails on a lockfile that differs at the same commit", async () => {
      const { runner, context } = runnerFor({ image: "sha256:build", lockfiles: { "Cargo.lock": "h9" } });
      expect(await runner(context)).toMatchObject({ outcome: "fail", findings: [{ category: "env" }] });
    });

    it("compares, runs the checks and runs the review in one image, chosen once, even when the repository's image moves in between", async () => {
      // A floating base moves: each resolution of the repository's image answers a new one.
      let resolutions = 0;
      const imageOf = vi.fn(async () => `sha256:moving-${++resolutions}`);
      const compared: Array<string | undefined> = [];
      const execImages: Array<string | undefined> = [];
      const pack = vi.fn(async (_context: StageContext, _extra?: { image?: string }) => ({ outcome: "pass", detail: { answer: { verdict: "pass", findings: [], results: [], summary: "ok" } } }) as StageResult);
      const runner = verifyRunner({ git: { ...gitPort, headCommit: async () => "a".repeat(40) }, fs: fsPort,
        exec: async (_c, _a, options) => (execImages.push(options.image), { code: 0, stdout: "", stderr: "" }),
        runPack: pack,
        stateDir: "/tmp/state",
        detect: async () => ({ test: ["t"] }) as never,
        gitIdentity: async () => ({ name: "a", email: "a@b" }),
        changedPaths: async () => null,
        fresh: { make: async () => ({ path: "/card.verify", commit: recorded.commit }), bringBack: async () => ({ ok: true }), remove: async () => {} },
        buildEnv: async () => ({ ...recorded, image: "sha256:moving-1" }),
        imageOf,
        envOf: async (_path, commit, _repo, image) => (compared.push(image), { image: image ?? "", lockfiles: recorded.lockfiles, commit, hash: "x" }),
      });
      const context = { task: { id: "t1", branch: "task/x", worktreePath: "/card", repoPath: "/repo" }, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal } as unknown as StageContext;
      const result = await runner(context);
      expect(result.outcome).toBe("pass");
      expect(imageOf).toHaveBeenCalledTimes(1);
      expect(compared).toEqual(["sha256:moving-1"]);
      expect(execImages.length).toBeGreaterThan(0);
      expect(new Set(execImages)).toEqual(new Set(["sha256:moving-1"]));
      expect(pack.mock.calls[0]![1]).toMatchObject({ image: "sha256:moving-1" });
    });

    it("compares nothing when Build recorded nothing", async () => {
      const { runner, context } = runnerFor({ image: "sha256:other", lockfiles: {} }, null);
      const result = await runner(context);
      expect(result.outcome).toBe("pass");
      expect(result.detail).not.toHaveProperty("envReproduction");
    });
  });
});

describe("with no sandbox to run the repository's checks in", () => {
  it("hands a check no credential of the machine's, whatever runs it", async () => {
    vi.stubEnv("GH_TOKEN", "gh-secret-value");
    try {
      const { run, context, exec } = setup({ noPack: true });
      await run(context);
      expect(exec).toHaveBeenCalled();
      for (const [, , options] of exec.mock.calls) {
        expect(Object.values(options?.env ?? {})).not.toContain("gh-secret-value");
        expect(options?.env).toMatchObject({ HARDNESS_STAGE: "verifying", GIT_AUTHOR_NAME: "Ada L" });
      }
    } finally {
      vi.unstubAllEnvs();
    }
  });

  it("runs nothing on the host and escalates as an environment problem", async () => {
    const pack = vi.fn();
    const runner = verifyRunner({ git: { ...gitPort, headCommit: async () => "a".repeat(40) }, fs: fsPort, exec: null, runPack: pack, stateDir: "/tmp/state", detect: async () => ({ test: ["t"] }) as never, gitIdentity: async () => ({ name: "a", email: "a@b" }), changedPaths: async () => null });
    const context = { task: { id: "t1", branch: "task/x", worktreePath: "/card", repoPath: "/repo" }, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal } as unknown as StageContext;
    const result = await runner(context);
    expect(result).toMatchObject({ outcome: "escalated", detail: { escalation: "env_broken", reason: expect.stringContaining("never run on the host") } });
    expect(pack).not.toHaveBeenCalled();
  });
});

/** A review that finds nothing: Verify reviews first (12a), so a test of what the checks do needs one that lets the suite run. */
const passingReview = vi.fn(async () => ({ outcome: "pass" as const, detail: { answer: { verdict: "pass", summary: "fine", findings: [] } } }));

describe("when the repository's image cannot be built while a check runs", () => {
  it("escalates as an environment problem with the reason, not as an exception", async () => {
    const exec = async () => { throw new RepoImageError("step 3 failed: no such package"); };
    const runner = verifyRunner({ git: { ...gitPort, headCommit: async () => "a".repeat(40) }, fs: fsPort, exec: exec as never, runPack: passingReview, stateDir: "/tmp/state", detect: async () => ({ test: ["t"] }) as never, gitIdentity: async () => ({ name: "a", email: "a@b" }), changedPaths: async () => null });
    const context = { task: { id: "t1", branch: "task/x", worktreePath: "/card", repoPath: "/repo" }, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal } as unknown as StageContext;
    expect(await runner(context)).toMatchObject({ outcome: "escalated", detail: { escalation: "env_broken", envBroken: true, reason: expect.stringContaining("no such package") } });
  });
});

describe("the network a check runs on", () => {
  const base = { runPack: passingReview, stateDir: mkdtempSync(join(tmpdir(), "verify-net-")), detect: async () => ({ test: ["t"] }) as never, gitIdentity: async () => ({ name: "a", email: "a@b" }), changedPaths: async () => null };
  const ctx = (emit?: StageContext["emit"]) => ({ task: { id: "t1", branch: "task/x", worktreePath: "/card", repoPath: "/repo" }, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal, ...(emit ? { emit } : {}) }) as unknown as StageContext;

  it("escalates as env_broken at step network when the daemon cannot make the isolated one", async () => {
    const runner = verifyRunner({ git: { ...gitPort, headCommit: async () => "a".repeat(40) }, fs: fsPort, ...base, exec: (async () => { throw new EgressUnsupportedError("old daemon"); }) as never });
    expect(await runner(ctx())).toMatchObject({ outcome: "escalated", detail: { escalation: "env_broken", envBroken: true, step: "network", reason: expect.stringContaining("Docker Engine 28") } });
  });

  it("emits what a check's container was refused, as a check row", async () => {
    const rows = [{ host: "evil.example.com", port: 443, via: "connect", reason: "not_listed", count: 1 }];
    const emitted: Array<[string, Record<string, unknown>]> = [];
    const runner = verifyRunner({ git: { ...gitPort, headCommit: async () => "a".repeat(40) }, fs: fsPort, ...base, exec: (async () => ({ code: 0, stdout: "ok", stderr: "", blocked: rows })) as never });
    await runner(ctx(async (kind, payload) => void emitted.push([kind, payload])));
    expect(emitted).toContainEqual(["sandbox.egress_blocked", { step: "check", host: "evil.example.com", port: 443, via: "connect", reason: "not_listed", count: 1 }]);
  });
});

describe("when the install before a check fails", () => {
  it("escalates as env_broken at step install with the step's own detail", async () => {
    const detail = { escalation: "env_broken", envBroken: true, step: "install", tool: "npm", lockfile: "package-lock.json", reason: "x", logTail: "boom", options: [] };
    const exec = async () => { throw new InstallFailedError(detail); };
    const runner = verifyRunner({ git: { ...gitPort, headCommit: async () => "a".repeat(40) }, fs: fsPort, exec: exec as never, runPack: passingReview, stateDir: "/tmp/state", detect: async () => ({ test: ["t"] }) as never, gitIdentity: async () => ({ name: "a", email: "a@b" }), changedPaths: async () => null });
    const context = { task: { id: "t1", branch: "task/x", worktreePath: "/card", repoPath: "/repo" }, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal } as unknown as StageContext;
    expect(await runner(context)).toMatchObject({ outcome: "escalated", detail });
  });
});

describe("the counted size of the change", () => {
  const found = (r: StageResult) => ((r.findings ?? []) as Array<{ category?: string; severity: string; title: string }>).filter((f) => f.category === "size");

  it("is one should_fix finding of category size when the change's own diff is over the hard limit, and the stage still passes", async () => {
    const { run, context } = setup({ counted: { added: 2400, removed: 300 } });
    const result = await run(context);
    expect(result.outcome).toBe("pass");
    expect(found(result)).toEqual([expect.objectContaining({ severity: "should_fix", title: "the change is 2700 lines, over the limit of 2500" })]);
    expect(((result.detail as { findings?: unknown[] }).findings ?? []).length).toBeGreaterThan(0);
  });

  it("says nothing at or under the limit, with no count, or when an approved plan gate kept the card whole", async () => {
    for (const opts of [{ counted: { added: 2000, removed: 500 } }, { counted: null }, {}] as const) {
      const { run, context } = setup(opts);
      expect(found(await run(context))).toEqual([]);
    }
    const kept = setup({ counted: { added: 3000, removed: 0 }, approvals: [{ kind: "awaiting_approval", decision: "approved", requested: { outcome: "split" }, response: { keepWhole: true } } as never] });
    expect(found(await kept.run(kept.context))).toEqual([]);
  });

  it("counts the change from the card's start, not from the fork point of the branch the person has checked out", async () => {
    const asked: Array<string | null | undefined> = [];
    const { run, context } = setup({ diffStat: async (_w, _r, start) => (asked.push(start), { added: 1, removed: 0 }) });
    await run({ ...context, firstInputCommit: "a".repeat(40) });
    expect(asked).toEqual(["a".repeat(40)]);
  });

  it("reads the limit from the repository's size section", async () => {
    const { run, context } = setup({ counted: { added: 150, removed: 0 }, size: { target_loc: [50, 80], hard_limit_loc: 100, max_children: 8, max_rounds: 3, depth: 2 } });
    expect(found(await run(context))[0]?.title).toBe("the change is 150 lines, over the limit of 100");
  });
});

describe("a failing check asked again on the base", () => {
  const BASE = "b".repeat(40);
  const RED = " FAIL  src/clone.test.ts > a card's workspace > removes a failed move's repository\nAssertionError: promise resolved \"undefined\" instead of rejecting\n";
  const fail = (stdout: string): ExecResult => ({ code: 1, stdout, stderr: "" });
  const ok: ExecResult = { code: 0, stdout: "ok\n", stderr: "" };

  /** One verifyRunner whose checks run as `head` answers in the card's folder and as `base` answers in the throwaway clone at the base. */
  function rig(opts: { head: (script: string) => ExecResult; base: (script: string) => ExecResult; cloneMs?: number; also?: { sha: string; answer: (script: string) => ExecResult }; checks?: Array<{ name: string; run: string }>; verify?: Record<string, number>; cache?: Map<string, never>; withBaseline?: boolean; checksBudgetMs?: number; slow?: string }) {
    const stateDir = mkdtempSync(join(tmpdir(), "verify-base-"));
    const ran: Array<{ where: "head" | "base" | "also"; script: string; image?: string; services?: unknown; identity?: string; baseSha?: string }> = [];
    const clone = vi.fn(async (_card: string, _branch: string, _run: string, sha: string) => {
      // A clone and its install take time of their own; the clock is moved, not slept.
      if (opts.cloneMs) vi.setSystemTime(Date.now() + opts.cloneMs);
      return { path: opts.also && sha === opts.also.sha ? "/also-clone" : "/base-clone" };
    });
    const remove = vi.fn(async (_path: string) => {});
    const pack = vi.fn(async () => ({ outcome: "pass" as const, detail: { answer: { verdict: "pass", summary: "fine", findings: [] } } }));
    const checks = opts.checks ?? [{ name: "machine tests", run: "pnpm --filter @hardness/machine test" }];
    const runner = verifyRunner({ git: { ...gitPort, headCommit: async () => "a".repeat(40) }, fs: fsPort,
      exec: async (_command, args, options) => {
        const where = options.cwd === "/base-clone" ? "base" : options.cwd === "/also-clone" ? "also" : "head";
        const script = args[args.length - 1]!;
        ran.push({ where, script, image: options.image, services: options.services, identity: options.env?.GIT_AUTHOR_NAME, baseSha: options.env?.LUNA_BASE_SHA });
        // A check that eats the budget: it outlasts it and fails, as a killed run does.
        if (where === "head" && opts.slow && script.includes(opts.slow)) await new Promise((r) => setTimeout(r, (opts.checksBudgetMs ?? 0) + 30));
        return (where === "base" ? opts.base : where === "also" ? opts.also!.answer : opts.head)(script);
      },
      ...(opts.checksBudgetMs !== undefined ? { checksBudgetMs: () => opts.checksBudgetMs! } : {}),
      runPack: pack,
      stateDir,
      gitIdentity: async () => ({ name: "Ada L", email: "ada@x.dev" }),
      policy: async () => ({ checks: checks.map((c) => ({ ...c, minutes: 1 })) as never, services: { db: { image: "postgres" } }, ...(opts.verify ? { verify: opts.verify } : {}) }),
      changedPaths: async () => null,
      imageOf: async () => "sha256:image",
      ...(opts.withBaseline === false ? {} : { baseline: { base: async () => BASE, ...(opts.also ? { also: async () => opts.also!.sha } : {}), clone, remove, cache: (opts.cache ?? new Map()) as never } }),
    });
    const context = { task: { id: "t1", branch: "task/x", worktreePath: "/card", repoPath: "/repo" }, stage: "verifying", attempt: 1, runId: "run-1", approvals: [], signal: new AbortController().signal } as unknown as StageContext;
    return { runner, context, ran, clone, remove, pack, stateDir };
  }

  it("goes on, noting the check as the base's, when the failing test file fails on the base too, and runs only that file there in the same image, services and identity", async () => {
    const { runner, context, ran, clone, remove } = rig({ head: () => fail(RED), base: () => fail(RED) });
    const result = await runner(context);
    expect(result.outcome).not.toBe("escalated");
    expect(result.outcome).not.toBe("fail");
    expect(result.detail).toMatchObject({ redOnBase: [{ name: "machine tests", tests: ["src/clone.test.ts"] }], base: BASE });
    const onBase = ran.filter((r) => r.where === "base");
    expect(onBase).toHaveLength(1);
    expect(onBase[0]).toMatchObject({ script: "pnpm --filter @hardness/machine test 'src/clone.test.ts'", image: "sha256:image", services: { db: { image: "postgres" } }, identity: "Ada L" });
    expect(clone).toHaveBeenCalledWith("/card", "task/x", "run-1-base", BASE);
    expect(remove).toHaveBeenCalledWith("/base-clone");
  });

  it("hands the card's own runs the base commit and the base clone's run none: a whole answer on the base is what the comparison needs", async () => {
    const { runner, context, ran } = rig({ head: () => fail(RED), base: () => fail(RED) });
    await runner(context);
    expect(ran.filter((r) => r.where === "head").map((r) => r.baseSha)).not.toHaveLength(0);
    for (const r of ran.filter((r) => r.where === "head")) expect(r.baseSha).toBe(BASE);
    expect(ran.filter((r) => r.where === "base").map((r) => r.baseSha)).toEqual([undefined]);
  });

  it("fails as before, with the check as a finding, when the base passes: the change did cause it", async () => {
    const { runner, context, remove } = rig({ head: () => fail(RED), base: () => ok });
    const result = await runner(context);
    expect(result.outcome).toBe("fail");
    expect(result.findings).toMatchObject([{ category: "tests", title: "machine tests failed" }]);
    expect(remove).toHaveBeenCalledWith("/base-clone");
  });

  it("fails when the base run does not fail on the file the change failed on (a file the card added is missing there), even though the base run exits non-zero", async () => {
    const { runner, context } = rig({ head: () => fail(RED), base: () => fail("No test files found, exiting with code 1\n") });
    expect((await runner(context)).outcome).toBe("fail");
  });

  it("runs the whole check on the base when no failing test file can be named, and a red there is the base's", async () => {
    const lint = { name: "lint", run: "pnpm run lint" };
    const red = rig({ head: () => fail("error: something is wrong"), base: () => fail("error: something is wrong"), checks: [lint] });
    expect((await red.runner(red.context)).detail).toMatchObject({ redOnBase: [{ name: "lint" }] });
    expect(red.ran.filter((r) => r.where === "base").map((r) => r.script)).toEqual(["pnpm run lint"]);
    const green = rig({ head: () => fail("error: something is wrong"), base: () => ok, checks: [lint] });
    expect((await green.runner(green.context)).outcome).toBe("fail");
  });

  it("keeps a lint check the card's when it fails on a line the base does not, though the base's lint is red too (DISC-53: develop's lint has 24 errors)", async () => {
    const lint = { name: "lint", run: "pnpm run lint" };
    const baseLint = "packages/domain/src/Task/index.ts:8:1 organizeImports\n  × The imports and exports are not sorted.";
    const cardLint = `${baseLint}\napps/lambdas/evaluation/src/app.ts:1:1 format\n  × Formatter would have printed the following content:`;
    const { runner, context } = rig({ head: () => fail(cardLint), base: () => fail(baseLint), checks: [lint] });
    const result = await runner(context);
    expect(result.outcome).toBe("fail");
    expect(result.findings).toMatchObject([{ title: "lint failed" }]);
  });

  it("asks a second commit too when it is given one, and a failing line found on either is not the change's (DISC-53's merge round: lint errors the card's head already had, and develop's own)", async () => {
    const lint = { name: "lint", run: "pnpm run lint" };
    const HEAD = "c".repeat(40);
    const developLint = "packages/domain/src/Task/index.ts:8:1 organizeImports\n  × The imports and exports are not sorted.";
    const cardOwn = "apps/lambdas/evaluation/src/legacyContract.integration.test.ts:1:1 format\n  × Formatter would have printed the following content:";
    const merged = `${developLint}\n${cardOwn}`;
    const { runner, context, ran } = rig({ head: () => fail(merged), base: () => fail(developLint), also: { sha: HEAD, answer: () => fail(cardOwn) }, checks: [lint] });
    const result = await runner(context);
    expect(result.outcome).not.toBe("fail");
    expect(result.detail).toMatchObject({ redOnBase: [{ name: "lint" }] });
    expect(ran.filter((r) => r.where === "also")).toHaveLength(1);
  });

  it("still blames the change for a line neither commit has (the merge itself broke it)", async () => {
    const lint = { name: "lint", run: "pnpm run lint" };
    const developLint = "packages/domain/src/Task/index.ts:8:1 organizeImports\n  × The imports and exports are not sorted.";
    const merged = `${developLint}\ninfra/cdk/lib/discover-stack.ts:40:1 format\n  × Formatter would have printed the following content:`;
    const { runner, context } = rig({ head: () => fail(merged), base: () => fail(developLint), also: { sha: "c".repeat(40), answer: () => fail(developLint) }, checks: [lint] });
    expect((await runner(context)).outcome).toBe("fail");
  });

  it("sends back only the checks the change broke when others fail on the base too, and says which were the base's", async () => {
    const { runner, context } = rig({
      checks: [{ name: "machine tests", run: "pnpm --filter @hardness/machine test" }, { name: "lint", run: "pnpm run lint" }],
      head: (script) => (script.includes("lint") ? fail("lint: 3 problems") : fail(RED)),
      base: (script) => (script.includes("lint") ? ok : fail(RED)),
    });
    const result = await runner(context);
    expect(result.outcome).toBe("fail");
    expect(result.findings).toMatchObject([{ title: "lint failed" }]);
    expect(result.detail).toMatchObject({ failed: [{ name: "lint" }], redOnBase: [{ name: "machine tests", tests: ["src/clone.test.ts"] }] });
  });

  it("escalates, sending nothing to Build, when the only checks left failing are the ones the budget ran out on (DISC-53: client and admin checks were skipped, then counted as failures)", async () => {
    const checks = [{ name: "backend unit tests", run: "pnpm backend" }, { name: "client unit tests", run: "pnpm client" }];
    const { runner, context } = rig({ checks, head: (s) => (s.includes("backend") ? fail("killed") : ok), base: () => ok, checksBudgetMs: 20, slow: "backend", withBaseline: false });
    const result = await runner(context);
    expect(result.outcome).toBe("escalated");
    expect(String(result.detail?.reason)).toMatch(/checks budget.*ran out.*client unit tests/);
    expect(result.findings ?? []).toEqual([]);
  });

  it("stops a check that prints nothing for verify.silence_minutes as hung: an environment stop that says so, never the card's failure", async () => {
    const checks = [{ name: "backend unit tests", run: "pnpm backend" }];
    const { runner, context } = rig({ checks, head: () => ({ code: 1, stdout: "collected 700 items", stderr: "", idle: true }), base: () => ok, withBaseline: false });
    const result = await runner(context);
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ escalation: "env_broken" });
    expect(String(result.detail?.reason)).toMatch(/backend unit tests printed nothing for 10 minutes, so it was stopped as hung/);
    expect(result.findings ?? []).toEqual([]);
  });

  it("stops at the ceiling and asks a person, saying the ceiling fired, when the checks need more than verify.checks_ceiling_minutes", async () => {
    const checks = [{ name: "backend unit tests", run: "pnpm backend" }];
    const { runner, context } = rig({ checks, head: (s) => (s.includes("backend") ? fail("killed") : ok), base: () => ok, slow: "backend", verify: { checks_ceiling_minutes: 0.0003 }, withBaseline: false });
    const result = await runner(context);
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ escalation: "budget" });
    expect(String(result.detail?.reason)).toMatch(/over the 0.0003-minute ceiling before backend unit tests finished/);
  });

  it("remembers how long a passing check took, so the next run's budget learns from it", async () => {
    const { runner, context, stateDir } = rig({ head: () => ok, base: () => ok, withBaseline: false });
    await runner(context);
    const book = await fileCheckDurations(stateDir).read("/repo");
    expect(book["machine tests"]).toHaveLength(1);
  });

  it("sends Build only the real failures when some checks failed and others ran out of budget", async () => {
    const checks = [{ name: "lint", run: "pnpm lint" }, { name: "backend unit tests", run: "pnpm backend" }, { name: "client unit tests", run: "pnpm client" }];
    const { runner, context } = rig({ checks, head: (s) => (s.includes("lint") ? fail("lint: 3 problems") : s.includes("backend") ? fail("killed") : ok), base: () => ok, checksBudgetMs: 20, slow: "backend", withBaseline: false });
    const result = await runner(context);
    expect(result.outcome).toBe("fail");
    expect(result.findings).toMatchObject([{ title: "lint failed" }]);
    expect(result.detail).toMatchObject({ notRun: ["backend unit tests", "client unit tests"] });
  });

  it("does not count the base clone's install against the base check's time, and records each base answer in the checks log (DISC-53: a 15-minute install made develop's red lint read as 'timed out')", async () => {
    const lint = { name: "lint", run: "pnpm run lint" };
    const red = "packages/domain/src/Task/index.ts:8:1 organizeImports\n  × The imports and exports are not sorted.";
    vi.useFakeTimers({ toFake: ["Date"] });
    try {
      const { runner, context, ran, stateDir } = rig({ head: () => fail(red), base: () => fail(red), checks: [lint], cloneMs: 20 * 60_000 });
      const result = await runner(context);
      expect(ran.filter((r) => r.where === "base")).toHaveLength(1);
      expect(result.detail).toMatchObject({ redOnBase: [{ name: "lint" }] });
      const log = readFileSync(join(stateDir, "runs", "run-1", "checks.log"), "utf8");
      expect(log).toMatch(/base bbbbbbbb: lint failed there too.*not the change's/);
    } finally {
      vi.useRealTimers();
    }
  });

  it("runs a failing test file once more on the change before blaming it: one that passes the second time is a flake, noted and not sent to Build (DISC-53: a mock-order flake in a develop test sent a finished card back)", async () => {
    let tries = 0;
    const { runner, context, ran } = rig({
      head: (script) => (script.includes("'src/clone.test.ts'") ? (tries++, { code: 0, stdout: "ok\n", stderr: "" }) : fail(RED)),
      base: () => ok,
    });
    const result = await runner(context);
    expect(result.outcome).not.toBe("fail");
    expect(tries).toBe(1);
    expect(result.detail).toMatchObject({ flaky: [{ name: "machine tests", tests: ["src/clone.test.ts"] }] });
    expect(ran.filter((r) => r.where === "base")).toHaveLength(0);
  });

  it("still blames the change for a failing file that fails again on the second run", async () => {
    const { runner, context } = rig({ head: () => fail(RED), base: () => ok });
    expect((await runner(context)).outcome).toBe("fail");
  });

  it("asks the base once per (base, image, check, files): a second card on the same base reuses the answer", async () => {
    const cache = new Map<string, never>();
    const first = rig({ head: () => fail(RED), base: () => fail(RED), cache });
    await first.runner(first.context);
    const second = rig({ head: () => fail(RED), base: () => fail(RED), cache });
    const result = await second.runner(second.context);
    expect(result.detail).toMatchObject({ redOnBase: [{ name: "machine tests" }] });
    expect(second.ran.filter((r) => r.where === "base")).toHaveLength(0);
    expect(second.clone).not.toHaveBeenCalled();
  });

  it("keeps a red answer for a lint, type or format check for hours: no service can fix it, and the next merge round asks nothing (DISC-53)", async () => {
    const lint = { name: "lint", run: "pnpm run lint" };
    const red = "packages/domain/src/Task/index.ts:8:1 organizeImports\n  × The imports and exports are not sorted.";
    const cache = new Map<string, never>();
    const first = rig({ head: () => fail(red), base: () => fail(red), checks: [lint], cache });
    await first.runner(first.context);
    vi.useFakeTimers({ toFake: ["Date"] });
    try {
      vi.setSystemTime(Date.now() + 40 * 60_000);
      const second = rig({ head: () => fail(red), base: () => fail(red), checks: [lint], cache });
      expect((await second.runner(second.context)).detail).toMatchObject({ redOnBase: [{ name: "lint" }] });
      expect(second.ran.filter((r) => r.where === "base")).toHaveLength(0);
    } finally {
      vi.useRealTimers();
    }
  });

  it("asks again once a red answer is half an hour old: the environment it blamed may have been fixed since", async () => {
    const cache = new Map<string, never>();
    const first = rig({ head: () => fail(RED), base: () => fail(RED), cache });
    await first.runner(first.context);
    vi.useFakeTimers({ toFake: ["Date"] });
    try {
      vi.setSystemTime(Date.now() + 31 * 60_000);
      const second = rig({ head: () => fail(RED), base: () => ok, cache });
      expect((await second.runner(second.context)).outcome).toBe("fail");
      expect(second.ran.filter((r) => r.where === "base")).toHaveLength(1);
    } finally {
      vi.useRealTimers();
    }
  });

  it("does not ask the base when every check passes, and without a baseline a red check fails as it always did", async () => {
    const green = rig({ head: () => ok, base: () => fail(RED) });
    expect((await green.runner(green.context)).outcome).toBe("pass");
    expect(green.clone).not.toHaveBeenCalled();
    const none = rig({ head: () => fail(RED), base: () => fail(RED), withBaseline: false });
    expect((await none.runner(none.context)).outcome).toBe("fail");
  });
});
