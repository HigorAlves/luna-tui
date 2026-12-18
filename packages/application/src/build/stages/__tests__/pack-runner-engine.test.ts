import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { FACTORY_DEFAULTS, PACKS, StageInput, type StageOutput } from "@hardness/contracts";
import { NO_PROGRESS_SUGGESTION } from "@hardness/domain/build";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { CredentialWaitError, type Credentials, NoCredentialError } from "@application/shared/ports/credentials.ts";
import { machineGitDir } from "@hardness/testing/adapters/git";
import { HOST_GIT } from "@hardness/domain/shared";
import { DEFAULT_POLICY } from "@hardness/domain/projects";
import { PolicyStore } from "@application/projects/policy.ts";
import type { TaskRow } from "@hardness/domain/tasks";
import type { SandboxResult, SandboxRun } from "@application/shared/ports/sandbox.ts";
import { type AgentDeps, agentRunners, runAgent } from "../pack-runner.ts";
import type { StageContext } from "@application/shared/ports.ts";
import type { Graph, GraphStamp } from "@application/graph/graph.ts";
import { engineBudgetGate, gatedCredentials, runtimeKillSwitch } from "@application/agents/engine-gates.ts";
import { agent, git, output, seen, setSeen, root, repo, fakeSandbox, deps, runners, context, setup } from "./pack-runner-fixture.ts";
import { ProjectSettings } from "@application/projects/project-settings.ts";
import { diskGit } from "@hardness/testing/disk-git";

beforeEach(setup);

describe("the engine a stage runs on", () => {
  /** Credentials that record what was prepared and released; `missing` engines are not configured. */
  function recordingCredentials(missing: string[] = []) {
    const log: string[] = [];
    const credentials: Credentials = {
      check: async (engine) => (missing.includes(engine) ? { available: false, reason: `no ${engine} here` } : { available: true }),
      prepare: async (engine) => {
        if (missing.includes(engine)) throw new NoCredentialError(`no ${engine} here`);
        log.push(`prepare ${engine}`);
        return { env: { [`KEY_FOR_${engine.replace(/\W/g, "_").toUpperCase()}`]: "v" }, mounts: [], release: async () => void log.push(`release ${engine}`) };
      },
    };
    return { credentials, log };
  }

  it("runs the pack's default, names it in the stage input, gives the sandbox only that engine's credential and releases it after", async () => {
    const { credentials, log } = recordingCredentials();
    const started = vi.fn(async () => {});
    const sandbox = fakeSandbox(output(), () => log.push("sandbox"));
    const result = await runAgent({ ...deps(sandbox), credentials }, { ...context("triage"), started }, "triage");
    expect((seen!.input as unknown as StageInput).engine).toBe("claude:opus");
    expect(seen!.credential).toEqual({ env: { KEY_FOR_CLAUDE_OPUS: "v" }, mounts: [] });
    expect(log).toEqual(["prepare claude:opus", "sandbox", "release claude:opus"]);
    expect(started).toHaveBeenCalledWith(expect.objectContaining({ engine: "claude:opus" }));
    expect(result.events?.map((e) => e.kind)).toEqual(["slice_committed"]);
  });

  it("releases the credential when a step between its preparation and the container throws, so the real token is not left on disk", async () => {
    const { credentials, log } = recordingCredentials();
    const sandbox = fakeSandbox(output(), () => log.push("sandbox"));
    const d: AgentDeps = { ...deps(sandbox), credentials, egress: { for: async () => { throw new Error("policy broke"); } } };
    await expect(runAgent(d, context("triage"), "triage")).rejects.toThrow("policy broke");
    expect(log).toEqual(["prepare claude:opus", "release claude:opus"]);
  });

  it("never runs an engine the pack does not allow: the task's override is passed over and the reason logged", async () => {
    const { credentials, log } = recordingCredentials();
    const task = { ...context("triage").task, stages: { triage: "openai:sol" } } as TaskRow;
    const result = await runAgent({ ...deps(fakeSandbox(output())), credentials }, { ...context("triage"), task }, "triage");
    expect((seen!.input as unknown as StageInput).engine).toBe("claude:opus");
    expect(log).toEqual(["prepare claude:opus", "release claude:opus"]);
    expect(result.events?.find((e) => e.kind === "engine")?.payload).toEqual({
      pack: "triage",
      engine: "claude:opus",
      reason: expect.stringMatching(/^the task's openai:sol is not allowed for triage/),
    });
  });

  describe("the reviewer's family", () => {
    const verifying = async (over: Partial<AgentDeps> = {}) => {
      const { credentials } = recordingCredentials();
      const result = await runAgent({ ...deps(fakeSandbox(output())), credentials, ...over }, context("verifying"), "verifying");
      return { engine: (seen!.input as unknown as StageInput).engine, event: result.events?.find((e) => e.kind === "engine")?.payload };
    };
    const ran = (engine: string, outcome = "pass") => async () => ({ ledger: null, runs: [{ stage: "implementing", attempt: 1, outcome, turns: 1, costUsd: 0, engine, durationMs: 1 }] });

    it("runs on the other family than a default implementer, as before, with no usage limit", async () => {
      expect((await verifying()).engine).toBe("codex:sol");
    });

    it("measures the other family from the engine the implementer's last passed run really used (a limit swap put it on Codex)", async () => {
      const got = await verifying({ history: ran("codex:luna") } as Partial<AgentDeps>);
      expect(got.engine).toBe("claude:opus");
    });

    it("reviews on the working family, on another model than the implementer's, and says so, when the other family is at its usage limit", async () => {
      const got = await verifying({ latched: () => ["codex"] } as Partial<AgentDeps>);
      expect(got.engine).toBe("claude:opus");
      expect(got.event).toMatchObject({ reason: expect.stringContaining("the cross-family review did not happen") });
    });

    it("keeps today's choice when the other family only lacks a credential", async () => {
      const { credentials } = recordingCredentials(["codex:sol"]);
      await runAgent({ ...deps(fakeSandbox(output())), credentials }, context("verifying"), "verifying");
      expect((seen!.input as unknown as StageInput).engine).toBe("claude:opus");
    });
  });

  describe("the turns and time a run gets", () => {
    const slices = [{ title: "s", est_loc: 5000, touchpoints: ["a.ts"], acceptance: ["ok"] }];
    const plan = { record: null, brief: "b", criteria: ["c"], assumptions: [], slices, round: 1 };

    it("grows with the card's size and says so in a limits event", async () => {
      const result = await runAgent(deps(fakeSandbox(output({ answer: { kind: "done", summary: "s", cases: [] } }))), { ...context("test_design"), runId: "r1-tests-1" }, "test_design", { plan });
      expect((seen!.input as unknown as StageInput).limits).toEqual({ maxTurns: 80, timeoutMs: 30 * 60_000 });
      expect(result.events?.find((e) => e.kind === "limits")?.payload).toEqual({ pack: "test_design", maxTurns: 80, timeoutMs: 30 * 60_000, by: "size×2" });
    });

    it("takes the repo's luna.yaml limits over the size, and says so", async () => {
      writeFileSync(join(repo, "luna.yaml"), "limits:\n  test_design:\n    max_turns: 99\n    minutes: 7\n");
      const result = await runAgent(deps(fakeSandbox(output({ answer: { kind: "done", summary: "s", cases: [] } }))), { ...context("test_design"), runId: "r1-tests-1" }, "test_design", { plan });
      expect((seen!.input as unknown as StageInput).limits).toEqual({ maxTurns: 99, timeoutMs: 7 * 60_000 });
      expect(result.events?.find((e) => e.kind === "limits")?.payload).toMatchObject({ by: "luna.yaml" });
    });
  });

  describe("an effort the runner image may not honour", () => {
    const runInfo = (effort?: string) => ({ runtime: "claude", engine: "claude:opus", modelId: "m", ...(effort ? { effort } : {}), sdk: { name: "s", version: "1" }, fingerprint: "a".repeat(64) }) as StageOutput["run"];
    const asked = () => writeFileSync(join(repo, "luna.yaml"), "effort:\n  triage: low\n");

    it("says on the task, and in the run's events, when the result ran at another effort than the input set", async () => {
      asked();
      const note = vi.fn(async (_text: string) => {});
      const result = await runAgent(deps(fakeSandbox(output({ run: runInfo("high") }))), { ...context("triage"), note }, "triage");
      expect((seen!.input as unknown as StageInput).effort).toBe("low");
      const reason = "triage was asked to run at low effort and ran at high: the runner image may be older than this build (pnpm images)";
      expect(note).toHaveBeenCalledWith(reason);
      expect(result.events?.find((e) => e.kind === "engine")?.payload).toEqual({ pack: "triage", engine: "claude:opus", reason });
    });

    it("says so when the result reports no effort at all (an old image strips the key)", async () => {
      asked();
      const note = vi.fn(async (_text: string) => {});
      await runAgent(deps(fakeSandbox(output({ run: runInfo() }))), { ...context("triage"), note }, "triage");
      expect(note).toHaveBeenCalledWith("triage was asked to run at low effort and reported none: the runner image may be older than this build (pnpm images)");
    });

    it("says nothing on a re-attached run: its container started with the input of before the restart, not the luna.yaml of now", async () => {
      asked();
      const note = vi.fn(async (_text: string) => {});
      const result = await runAgent(deps(fakeSandbox(output({ run: runInfo("high") }))), { ...context("triage"), note, resume: { container: "hardness-abcd1234-triage-1", inputCommit: null, engine: "claude:opus" } }, "triage");
      expect(note).not.toHaveBeenCalled();
      expect(result.events?.find((e) => e.kind === "engine")).toBeUndefined();
    });

    it("says nothing when the result ran at the effort asked for, or no effort was set", async () => {
      asked();
      const note = vi.fn(async (_text: string) => {});
      const same = await runAgent(deps(fakeSandbox(output({ run: runInfo("low") }))), { ...context("triage"), note }, "triage");
      expect(same.events?.find((e) => e.kind === "engine")).toBeUndefined();
      writeFileSync(join(repo, "luna.yaml"), "policy:\n  graph: off\n");
      await runAgent({ ...deps(fakeSandbox(output({ run: runInfo("high") }))), policies: new PolicyStore({ settings: new ProjectSettings({ git: diskGit }) }) }, { ...context("triage"), note }, "triage");
      expect(note).not.toHaveBeenCalled();
    });
  });

  it("runs the engine a re-attached run started on, whatever the task or luna.yaml say now", async () => {
    const { credentials } = recordingCredentials();
    const resume = { container: "hardness-x", inputCommit: null, engine: "claude:opus" as const };
    await runAgent({ ...deps(fakeSandbox(output())), credentials }, { ...context("triage"), resume }, "triage");
    expect((seen!.input as unknown as StageInput).engine).toBe("claude:opus");
  });

  it("runs the fallback engine the machine hands it, over the task's pick, and gives the sandbox that engine's credential", async () => {
    const { credentials, log } = recordingCredentials();
    const started = vi.fn(async () => {});
    const task = { ...context("triage").task, stages: { triage: "codex:sol" } } as TaskRow;
    const result = await runAgent({ ...deps(fakeSandbox(output())), credentials }, { ...context("triage"), task, started, engine: "claude:opus" }, "triage");
    expect((seen!.input as unknown as StageInput).engine).toBe("claude:opus");
    expect(started).toHaveBeenCalledWith(expect.objectContaining({ engine: "claude:opus" }));
    expect(log).toContain("prepare claude:opus");
    // The machine logs the fallback itself; the runner adds no engine event of its own.
    expect(result.events?.find((e) => e.kind === "engine")).toBeUndefined();
  });

  it("says on the task's activity when the engine asked for gave way to the default for want of its credential", async () => {
    const { credentials, log } = recordingCredentials(["codex:sol"]);
    const note = vi.fn(async () => {});
    const task = { ...context("triage").task, stages: { triage: "codex:sol" } } as TaskRow;
    const result = await runAgent({ ...deps(fakeSandbox(output())), credentials }, { ...context("triage"), task, note }, "triage");
    expect(log).toEqual(["prepare claude:opus", "release claude:opus"]);
    expect(note).toHaveBeenCalledWith("triage ran on claude:opus: codex:sol has no Codex login on this machine");
    expect(result.events?.find((e) => e.kind === "engine")?.payload).toMatchObject({ engine: "claude:opus", reason: expect.stringMatching(/^codex:sol has no credential/) });
  });

  it("refuses a handed engine that cannot read images for a pack that needs them, before any container starts (RFC 0013)", async () => {
    setSeen(undefined);
    const { credentials, log } = recordingCredentials();
    await expect(runAgent({ ...deps(fakeSandbox(output())), credentials }, { ...context("e2e"), engine: "openai:sol" }, "design_parity")).rejects.toThrow("openai:sol cannot read images, which design_parity needs: refused before the container started");
    expect(seen).toBeUndefined();
    expect(log).toEqual([]);
  });

  it("runs the default and says so on the task when the engine asked for is on a runtime MACHINE_DISABLE_RUNTIMES turned off", async () => {
    const { credentials: inner, log } = recordingCredentials();
    const credentials = gatedCredentials(inner, [runtimeKillSwitch(["eve"])]);
    const note = vi.fn(async () => {});
    const task = { ...context("triage").task, stages: { triage: "codex:sol" } } as TaskRow;
    const result = await runAgent({ ...deps(fakeSandbox(output())), credentials }, { ...context("triage"), task, note }, "triage");
    expect(log).toEqual(["prepare claude:opus", "release claude:opus"]);
    expect(note).toHaveBeenCalledWith("triage ran on claude:opus: codex:sol is disabled by MACHINE_DISABLE_RUNTIMES");
    expect(result.events?.find((e) => e.kind === "engine")?.payload).toMatchObject({ engine: "claude:opus", reason: "codex:sol is disabled by MACHINE_DISABLE_RUNTIMES; ran claude:opus, the pack's default" });
  });

  it("runs the default and says so on the task when the engine asked for is at its monthly cap in the task's repo", async () => {
    const { credentials: inner, log } = recordingCredentials();
    const spend = { engineSpendSinceUsd: async (_since: Date, repo?: string) => new Map(repo ? [["codex:sol", 11]] : []) };
    const credentials = gatedCredentials(inner, [engineBudgetGate({ budgets: {}, repoBudgets: async () => ({ codex: 10 }), spend })]);
    const note = vi.fn(async () => {});
    const task = { ...context("triage").task, stages: { triage: "codex:sol" } } as TaskRow;
    await runAgent({ ...deps(fakeSandbox(output())), credentials }, { ...context("triage"), task, note }, "triage");
    expect(log).toEqual(["prepare claude:opus", "release claude:opus"]);
    expect(note).toHaveBeenCalledWith(expect.stringMatching(/^triage ran on claude:opus: codex:sol is over its monthly budget \(\$11\.00 of \$10\.00 on codex in .+\)$/));
  });

  it("puts no note on the task when the engine asked for runs, or a disallowed one is passed over", async () => {
    const { credentials } = recordingCredentials();
    const note = vi.fn(async () => {});
    for (const engine of ["codex:sol", "openai:sol"]) {
      const task = { ...context("triage").task, stages: { triage: engine } } as TaskRow;
      await runAgent({ ...deps(fakeSandbox(output())), credentials }, { ...context("triage"), task, note }, "triage");
    }
    expect(note).not.toHaveBeenCalled();
  });

  it("fails the stage with the reason when this machine has no credential for its engine, and starts no container", async () => {
    const { credentials } = recordingCredentials(["claude:opus"]);
    const result = await runAgent({ ...deps(fakeSandbox(output())), credentials }, context("triage"), "triage");
    expect(seen).toBeUndefined();
    expect(result).toMatchObject({ outcome: "fail", detail: { error: "no claude:opus here" } });
  });

  it("waits for a credential another run holds within the stage's own timeout, and says so on the task", async () => {
    const waits: unknown[] = [];
    const credentials: Credentials = {
      check: async () => ({ available: true }),
      prepare: async (_engine, _runDir, wait) => {
        waits.push({ timeoutMs: wait?.timeoutMs, signal: wait?.signal });
        wait?.onWait?.("waiting for the Codex login: another Codex run on this machine is using it");
        return { env: {}, mounts: [], release: async () => {} };
      },
    };
    const note = vi.fn(async () => {});
    const ctx = { ...context("triage"), note };
    await runAgent({ ...deps(fakeSandbox(output())), credentials }, ctx, "triage");
    expect(waits).toEqual([{ timeoutMs: (seen!.input as unknown as StageInput).limits.timeoutMs, signal: ctx.signal }]);
    expect(note).toHaveBeenCalledWith("waiting for the Codex login: another Codex run on this machine is using it");
  });

  it("fails the stage with the reason when it could not get the credential in time, and starts no container", async () => {
    const credentials: Credentials = {
      check: async () => ({ available: true }),
      prepare: async () => {
        throw new CredentialWaitError("waited 60 min for the Codex login, which another Codex run on this machine held past this stage's timeout");
      },
    };
    const result = await runAgent({ ...deps(fakeSandbox(output())), credentials }, context("triage"), "triage");
    expect(seen).toBeUndefined();
    expect(result).toMatchObject({ outcome: "fail", detail: { error: expect.stringMatching(/^waited 60 min for the Codex login/) } });
  });

  it("gives a verifying stage on Codex the Claude token its second opinion needs beside its own engine's, and releases both", async () => {
    const { credentials, log } = recordingCredentials();
    await runAgent({ ...deps(fakeSandbox(output(), () => log.push("sandbox"))), credentials }, context("verifying"), "verifying");
    // The verifier is on Codex, so its second opinion is Claude's (D9): both credentials.
    expect(seen!.credential).toEqual({ env: { KEY_FOR_CODEX_SOL: "v", KEY_FOR_CLAUDE_OPUS: "v" }, mounts: [] });
    expect(log).toEqual(["prepare codex:sol", "prepare claude:opus", "sandbox", "release codex:sol", "release claude:opus"]);
  });

  it("releases the credential when the sandbox throws", async () => {
    const { credentials, log } = recordingCredentials();
    const broken = async () => {
      throw new Error("docker: not running");
    };
    await expect(runAgent({ ...deps(broken), credentials }, context("triage"), "triage")).rejects.toThrow(/docker/);
    expect(log).toEqual(["prepare claude:opus", "release claude:opus"]);
  });

  describe("scope after the run", () => {
    const slice = { title: "s", est_loc: 5, touchpoints: ["b.txt"], acceptance: ["ok"] };
    const planned = (): StageContext => ({
      ...context("implementing"),
      approvals: [{ id: "ap1", kind: "awaiting_approval", decision: "approved", requested: { brief: "b", criteria: [], assumptions: [], slices: [slice] } } as unknown as StageContext["approvals"][number]],
    });
    const commitFiles = (...names: string[]) => (r: SandboxRun) => {
      for (const name of names) writeFileSync(join(r.worktree, name), "x\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice");
    };
    const graphWith = (misses: unknown[]): Graph => ({
      stampOf: async () => null,
      currentDir: () => null,
      build: async () => ({}) as GraphStamp,
      isFresh: async () => true,
      recordMisses: async (_repo, miss) => void misses.push(miss),
      locate: async () => null,
      impact: async () => null,
      owners: async () => null,
    });

    const commitContent = (files: Record<string, string>) => (r: SandboxRun) => {
      for (const [name, text] of Object.entries(files)) writeFileSync(join(r.worktree, name), text);
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice");
    };

    it("fails the stage on a test switched off in place (a blocker), marks the run as a scope red and lists the issue with its severity", async () => {
      const result = await runners(fakeSandbox(output(), commitContent({ "b.txt": "it.skip('x', () => {})\n" }))).implementing!(planned());
      expect(result.outcome).toBe("fail");
      expect(result.detail).toMatchObject({ scopeRed: true, scope: { issues: [expect.objectContaining({ severity: "blocker", kind: "switched_off_test" })] } });
      expect(result.findings).toEqual([expect.objectContaining({ severity: "scope", title: expect.stringMatching(/switched off/) })]);
    });

    it("names the blocker's file on its finding, and gives the issue's text with the advice (MD-006)", async () => {
      const result = await runners(fakeSandbox(output(), commitContent({ "b.txt": "it.skip('x', () => {})\n" }))).implementing!(planned());
      const [finding] = result.findings!;
      expect(finding!.path).toBe("b.txt");
      expect(finding!.body).toMatch(/^test switched off: b\.txt.*\. A test or a check was switched off in place/);
      expect(finding!.body).toContain("Turn it back on and fix the code instead.");
    });

    it("puts no token from an added line on the error, the findings or the issues: fixed words and the path only", async () => {
      const token = ["ghp", "b".repeat(36)].join("_");
      const result = await runners(fakeSandbox(output(), commitContent({ "b.txt": `it.skip("x", () => { const k = "${token}" })\n` }))).implementing!(planned());
      expect(result.outcome).toBe("fail");
      expect(JSON.stringify(result.detail)).not.toContain(token);
      expect(JSON.stringify(result.findings)).not.toContain(token);
      expect(result.detail?.error).toMatch(/switched off.*b\.txt/);
    });

    it("passes with a dependency the plan did not name (should_fix) and a TODO (nit): they ride along as findings and do not fail the stage", async () => {
      const answer = { kind: "done", summary: "x", outOfMap: [{ path: "package.json", reason: "the export needs it" }] };
      const files = { "b.txt": "// TODO later\n", "package.json": '{\n  "dependencies": {\n    "left-pad": "^1.0.0"\n  }\n}\n' };
      const result = await runners(fakeSandbox(output({ answer } as Partial<StageOutput>), commitContent(files))).implementing!(planned());
      expect(result.outcome).toBe("pass");
      expect(result.detail).toMatchObject({ scope: { issues: expect.arrayContaining([expect.objectContaining({ severity: "should_fix", kind: "new_dependency" }), expect.objectContaining({ severity: "nit", kind: "todo" })]) } });
      expect(result.detail).not.toHaveProperty("scopeRed");
      expect(result.findings).toEqual(expect.arrayContaining([expect.objectContaining({ severity: "should_fix" }), expect.objectContaining({ severity: "nit" })]));
    });

    it("computes the scope over the card's whole change on the feature route: a fix run that changes nothing still sees the undeclared file the first run committed", async () => {
      const first = await runners(fakeSandbox(output(), commitFiles("b.txt", "extra.txt"))).implementing!(planned());
      expect(first).toMatchObject({ outcome: "fail", detail: { scopeRed: true } });
      const again = { ...planned(), runId: "run-2", attempt: 2, firstInputCommit: first.run!.inputCommit!, task: { ...planned().task, branch: first.workspace!.branch, worktreePath: first.workspace!.worktreePath } } as StageContext;
      const second = await runners(fakeSandbox(output(), () => {})).implementing!(again);
      expect(second).toMatchObject({ outcome: "fail", detail: { scopeRed: true, scope: { facts: { undeclared: ["extra.txt"] } } } });
    });

    it("measures the scope from the new base when the sweep moves the card onto the default branch during the run: the default branch's own files are not the card's (DISCOVER-300)", async () => {
      const ctx = planned();
      const result = await runners(
        fakeSandbox(output(), (r) => {
          // The default branch's commit the card was rebased onto (its luna.yaml, its test setup), then the card's own change on top.
          writeFileSync(join(r.worktree, "extra.txt"), "x\n");
          agent(r.worktree, "add", "-A");
          agent(r.worktree, "commit", "-q", "-m", "develop");
          ctx.firstInputCommit = agent(r.worktree, "rev-parse", "HEAD");
          commitFiles("b.txt")(r);
        }),
      ).implementing!(ctx);
      expect(result.detail).not.toHaveProperty("scopeRed");
      expect(JSON.stringify(result.detail?.scope ?? {})).not.toContain("extra.txt");
    });

    it("never measures the scope from a ref or from a later run's own commit: with no tests commit and no recorded first input commit, a second run fails closed", async () => {
      const first = await runners(fakeSandbox(output(), commitFiles("b.txt", "extra.txt"))).implementing!(planned());
      const again = { ...planned(), runId: "run-2", attempt: 2, task: { ...planned().task, branch: first.workspace!.branch, worktreePath: first.workspace!.worktreePath } } as StageContext;
      const second = await runners(fakeSandbox(output(), () => {})).implementing!(again);
      expect(second).toMatchObject({ outcome: "escalated", detail: { envBroken: true, reason: expect.stringMatching(/scope/i) } });
    });

    it("keeps the run's own commit as the scope's base on a route with no plan (the PR routes)", async () => {
      const first = await runners(fakeSandbox(output(), commitFiles("b.txt", "extra.txt"))).implementing!(planned());
      const noPlan = { ...context("implementing"), runId: "run-2", task: { ...context("implementing").task, branch: first.workspace!.branch, worktreePath: first.workspace!.worktreePath } } as StageContext;
      const second = await runners(fakeSandbox(output(), () => {})).implementing!(noPlan);
      expect(second.detail).not.toHaveProperty("scopeRed");
    });

    it("fails closed when the scope facts cannot be computed: an escalation as an environment problem, not a pass with a note", async () => {
      const d = { ...deps(fakeSandbox(output(), commitFiles("b.txt"))), scopeGit: { nameStatus: async () => { throw new Error("git is gone"); }, diff: async () => "" } };
      const result = await agentRunners(d).implementing!(planned());
      expect(result).toMatchObject({ outcome: "escalated", detail: { envBroken: true, reason: expect.stringMatching(/scope.*git is gone/i) } });
    });

    it("fails the stage on a changed file the plan does not name and the answer does not declare, one finding per file", async () => {
      const result = await runners(fakeSandbox(output(), commitFiles("b.txt", "extra.txt"))).implementing!(planned());
      expect(result.outcome).toBe("fail");
      expect(result.detail).toMatchObject({ error: expect.stringContaining("extra.txt"), scope: { facts: { undeclared: ["extra.txt"] } } });
      expect(result.findings).toEqual([expect.objectContaining({ path: "extra.txt", severity: "scope", confidence: 1 })]);
    });

    it("stores the Diff Summary: the agent's words, and git's files over its own list (a changed file it left out is added with no reason)", async () => {
      const answer = { kind: "done", summary: "x", diffSummary: { what: "Adds b", why: "C1", files: [{ path: "b.txt", reason: "the feature" }] }, outOfMap: [{ path: "extra.txt", reason: "shared helper" }] };
      const result = await runners(fakeSandbox(output({ answer } as Partial<StageOutput>), commitFiles("b.txt", "extra.txt"))).implementing!(planned());
      expect(result.outcome).toBe("pass");
      expect(result.detail).toMatchObject({ diffSummary: { what: "Adds b", why: "C1", files: [{ path: "b.txt", reason: "the feature" }, { path: "extra.txt", reason: null }] } });
    });

    it("records the branch the card was cut from (the repo's default branch) for the Build Report", async () => {
      const result = await runners(fakeSandbox(output(), commitFiles("b.txt"))).implementing!(planned());
      expect(result.detail).toMatchObject({ base: expect.stringMatching(/^(main|master)$/) });
    });

    describe("a stacked card", () => {
      const PARENT = "task/aaaaaaaa-parent";
      /** The repository gets an origin with the parent's branch (two commits) pushed there and forgotten locally. */
      const withParent = (): string => {
        const remote = join(root, "remote.git");
        execFileSync("git", ["init", "-q", "--bare", "-b", "main", remote]);
        git(repo, "remote", "add", "origin", remote);
        git(repo, "push", "-q", "origin", "main");
        git(repo, "fetch", "-q", "origin");
        git(repo, "remote", "set-head", "origin", "main");
        git(repo, "checkout", "-q", "-b", PARENT);
        for (const n of [1, 2]) {
          writeFileSync(join(repo, `p${n}.txt`), "p\n");
          git(repo, "add", "-A");
          git(repo, "commit", "-q", "-m", `parent ${n}`);
        }
        const tip = git(repo, "rev-parse", "HEAD");
        git(repo, "push", "-q", "origin", PARENT);
        git(repo, "checkout", "-q", "main");
        git(repo, "branch", "-q", "-D", PARENT);
        git(repo, "update-ref", "-d", `refs/remotes/origin/${PARENT}`);
        return tip;
      };

      it("cuts a new workspace from the parent's tip when the rule says open, and the Build Report's base is the parent's branch", async () => {
        const tip = withParent();
        const baseFor = vi.fn(async () => ({ state: "open" as const, branch: PARENT }));
        const result = await agentRunners({ ...deps(fakeSandbox(output(), commitFiles("b.txt"))), baseFor }).implementing!(planned());
        expect(baseFor).toHaveBeenCalledTimes(1);
        expect(result.outcome).toBe("pass");
        expect(git(seen!.worktree, "log", "--format=%s", "-n", "2")).toBe("slice\nparent 2");
        expect(git(seen!.worktree, "rev-parse", "refs/luna/base")).toBe(tip);
        expect(result.detail).toMatchObject({ base: PARENT });
      });

      it("cuts from the default branch and clears the card's base when the parent merged meanwhile", async () => {
        withParent();
        const clearBase = vi.fn(async () => {});
        const result = await agentRunners({ ...deps(fakeSandbox(output(), commitFiles("b.txt"))), baseFor: async () => ({ state: "merged" as const }), clearBase }).implementing!(planned());
        expect(result.outcome).toBe("pass");
        expect(clearBase).toHaveBeenCalledWith(planned().task.id);
        expect(() => git(seen!.worktree, "rev-parse", "--verify", "--quiet", "refs/luna/base")).toThrow();
        expect(result.detail).toMatchObject({ base: expect.stringMatching(/^(main|master)$/) });
        expect(git(seen!.worktree, "log", "--format=%s", "-n", "2")).toBe("slice\ninit");
      });

      it("fails the run with the reason, and makes no workspace, when the parent was archived", async () => {
        withParent();
        const sandbox = vi.fn(fakeSandbox(output()));
        const result = await agentRunners({ ...deps(sandbox), baseFor: async () => ({ state: "gone" as const, reason: "the card this one is stacked on was archived (rejected)" }) }).implementing!(planned());
        expect(result).toMatchObject({ outcome: "fail", detail: { error: "the card this one is stacked on was archived (rejected)" } });
        expect(sandbox).not.toHaveBeenCalled();
      });

      it("holds the card with a reason, and makes no workspace, when the parent's branch is missing on origin", async () => {
        withParent();
        const sandbox = vi.fn(fakeSandbox(output()));
        const result = await agentRunners({ ...deps(sandbox), baseFor: async () => ({ state: "open" as const, branch: "task/zzzzzzzz-gone" }) }).implementing!(planned());
        expect(result).toMatchObject({ outcome: "fail", detail: { error: expect.stringContaining("task/zzzzzzzz-gone") } });
        expect(sandbox).not.toHaveBeenCalled();
        expect(existsSync(machineGitDir(join(root, "worktrees", "repo", "task-11111111-fix-it")))).toBe(false);
      });

      it("never asks once the workspace exists, and a card with no base is not asked about at all", async () => {
        withParent();
        const baseFor = vi.fn(async () => null);
        const first = await agentRunners({ ...deps(fakeSandbox(output(), commitFiles("b.txt"))), baseFor }).implementing!(planned());
        expect(first.detail).toMatchObject({ base: expect.stringMatching(/^(main|master)$/) });
        const again = { ...planned(), runId: "run-2", attempt: 2, task: { ...planned().task, branch: first.workspace!.branch, worktreePath: first.workspace!.worktreePath } } as StageContext;
        baseFor.mockClear();
        await agentRunners({ ...deps(fakeSandbox(output(), () => {})), baseFor }).implementing!(again);
        expect(baseFor).not.toHaveBeenCalled();
      });
    });

    it("reads a plain string diffSummary, as an older answer gave it, as `what`", async () => {
      const answer = { kind: "done", summary: "x", diffSummary: "Adds b", outOfMap: [{ path: "extra.txt", reason: "shared helper" }] };
      const result = await runners(fakeSandbox(output({ answer } as Partial<StageOutput>), commitFiles("b.txt", "extra.txt"))).implementing!(planned());
      expect(result.detail).toMatchObject({ diffSummary: { what: "Adds b" } });
    });

    it("passes when the file is declared, records it as a graph miss, and reports the scope", async () => {
      const misses: unknown[] = [];
      const answer = { kind: "done", summary: "x", outOfMap: [{ path: "extra.txt", reason: "shared helper" }] };
      const d = { ...deps(fakeSandbox(output({ answer } as Partial<StageOutput>), commitFiles("b.txt", "extra.txt"))), graph: graphWith(misses) };
      const result = await agentRunners(d).implementing!(planned());
      expect(result.outcome).toBe("pass");
      expect(result.detail).toMatchObject({ scope: { facts: { undeclared: [] }, verdict: "skipped" } });
      expect(misses).toEqual([{ task: "11111111-2222-3333-4444-555555555555", at: expect.any(String), files: ["extra.txt"] }]);
    });

    it("does not judge a task with no plan (a PR task): nothing is undeclared", async () => {
      const result = await runners(fakeSandbox(output(), commitFiles("extra.txt"))).implementing!(context("implementing"));
      expect(result.outcome).toBe("pass");
    });
  });

  describe("the no-progress stop (RFC 0014)", () => {
    const withMinutes = (minutes: number, clock: { now: () => number }): AgentDeps => ({
      ...deps(async () => ({ exitCode: 0, timedOut: false, aborted: false, transcriptPath: "t" })),
      watchEvery: 5,
      progressClock: clock.now,
      policies: { for: async () => ({ ...DEFAULT_POLICY, factory: { ...FACTORY_DEFAULTS, build: { ...FACTORY_DEFAULTS.build, no_progress_minutes: minutes } } }) } as never,
    });
    // A run that must not be stopped only waits `polls` x 10 ms for an abort that never comes.
    const idle = (clock: { advance: (m: number) => void }, sawAbort: { value: boolean }, polls = 40) => async (run: SandboxRun): Promise<SandboxResult> => {
      mkdirSync(join(run.runDir, "out"), { recursive: true });
      run.onStarted?.("c1");
      await new Promise((resolve) => setTimeout(resolve, 20));
      clock.advance(50);
      for (let i = 0; i < polls && !run.signal?.aborted; i++) await new Promise((resolve) => setTimeout(resolve, 10));
      sawAbort.value = run.signal?.aborted === true;
      return { exitCode: 137, timedOut: false, aborted: sawAbort.value, transcriptPath: join(run.runDir, "t.log") };
    };
    const makeClock = () => {
      let now = 5_000_000;
      return { now: () => now, advance: (minutes: number) => void (now += minutes * 60_000) };
    };

    for (const pack of ["implementing", "build_tests"] as const) {
      it(`ends a ${pack} run that went the limit without progress, as a stop of its own with the contract's fields`, async () => {
        const clock = makeClock();
        const saw = { value: false };
        const result = await runAgent({ ...withMinutes(45, clock), sandbox: idle(clock, saw) }, context("implementing"), pack);
        expect(saw.value).toBe(true);
        expect(result.outcome).toBe("fail");
        expect(result.detail).toMatchObject({ error: expect.stringMatching(/^the run made no progress/), noProgress: true, fault: "unknown", options: [NO_PROGRESS_SUGGESTION], tried: expect.any(Array) });
      });
    }

    it("leaves a run alone when the limit is 0", async () => {
      const clock = makeClock();
      const saw = { value: false };
      await runAgent({ ...withMinutes(0, clock), sandbox: idle(clock, saw, 10) }, context("implementing"), "implementing");
      expect(saw.value).toBe(false);
    });
  });

  describe("a run that ends on its turn cap (RFC 0014, Caps)", () => {
    const cap = output({ ok: false, outcome: "fail", error: "the engine returned an error result: Reached maximum number of turns (60)" } as never);
    const twice = (second: StageOutput) => {
      const caps: number[] = [];
      let calls = 0;
      const sandbox = async (run: SandboxRun): Promise<SandboxResult> => {
        calls += 1;
        caps.push((run.input as { limits: { maxTurns: number } }).limits.maxTurns);
        return fakeSandbox(calls === 1 ? cap : second)(run);
      };
      return { sandbox, caps, calls: () => calls };
    };

    for (const pack of ["plan", "verifying", "triage"] as const) {
      it(`runs a ${pack} run once more with the next step of its limits, and records the retry as an event`, async () => {
        const t = twice(output());
        const result = await runAgent(deps(t.sandbox), context(pack === "verifying" ? "verifying" : "triage"), pack);
        expect(t.calls()).toBe(2);
        expect(t.caps).toEqual([PACKS[pack].maxTurns, PACKS[pack].maxTurns * 2]);
        expect(result.outcome).toBe("pass");
        expect(result.events).toEqual(expect.arrayContaining([expect.objectContaining({ kind: "limits", payload: expect.objectContaining({ pack, retried: true, by: "retry×2", maxTurns: PACKS[pack].maxTurns * 2 }) })]));
      });
    }

    it("retries once only: a second turn cap is the run's failure", async () => {
      let calls = 0;
      const result = await runAgent(deps(async (run) => (calls += 1, fakeSandbox(cap)(run))), context("verifying"), "verifying");
      expect(calls).toBe(2);
      expect(result.outcome).toBe("fail");
    });

    it("does not retry a failure that is not a turn cap, nor a pack outside planning and verifying", async () => {
      let calls = 0;
      await runAgent(deps(async (run) => (calls += 1, fakeSandbox(output({ ok: false, outcome: "fail", error: "boom" } as never))(run))), context("verifying"), "verifying");
      expect(calls).toBe(1);
      await runAgent(deps(async (run) => (calls += 1, fakeSandbox(cap)(run))), context("e2e"), "e2e");
      expect(calls).toBe(2);
    });
  });

  describe("build watch", () => {
    const ledgerJson = JSON.stringify({ schema: 1, slices: [{ id: 1, title: "one", status: "committed", commit: "abc" }] });
    const killed = (run: SandboxRun) => {
      mkdirSync(join(run.runDir, "out"), { recursive: true });
      writeFileSync(join(run.runDir, "out", "ledger.json"), ledgerJson);
    };
    const aborting = (run: SandboxRun): Promise<SandboxResult> => {
      killed(run);
      return Promise.resolve({ exitCode: 137, timedOut: false, aborted: true, transcriptPath: join(run.runDir, "t.log") });
    };

    it("keeps the ledger of an aborted run and has pushed the committed slice once", async () => {
      const calls: string[][] = [];
      const pushOptions: Array<{ timeoutMs?: number; signal?: AbortSignal } | undefined> = [];
      const hostExec = vi.fn(async (cmd: string, args: string[], options?: { cwd?: string; signal?: AbortSignal; timeoutMs?: number }) => {
        calls.push([cmd, ...args]);
        if (args.includes("push")) pushOptions.push(options);
        return { code: 0, stdout: "", stderr: "" };
      });
      const result = await runAgent({ ...deps(aborting), hostExec, watchEvery: 5 }, context("implementing"), "implementing");
      expect((result.detail as { ledger: { slices: Array<{ status: string }> } }).ledger.slices[0]!.status).toBe("committed");
      const pushes = calls.filter((c) => c.includes("push"));
      expect(pushes).toHaveLength(1);
      const lead = 1 + HOST_GIT.length;
      expect(pushes[0]!.slice(0, lead + 1)).toEqual(["git", ...HOST_GIT, "-C"]);
      // A checkpoint goes to a ref that triggers no CI and is nobody's PR head; Deliver updates the branch itself.
      expect(pushes[0]![lead + 2]).toMatch(/^--git-dir=/);
      expect(pushes[0]![lead + 3]).toMatch(/^--work-tree=/);
      expect(pushes[0]!.slice(lead + 4)).toEqual(["push", "--force", "origin", expect.stringMatching(/^HEAD:refs\/luna\/wip\/task\//)]);
      expect(pushOptions[0]?.timeoutMs).toBeGreaterThan(0);
      expect(pushOptions[0]?.signal).toBeInstanceOf(AbortSignal);
    });

    it("pushes once per tip: two slices committed on the same HEAD make one push", async () => {
      const pushed: string[][] = [];
      const hostExec = vi.fn(async (_cmd: string, args: string[]) => {
        if (args.includes("push")) pushed.push(args);
        return { code: 0, stdout: "", stderr: "" };
      });
      const twoOnOneTip = (run: SandboxRun) => {
        mkdirSync(join(run.runDir, "out"), { recursive: true });
        writeFileSync(join(run.runDir, "out", "ledger.json"), JSON.stringify({ schema: 1, slices: [1, 2].map((id) => ({ id, title: `s${id}`, status: "committed", commit: "same" })) }));
      };
      const result = await runAgent({ ...deps(fakeSandbox(output(), twoOnOneTip)), hostExec, watchEvery: 5 }, context("implementing"), "implementing");
      expect(result.outcome).toBe("pass");
      expect(pushed).toHaveLength(1);
    });

    it("never fails the stage on a failed push, and counts it", async () => {
      const hostExec = vi.fn(async () => ({ code: 1, stdout: "", stderr: "no remote" }));
      const sandbox = fakeSandbox(output(), killed);
      const result = await runAgent({ ...deps(sandbox), hostExec, watchEvery: 5, pushSleep: async () => {} }, context("implementing"), "implementing");
      expect(result.outcome).toBe("pass");
      expect((result.detail as { pushes: unknown }).pushes).toEqual({ attempted: 1, ok: 0 });
      // The first try and one retry after each of 1 s, 5 s and 25 s.
      expect(hostExec).toHaveBeenCalledTimes(4);
    });
  });
});
