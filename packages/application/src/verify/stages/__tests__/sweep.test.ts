import type { CheckSpec } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { SecretsMissingError } from "@application/shared/ports/sandbox.ts";
import { EgressUnsupportedError } from "@application/shared/ports/sandbox.ts";
import { InstallFailedError } from "@application/sandbox/install.ts";
import { MEMORY_RETRY_FACTOR, diedOfMemory, environmentalSignature, runChecks, runSweep, selectSweep, tailOf } from "../sweep.ts";

const check = (name: string, over: Partial<CheckSpec> = {}): CheckSpec => ({ name, run: `run-${name}`, ...over });
const names = (list: CheckSpec[]) => list.map((c) => c.name);

describe("selectSweep", () => {
  const checks = [
    check("unit-web", { paths: ["web/**"] }),
    check("unit-api", { paths: ["api/**"] }),
    check("full-suite", { minutes: 8 }),
    check("slow-suite", { minutes: 45 }),
    check("unmarked-suite"),
    check("lint"),
    check("typecheck"),
    check("format"),
  ];

  it("takes the checks whose paths cover a changed file or a file the graph names for it", () => {
    expect(names(selectSweep(checks, ["web/a.ts"], [], 10))).toEqual(expect.arrayContaining(["unit-web"]));
    expect(names(selectSweep(checks, ["web/a.ts"], [], 10))).not.toContain("unit-api");
    expect(names(selectSweep(checks, ["web/a.ts"], ["api/b.ts"], 10))).toEqual(expect.arrayContaining(["unit-web", "unit-api"]));
  });

  it("adds a whole-suite check only when its minutes hint is within the limit, and lint, typecheck and format always", () => {
    const picked = names(selectSweep(checks, ["web/a.ts"], [], 10));
    expect(picked).toEqual(["unit-web", "full-suite", "lint", "typecheck", "format"]);
    expect(names(selectSweep(checks, ["web/a.ts"], [], 60))).toContain("slow-suite");
  });

  it("ignores the graph's impact when every changed file is documentation", () => {
    // The graph ties a README to every source file that mentions it: that is not a reason to run the suite of those files.
    expect(names(selectSweep(checks, [".github/README.md"], ["web/a.ts", "api/b.ts"], 10))).toEqual(["full-suite", "lint", "typecheck", "format"]);
    expect(names(selectSweep(checks, ["docs/a.md", "docs/guide/b.mdx"], ["web/a.ts"], 10))).not.toContain("unit-web");
  });

  it("still takes a check whose paths cover the documentation itself", () => {
    const docsCheck = [check("docs-lint", { paths: ["docs/**"] }), check("unit-web", { paths: ["web/**"] })];
    expect(names(selectSweep(docsCheck, ["docs/a.md"], ["web/a.ts"], 10))).toEqual(["docs-lint"]);
  });

  it("keeps the impact when a code or test file changes beside the documentation", () => {
    expect(names(selectSweep(checks, ["README.md", "web/a.test.ts"], ["api/b.ts"], 10))).toEqual(expect.arrayContaining(["unit-web", "unit-api"]));
    expect(names(selectSweep(checks, ["README.md", "web/a.ts"], ["api/b.ts"], 10))).toEqual(expect.arrayContaining(["unit-web", "unit-api"]));
  });

  it("keeps every check with paths when the change is unknown", () => {
    expect(names(selectSweep(checks, null, [], 10))).toEqual(expect.arrayContaining(["unit-web", "unit-api"]));
  });
});

const ok = { code: 0, stdout: "fine", stderr: "" };
describe("runChecks", () => {
  it("runs each command, reports its exit and tail, and notes a missing tool (exit 127) separately", async () => {
    const out = await runChecks({
      commands: [{ name: "a", cmd: "a", argv: ["sh", "-c", "a"] }, { name: "b", cmd: "b", argv: ["sh", "-c", "b"] }],
      exec: async (_c, args) => (args[1] === "b" ? { code: 127, stdout: "", stderr: "b: not found" } : ok),
      cwd: "/w",
      env: {},
      stage: "implementing",
      timeoutMs: 60_000,
    });
    expect(out.reports).toEqual([{ name: "a", cmd: "a", ok: true, tail: "fine", ms: expect.any(Number) }, { name: "b", cmd: "b", ok: false, tail: "b: not found", ms: expect.any(Number) }]);
    expect(out.missingTool).toMatchObject({ cmd: "b" });
    expect(out.aborted).toBe(false);
  });

  it("says so, with the exit code, when a check fails having printed nothing (DISC-53: three unit-test checks failed with empty tails, and no one could tell why)", async () => {
    const out = await runChecks({
      commands: [{ name: "killed", cmd: "k", argv: ["k"] }, { name: "silent", cmd: "s", argv: ["s"] }],
      exec: async (c) => (c === "k" ? { code: 137, stdout: "", stderr: "" } : { code: 1, stdout: "", stderr: "" }),
      cwd: "/w",
      env: {},
      stage: "implementing",
      timeoutMs: 60_000,
    });
    expect(out.reports[0]!.tail).toMatch(/printed nothing and exited 137.*killed/);
    expect(out.reports[1]!.tail).toMatch(/printed nothing and exited 1\b/);
  });

  it("hands each check the silence watchdog, and takes a check stopped for silence as timed out, saying it was hung (an environment stop)", async () => {
    const asked: Array<number | undefined> = [];
    const out = await runChecks({
      commands: [{ name: "pytest", cmd: "pytest", argv: ["pytest"] }],
      exec: async (_c, _a, options) => (asked.push(options.idleTimeoutMs), { code: 1, stdout: "collected 700 items", stderr: "", idle: true }),
      cwd: "/w",
      env: {},
      stage: "implementing",
      timeoutMs: 60_000,
      idleTimeoutMs: 600_000,
    });
    expect(asked).toEqual([600_000]);
    expect(out.ended?.pytest).toMatchObject({ timedOut: true });
    expect(out.reports[0]!.tail).toMatch(/stopped: no output for 10 minutes, taken as hung/);
    expect(environmentalSignature(1, "collected 700 items", true)).not.toBeNull();
  });

  it("times each check: its wall time is in the report, in the check's end and in the log", async () => {
    let clock = 1_000;
    const real = Date.now;
    Date.now = () => clock;
    try {
      const out = await runChecks({
        commands: [{ name: "slow", cmd: "slow", argv: ["slow"] }, { name: "quick", cmd: "quick", argv: ["quick"] }],
        exec: async (c) => {
          clock += c === "slow" ? 12_340 : 250;
          return ok;
        },
        cwd: "/w",
        env: {},
        stage: "implementing",
        timeoutMs: 600_000,
      });
      expect(out.reports.map((r) => [r.name, r.ms])).toEqual([["slow", 12_340], ["quick", 250]]);
      expect(out.ended).toMatchObject({ slow: { ms: 12_340 }, quick: { ms: 250 } });
      expect(out.log[0]).toContain("(took 12.3 s)");
      expect(out.log[1]).toContain("(took 0.3 s)");
    } finally {
      Date.now = real;
    }
  });

  it("stops and says aborted when the stage's signal aborts", async () => {
    const controller = new AbortController();
    const out = await runChecks({ commands: [{ name: "a", cmd: "a", argv: ["a"] }], exec: async () => (controller.abort(), ok), cwd: "/w", env: {}, stage: "implementing", timeoutMs: 1000, signal: controller.signal });
    expect(out.aborted).toBe(true);
  });
});

describe("runSweep", () => {
  const base = (over: Record<string, unknown> = {}) => ({
    exec: async () => ok,
    changedPaths: async () => ["web/a.ts"],
    impact: async () => ["api/b.ts"],
    policy: async () => ({ checks: [check("unit-web", { paths: ["web/**"] }), check("lint")] as CheckSpec[] | null, services: {}, wholeSuiteMinutes: 10 }),
    ...over,
  });
  const input = { worktree: "/w", repoPath: "/r", signal: new AbortController().signal, env: {} };

  it("passes when every selected check is green and names what ran", async () => {
    expect(await runSweep(base(), input)).toMatchObject({ status: "passed", ran: ["unit-web", "lint"], failed: [] });
  });

  it("fails with the failing check's name and the tail of its output", async () => {
    const exec = async (_c: string, args: string[]) => (args[1]!.includes("lint") ? { code: 1, stdout: "", stderr: "lint: unexpected var" } : ok);
    expect(await runSweep(base({ exec }), input)).toMatchObject({ status: "failed", failed: [{ name: "lint", tail: "lint: unexpected var" }] });
  });

  it("hands back the full log of what ran, each command with its exit and output, for the stage's record", async () => {
    const exec = async (_c: string, args: string[]) => (args[1]!.includes("lint") ? { code: 1, stdout: "", stderr: "lint: unexpected var" } : ok);
    const out = await runSweep(base({ exec }), input);
    expect(out.log?.join("\n")).toMatch(/\(exit 1\)\nlint: unexpected var/);
  });

  it("reports each check's wall time in the outcome, so a stage's event can carry it", async () => {
    const out = await runSweep(base(), input);
    expect(out.timings).toEqual([{ name: "unit-web", ms: expect.any(Number) }, { name: "lint", ms: expect.any(Number) }]);
  });

  it("gives every check the commit the card's change starts from, as LUNA_BASE_SHA, beside what the caller's env holds", async () => {
    const seen: NodeJS.ProcessEnv[] = [];
    const exec = async (_c: string, _a: string[], options: { env?: NodeJS.ProcessEnv }) => (seen.push(options.env ?? {}), ok);
    await runSweep(base({ exec, base: async (worktree: string, repoPath: string) => (worktree === "/w" && repoPath === "/r" ? "b".repeat(40) : null) }), { ...input, env: { CI: "1" } });
    expect(seen).toHaveLength(2);
    for (const env of seen) expect(env).toMatchObject({ CI: "1", HARDNESS_STAGE: "implementing", LUNA_BASE_SHA: "b".repeat(40) });
  });

  it("leaves LUNA_BASE_SHA out when the base is unknown (it is null, or it could not be computed), so a command can test -n", async () => {
    for (const lookup of [async () => null, async () => Promise.reject(new Error("no repo"))]) {
      const seen: NodeJS.ProcessEnv[] = [];
      const exec = async (_c: string, _a: string[], options: { env?: NodeJS.ProcessEnv }) => (seen.push(options.env ?? {}), ok);
      await runSweep(base({ exec, base: lookup }), input);
      expect(seen).toHaveLength(2);
      for (const env of seen) expect(env).not.toHaveProperty("LUNA_BASE_SHA");
    }
  });

  it("skips, and says so, for a repo with no checks", async () => {
    const out = await runSweep(base({ policy: async () => ({ checks: null, services: {}, wholeSuiteMinutes: 10 }) }), input);
    expect(out).toMatchObject({ status: "skipped", ran: [], note: expect.stringMatching(/no checks/) });
  });

  it("asks the graph about the changed files, and carries on without it", async () => {
    const seen: string[][] = [];
    await runSweep(base({ impact: async (_r: string, files: string[]) => (seen.push(files), []) }), input);
    expect(seen).toEqual([["web/a.ts"]]);
    expect(await runSweep(base({ impact: async () => { throw new Error("no graph"); } }), input)).toMatchObject({ status: "passed" });
  });
});

describe("the one retry after a check died of memory", () => {
  it("knows a memory death: exit 137, or the output that says so", () => {
    expect(diedOfMemory(137, "")).toBe(true);
    expect(diedOfMemory(134, "FATAL ERROR: Reached heap limit Allocation failed - JavaScript heap out of memory")).toBe(true);
    expect(diedOfMemory(1, "expected 1 to be 2")).toBe(false);
    expect(diedOfMemory(0, "heap out of memory")).toBe(false);
  });

  // turbo exits 1 when a task dies; the task's own signal exit is only in its text (DISCOVER-301: check-types killed, a rerun passed 55/55).
  const killedTask = "Failed:    @discover/application#check-types\n@discover/application#check-types:  ERROR  command (/work/packages/application) /usr/local/bin/yarn run check-types exited (129)\n ERROR  run failed: command  exited (129)";
  it("knows a task a runner reports killed by a signal (exit 128 + signal), when no task failed on its own", () => {
    expect(environmentalSignature(1, killedTask, false)).toMatch(/signal/);
    expect(diedOfMemory(1, killedTask)).toBe(true);
    const alsoRed = `${killedTask}\n@discover/web#test:  ERROR  command (/work/web) /usr/local/bin/yarn run test exited (1)`;
    expect(environmentalSignature(1, alsoRed, false)).toBeNull();
    expect(diedOfMemory(1, alsoRed)).toBe(false);
  });

  const base = (exec: (c: string, args: string[], o: { share?: { cpu: number; memory: number } }) => Promise<{ code: number; stdout: string; stderr: string }>, host: (() => { cpus: number; memoryGb: number } | null) | undefined) => ({
    exec: exec as never,
    changedPaths: async () => ["web/a.ts"],
    impact: async () => [],
    policy: async () => ({ checks: [check("unit", { paths: ["web/**"] }), check("lint")] as CheckSpec[], services: {}, wholeSuiteMinutes: 10 }),
    ...(host ? { host } : {}),
  });
  const input = { worktree: "/w", repoPath: "/r", signal: new AbortController().signal, env: {} };

  it("runs it with more memory, only for the check that died of memory, and says so in the outcome", async () => {
    const seen: Array<[string, number | undefined]> = [];
    let tries = 0;
    const exec = async (_c: string, args: string[], o: { share?: { cpu: number; memory: number } }) => {
      const name = args[1]!.includes("unit") ? "unit" : "lint";
      seen.push([name, o.share?.memory]);
      if (name === "unit" && ++tries === 1) return { code: 137, stdout: "", stderr: "" };
      return ok;
    };
    const out = await runSweep(base(exec, () => ({ cpus: 10, memoryGb: 16 })), input);
    expect(out.status).toBe("passed");
    expect(seen).toEqual([["unit", undefined], ["lint", undefined], ["unit", MEMORY_RETRY_FACTOR]]);
    expect(out.memoryRetry).toEqual([{ name: "unit", factor: MEMORY_RETRY_FACTOR }]);
  });

  it("runs it as before, with no more memory, when the host could not be read", async () => {
    const seen: Array<number | undefined> = [];
    let tries = 0;
    const exec = async (_c: string, args: string[], o: { share?: { cpu: number; memory: number } }) => {
      if (args[1]!.includes("unit")) {
        seen.push(o.share?.memory);
        if (++tries === 1) return { code: 137, stdout: "", stderr: "" };
      }
      return ok;
    };
    const out = await runSweep(base(exec, undefined), input);
    expect(seen).toEqual([undefined, undefined]);
    expect(out.memoryRetry).toBeUndefined();
  });
});

describe("runChecks and what a check was refused", () => {
  it("hands the rows a check's container was refused to onBlocked, with the check's name", async () => {
    const rows = [{ host: "evil.example.com", port: 443, via: "connect" as const, reason: "not_listed", count: 2 }];
    const seen: Array<[string, unknown]> = [];
    await runChecks({ commands: [{ name: "unit", cmd: "t", argv: ["t"] }, { name: "lint", cmd: "l", argv: ["l"] }], exec: async (cmd) => ({ code: 0, stdout: "", stderr: "", ...(cmd === "t" ? { blocked: rows } : {}) }), cwd: "/w", env: {}, stage: "implementing", timeoutMs: 10_000, onBlocked: (name, found) => void seen.push([name, found]) });
    expect(seen).toEqual([["unit", rows]]);
  });
});

describe("runChecks and the repository's services", () => {
  const services = { postgres: { image: "postgres:16" } };
  const commands = [{ name: "a", cmd: "a", argv: ["a"] }, { name: "b", cmd: "b", argv: ["b"] }, { name: "c", cmd: "c", argv: ["c"] }];

  it("starts them once for the whole pass and removes them at the end, when the exec can open a session", async () => {
    const events: string[] = [];
    const exec = Object.assign(async () => (events.push("exec outside"), ok), {
      session: async () => (events.push("open"), { exec: async (cmd: string) => (events.push(`exec ${cmd}`), ok), close: async () => void events.push("close") }),
    });
    await runChecks({ commands, exec, cwd: "/w", env: {}, services, stage: "implementing", timeoutMs: 10_000 });
    expect(events).toEqual(["open", "exec a", "exec b", "exec c", "close"]);
  });

  it("removes them when a check throws, and when the exec has no session or the repository has no services, runs as before", async () => {
    const events: string[] = [];
    const exec = Object.assign(async () => ok, { session: async () => ({ exec: async () => { throw new Error("no network"); }, close: async () => void events.push("close") }) });
    await expect(runChecks({ commands, exec, cwd: "/w", env: {}, services, stage: "implementing", timeoutMs: 10_000 })).rejects.toThrow("no network");
    expect(events).toEqual(["close"]);
    const plain = await runChecks({ commands, exec: async () => ok, cwd: "/w", env: {}, services, stage: "implementing", timeoutMs: 10_000 });
    expect(plain.reports).toHaveLength(3);
    let opened = 0;
    const idle = Object.assign(async () => ok, { session: async () => (opened++, { exec: async () => ok, close: async () => {} }) });
    await runChecks({ commands, exec: idle, cwd: "/w", env: {}, stage: "implementing", timeoutMs: 10_000 });
    expect(opened).toBe(0);
  });
});

describe("runChecks and secrets", () => {
  it("passes each check only the names it declares: the one that declares none gets none", async () => {
    const seen: Record<string, unknown> = {};
    await runChecks({ commands: [{ name: "db", cmd: "a", argv: ["a"], secrets: ["DB_URL"] }, { name: "plain", cmd: "b", argv: ["b"], secrets: [] }], exec: async (cmd, _a, options) => ((seen[cmd] = (options as { secrets?: string[] }).secrets), { code: 0, stdout: "", stderr: "" }), cwd: "/w", env: {}, stage: "implementing", timeoutMs: 10_000 });
    expect(seen).toEqual({ a: ["DB_URL"], b: undefined });
  });
});

describe("runSweep when the environment cannot run a check", () => {
  const policy = async () => ({ checks: [{ name: "lint", run: "x", secrets: ["DB_URL"] }], services: {}, wholeSuiteMinutes: 10 });
  const sweep = (error: Error) => runSweep({ exec: async () => { throw error; }, changedPaths: async () => null, impact: async () => [], policy }, { worktree: "/w", repoPath: "/r", env: {} });

  it("returns an escalation with the step and the reason for a failed install, a missing secret and a daemon without the isolated network", async () => {
    const install = { escalation: "env_broken", envBroken: true, step: "install", tool: "npm", reason: "x", logTail: "t", options: [] };
    expect(await sweep(new InstallFailedError(install))).toMatchObject({ status: "failed", escalated: install });
    const secret = await sweep(new SecretsMissingError([{ name: "DB_URL", reason: "there is no such file" }], "/f"));
    expect(secret.escalated).toMatchObject({ escalation: "env_broken", step: "secrets", names: ["DB_URL"] });
    expect((await sweep(new EgressUnsupportedError("old"))).escalated).toMatchObject({ escalation: "env_broken", step: "network" });
  });

  it("still throws what it does not know", async () => {
    await expect(sweep(new Error("disk full"))).rejects.toThrow("disk full");
  });
});

describe("runSweep and the git identity", () => {
  const policy = async () => ({ checks: [{ name: "lint", run: "x" }], services: {}, wholeSuiteMinutes: 10 });
  const sweep = (identity: { name: string; email: string } | null, exec: Parameters<typeof runSweep>[0]["exec"]) =>
    runSweep({ exec, changedPaths: async () => null, impact: async () => [], policy, gitIdentity: async () => identity }, { worktree: "/w", repoPath: "/r", env: { PATH: "/bin" } });

  it("escalates as env_broken, as Verify does, instead of running the checks as nobody", async () => {
    let ran = false;
    const outcome = await sweep(null, async () => ((ran = true), { code: 0, stdout: "", stderr: "" }));
    expect(ran).toBe(false);
    expect(outcome).toMatchObject({ status: "failed", escalated: { escalation: "env_broken", envBroken: true, step: "checks", reason: expect.stringMatching(/git has no identity.*user\.name.*user\.email/) } });
  });

  it("hands the checks the identity git resolves, on top of the env it was given", async () => {
    let seen: Record<string, string | undefined> = {};
    await sweep({ name: "Ada L", email: "ada@x.dev" }, async (_c, _a, options) => ((seen = (options as { env: Record<string, string | undefined> }).env), { code: 0, stdout: "", stderr: "" }));
    expect(seen).toMatchObject({ PATH: "/bin", GIT_AUTHOR_NAME: "Ada L", GIT_AUTHOR_EMAIL: "ada@x.dev", GIT_COMMITTER_NAME: "Ada L", GIT_COMMITTER_EMAIL: "ada@x.dev" });
  });
});

describe("tailOf: a quality gate's message is a failure line", () => {
  it('keeps "does not meet threshold" from a long output whose last lines are only the runner exiting', () => {
    const noise = Array.from({ length: 400 }, (_, i) => `line ${i} of a passing run`);
    const text = [...noise, 'ERROR: Coverage for lines (35.48%) does not meet "src/billing/**" threshold (85%)', ...noise.slice(0, 120)].join("\n");
    expect(tailOf(text)).toContain('does not meet "src/billing/**" threshold (85%)');
  });
});

describe("tailOf: a long check output keeps its failures", () => {
  // DISC-53: turbo's last 60 lines were all `outputs` warnings, and the implementer never saw which test failed.
  const noise = Array.from({ length: 300 }, (_, i) => `WARNING no output files found for task @discover/pkg${i}#test:unit. Please check your \`outputs\` key in \`turbo.json\``);
  const failing = [" FAIL  src/forms/forms.service.test.ts > save > writes the components", "AssertionError: expected 404 to be 200", " ❯ src/forms/forms.service.test.ts:42:17"];
  const text = [...noise.slice(0, 120), ...failing, ...noise.slice(120), "ERROR run failed: command exited (1)"].join("\n");

  it("ends with the failing lines from anywhere in the output, after the last lines", () => {
    const tail = tailOf(text);
    expect(tail).toContain("FAIL  src/forms/forms.service.test.ts > save > writes the components");
    expect(tail).toContain("AssertionError: expected 404 to be 200");
    expect(tail.trimEnd().split("\n").at(-1)).toMatch(/forms\.service\.test\.ts:42:17|AssertionError|FAIL/);
    expect(tail).toContain("ERROR run failed: command exited (1)");
  });

  it("keeps a failing line wherever it is, the last 60 lines included", () => {
    for (const at of [10, 250, 262, 270, 285, 295]) {
      const out = [...noise.slice(0, at), " FAIL  src/forms/forms.service.test.ts > save", ...noise.slice(at)].join("\n");
      expect(tailOf(out), `at ${at}`).toContain("FAIL  src/forms/forms.service.test.ts > save");
    }
  });

  it("keeps the line before each failing line, where a linter names the file (DISC-53: Biome's `×` lines carry no path)", () => {
    const biome = [...noise.slice(0, 100), "packages/domain/src/Task/index.ts:8:1 assist/source/organizeImports FIXABLE", "  × The imports and exports are not sorted.", ...noise.slice(100)].join("\n");
    const tail = tailOf(biome);
    expect(tail).toContain("packages/domain/src/Task/index.ts:8:1 assist/source/organizeImports FIXABLE\n  × The imports and exports are not sorted.");
  });

  it("finds a failing line the runner coloured, and keeps it without its colour codes (DISC-53: vitest's coloured FAIL never matched)", () => {
    const coloured = [...noise.slice(0, 100), "\u001b[41m\u001b[1mFAIL\u001b[22m\u001b[49m src/forms/forms.service.test.ts > save", ...noise.slice(100)].join("\n");
    const tail = tailOf(coloured);
    expect(tail).toContain("FAIL src/forms/forms.service.test.ts > save");
    expect(tail).not.toContain("\u001b[");
  });

  it("leaves out a passing test's logged errors and keeps the runner's own failure lines (DISC-53: 'Error: db down' logs pushed vitest's FAIL out)", () => {
    const logs = Array.from({ length: 200 }, (_, i) => `@discover/api:test:unit: stderr | src/m${i}.test.ts > logs and recovers\n@discover/api:test:unit: Failed to resolve the PDF password; sealing with a random one Error: db down`);
    const out = [...logs.slice(0, 50), "@discover/api:test:unit:  FAIL  src/forms/forms.service.test.ts > save > writes the components", "@discover/api:test:unit: AssertionError: expected 404 to be 200", ...logs.slice(50), "@discover/api:test:unit:  Test Files  1 failed | 211 passed (212)", ...noise.slice(0, 70)].join("\n");
    const tail = tailOf(out);
    expect(tail).toContain("FAIL  src/forms/forms.service.test.ts > save > writes the components");
    expect(tail).toContain("AssertionError: expected 404 to be 200");
    expect(tail).toContain("Test Files  1 failed");
    expect(tail).not.toContain("Error: db down");
  });

  it("does not take a log line that counts failures of its own (DISC-53: 'Auth0 provisioning completed: 1 succeeded, 1 failed', 'job-1 failed')", () => {
    const out = [...noise.slice(0, 100), "@discover/api:test:unit: Auth0 provisioning completed: 1 succeeded, 1 failed", "@discover/api:test:unit: [Worker] Aggregated PDF job job-1 failed: Error: nope", "@discover/api:test:unit: ❯ src/a.test.ts (25 tests | 2 failed) 460ms", ...noise.slice(100)].join("\n");
    const tail = tailOf(out);
    expect(tail).toContain("(25 tests | 2 failed)");
    expect(tail).not.toContain("Auth0 provisioning");
    expect(tail).not.toContain("job-1 failed");
  });

  it("keeps a run that failed with no failing test: unhandled errors, a worker that died, a heap out of memory (DISC-53: Build was handed only 'Failed: @discover/api#test:unit')", () => {
    const crashes = [
      "@discover/api:test:unit: ⎯⎯⎯⎯⎯⎯ Unhandled Errors ⎯⎯⎯⎯⎯⎯",
      "@discover/api:test:unit: Vitest caught 1 unhandled error during the test run.",
      "@discover/api:test:unit: Error: [vitest-pool]: Timeout starting forks runner.",
      "@discover/api:test:unit:       Errors  1 error",
      "@discover/api:test:unit: FATAL ERROR: Reached heap limit Allocation failed - JavaScript heap out of memory",
      "@discover/api:test:unit: Error: Worker exited unexpectedly",
    ];
    const out = [...noise.slice(0, 100), ...crashes, ...noise.slice(100), "@discover/api:test:unit: Tasks: 17 successful, 18 total", "Failed: @discover/api#test:unit"].join("\n");
    const tail = tailOf(out);
    for (const line of crashes) expect(tail).toContain(line.replace("@discover/api:test:unit: ", ""));
  });

  it("keeps the lines that explain a failure right after it: the error and where it came from (DISC-53: 'Vitest caught 7 unhandled errors' reached the investigator without 'window is not defined' or the test file)", () => {
    // GitHub's own layout: every line stamped, a stamp-only blank, a banner per error, the error, its stack, then where it came from.
    const explained = [
      "Vitest caught 7 unhandled errors during the test run.",
      "This might cause false positive tests. Resolve unhandled errors to make sure your tests are not affected.",
      "",
      "⎯⎯⎯⎯⎯ Uncaught Exception ⎯⎯⎯⎯⎯",
      "ReferenceError: window is not defined",
      " ❯ ../../node_modules/react-dom/cjs/react-dom-client.development.js:17920:15",
      " ❯ processImmediate node:internal/timers:484:21",
      "",
      'This error originated in "src/modules/files/__tests__/uploadModals.test.tsx" test file.',
    ].map((l) => `2026-11-30T14:24:57.7005835Z ${l}`);
    const out = [...noise.slice(0, 100), ...explained, ...noise.slice(100)].join("\n");
    const tail = tailOf(out);
    expect(tail).toContain("ReferenceError: window is not defined");
    expect(tail).toContain("uploadModals.test.tsx");
  });

  it("is the last lines as before for a short output, or one with no failing line", () => {
    expect(tailOf("a\nb\nc")).toBe("a\nb\nc");
    const quiet = noise.join("\n");
    expect(tailOf(quiet)).toBe(noise.slice(-60).join("\n"));
  });
});

// DISC-54: five apps/api test files the change never touched timed out in Build's sweep, round after round, while Verify (which reruns them alone) passed.
describe("runSweep: a failing test file is run again on its own before the change is blamed", () => {
  const RED = "@acme/api:test:unit:  FAIL  src/boot.test.ts > boots\n@acme/api:test:unit: Error: Test timed out in 20000ms.\nFailed:    @acme/api#test:unit";
  const unit = check("unit", { run: "yarn turbo run test:unit --filter='./apps/api'", paths: ["apps/**"] });
  const sweepWith = (answers: (script: string, n: number) => { code: number; stdout: string; stderr: string }, changed = ["apps/web/a.ts"]) => {
    const scripts: string[] = [];
    const exec = async (_c: string, args: string[]) => {
      const script = args[args.length - 1]!;
      scripts.push(script);
      return answers(script, scripts.filter((s) => s === script).length);
    };
    const deps = { exec: exec as never, changedPaths: async () => changed, impact: async () => [], policy: async () => ({ checks: [unit] as CheckSpec[], services: {}, wholeSuiteMinutes: 10 }) };
    return { run: () => runSweep(deps, { worktree: "/w", repoPath: "/r", env: {} }), scripts };
  };
  const narrowed = (s: string) => s.includes("-- 'src/boot.test.ts'");

  it("passes, with the flake noted, when the file passes alone; the whole check is not run again", async () => {
    const t = sweepWith((script) => (narrowed(script) ? ok : { code: 1, stdout: RED, stderr: "" }));
    const out = await t.run();
    expect(out).toMatchObject({ status: "passed", failed: [], flaky: [{ name: "unit", tests: ["@acme/api:src/boot.test.ts"], reruns: 1, outsideChange: true }] });
    expect(out.note).toMatch(/passed when run again alone/);
    expect(t.scripts.filter(narrowed)).toHaveLength(1);
  });

  it("runs a file the change does not reach up to twice, and one it reaches once; still red, the check fails as before", async () => {
    const outside = sweepWith((script, n) => (narrowed(script) && n === 2 ? ok : { code: 1, stdout: RED, stderr: "" }));
    expect(await outside.run()).toMatchObject({ status: "passed", flaky: [{ reruns: 2 }] });
    const reached = sweepWith((script, n) => (narrowed(script) && n === 2 ? ok : { code: 1, stdout: RED, stderr: "" }), ["apps/api/src/boot.ts", "src/boot.test.ts"]);
    const out = await reached.run();
    expect(out).toMatchObject({ status: "failed", failed: [{ name: "unit" }] });
    expect(out.flaky).toBeUndefined();
    expect(reached.scripts.filter(narrowed)).toHaveLength(1);
  });
});
