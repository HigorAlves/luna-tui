import { RepoImageError } from "@application/sandbox/repo-images.ts";
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, mkdtempSync, realpathSync, renameSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, sep } from "node:path";

import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";

import { FACTORY_DEFAULTS, GUARD_RUN_ENDED, PACKS, StageInput, type StageOutput } from "@hardness/contracts";
import { NO_PROGRESS_SUGGESTION } from "@hardness/domain/build";
import { beforeEach, describe, expect, it, vi } from "vitest";

import { fixedCredentials } from "@hardness/testing/adapters/credentials";
import { CredentialWaitError, type Credentials, NoCredentialError } from "@application/shared/ports/credentials.ts";
import { envHash } from "@hardness/domain/shared";
import { machineGitDir } from "@hardness/testing/adapters/git";
import { gitPort, headCommit } from "@hardness/testing/adapters/git";
import { fsPort } from "@hardness/testing/adapters/fs";
import { processPort } from "@hardness/testing/adapters/process";
import { sandboxPort } from "@hardness/testing/adapters/docker";
import { HOST_GIT } from "@hardness/domain/shared";
import { ensureClone } from "@hardness/testing/adapters/git";
import { helperWorkspace } from "@hardness/testing/adapters/git";
import { DEFAULT_POLICY } from "@hardness/domain/projects";
import { PolicyStore } from "@application/projects/policy.ts";
import type { TaskRow } from "@hardness/domain/tasks";
import type { SandboxResult, SandboxRun } from "@application/shared/ports/sandbox.ts";
import { EgressUnsupportedError } from "@application/shared/ports/sandbox.ts";
import { RuntimeUnavailableError } from "@application/shared/ports/sandbox.ts";
import { SeccompUnavailableError } from "@application/shared/ports/sandbox.ts";
import type { SecretStore } from "@application/projects/secrets.ts";
import { noEconomy } from "@application/economy/economy.ts";
import { runSlots } from "../../run-slots.ts";
import { type AgentDeps, agentRunners, runAgent } from "../pack-runner.ts";
import type { StageContext } from "@application/shared/ports.ts";
import type { Graph, GraphStamp } from "@application/graph/graph.ts";
import { noTokenMcp, type Mcp } from "@application/agents/mcp.ts";
import { createMcp } from "@hardness/testing/adapters/mcp";
import { engineBudgetGate, gatedCredentials, runtimeKillSwitch } from "@application/agents/engine-gates.ts";

/** What the agent does in its own repository, in the folder's own .git (the one the machine made for it). */
const agent = (cwd: string, ...args: string[]) => execFileSync("git", ["-C", cwd, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", ...args], { encoding: "utf8" }).trim();

/** git in a repository of the user's, or, for a card's workspace, in the machine's repository for it (the agent's commits arrive there). */
const git = (cwd: string, ...args: string[]) =>
  execFileSync("git", [...(existsSync(machineGitDir(cwd)) ? ["--git-dir=" + machineGitDir(cwd), "--work-tree=" + cwd] : []), "-C", cwd, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", ...args], {
    encoding: "utf8",
  }).trim();

const output = (over: Partial<StageOutput> = {}): StageOutput => ({
  schema: 1,
  ok: true,
  outcome: "pass",
  summary: "did it",
  needsInput: null,
  requested: [],
  findings: [],
  artifacts: [],
  slices: { done: 0, total: 0 },
  commit: null,
  usage: { turns: 7, costUsd: 0.5, durationMs: 100, model: "m" },
  error: null,
  rateLimited: false,
  resetsAt: null,
  ...over,
});

let root: string;
let repo: string;
let stateDir: string;
let seen: SandboxRun | undefined;

/** A sandbox that does what the pack would: leaves files in /out and maybe in the worktree. */
function fakeSandbox(
  result: StageOutput | (() => StageOutput),
  act: (run: SandboxRun) => void = () => {},
  exitCode = 0,
): (run: SandboxRun) => Promise<SandboxResult> {
  return async (run) => {
    seen = run;
    const out = join(run.runDir, "out");
    mkdirSync(out, { recursive: true });
    // The factory's job in the container: the agent's commits leave as a bundle from the tip the run started at.
    const scratchHead = () => {
      try {
        return agent(run.worktree, "rev-parse", "HEAD");
      } catch {
        return null;
      }
    };
    const started = scratchHead();
    act(run);
    const ended = scratchHead();
    if (started && ended && ended !== started) {
      mkdirSync(join(out, "bundles"), { recursive: true });
      agent(run.worktree, "bundle", "create", join(out, "bundles", "1.bundle"), `${started}..HEAD`);
    }
    writeFileSync(join(out, "result.json"), JSON.stringify(typeof result === "function" ? result() : result));
    writeFileSync(
      join(out, "events.jsonl"),
      `${JSON.stringify({ at: "2026-01-01T00:00:00Z", kind: "slice_committed", payload: { id: 1 } })}\n`,
    );
    return { exitCode, timedOut: false, aborted: false, transcriptPath: join(run.runDir, "t.log") };
  };
}

function deps(sandbox: (run: SandboxRun) => Promise<SandboxResult>): AgentDeps {
  return {
    image: "img",
    qaImage: "qa-img",
    videoImage: "video-img",
    credentials: fixedCredentials({ ANTHROPIC_API_KEY: "x" }),
    worktreesDir: join(root, "worktrees"),
    stateDir,
    sandbox,
    git: gitPort,
    fs: fsPort,
    process: processPort,
    sandboxPort,
  };
}

/** The mounts a run has besides the worktree's own `.git` file. */
const extraMounts = (run: SandboxRun) => (run.mounts ?? []).filter((m) => m.container !== "/work/.git");

const runners = (sandbox: (run: SandboxRun) => Promise<SandboxResult>) => agentRunners(deps(sandbox));

const context = (stage: StageContext["stage"]): StageContext => ({
  task: {
    id: "11111111-2222-3333-4444-555555555555",
    title: "Fix it",
    description: "",
    criteria: ["works"],
    repoPath: repo,
    source: null,
    branch: null,
    worktreePath: null,
  } as unknown as TaskRow,
  stage,
  attempt: 1,
  runId: "run-1",
  approvals: [],
  signal: new AbortController().signal,
});

beforeEach(() => {
  root = realpathSync(mkdtempSync(join(tmpdir(), "agents-")));
  repo = join(root, "repo");
  stateDir = join(root, "state");
  seen = undefined;
  mkdirSync(repo);
  git(repo, "init", "-q", "-b", "main");
  writeFileSync(join(repo, "a.txt"), "a\n");
  git(repo, "add", "-A");
  git(repo, "commit", "-q", "-m", "init");
});

describe("agent stages through packs", () => {
  it("registers a runner for every pack dispatched unmodified; the rest are wrapped in bootstrap", () => {
    const r = runners(fakeSandbox(output()));
    expect(Object.keys(r).sort()).toEqual(["implementing", "triage"]);
  });

  it("sends a StageInput to a read-only sandbox and returns outcome, events, artifacts and usage", async () => {
    const run = runners(
      fakeSandbox(
        output({ artifacts: [{ kind: "report", path: "files/r.md", label: "r.md", sha256: "" }] }),
        (r) => {
          mkdirSync(join(r.runDir, "out", "files"), { recursive: true });
          writeFileSync(join(r.runDir, "out", "files", "r.md"), "hello");
        },
      ),
    );
    const result = await run.triage!(context("triage"));
    expect(StageInput.safeParse(seen?.input).success).toBe(true);
    expect(seen?.writable).toBe(false);
    expect(seen?.timeoutMs).toBe(300_000);
    expect(result.outcome).toBe("pass");
    expect(result.usage).toEqual({ turns: 7, costUsd: 0.5, tokens: null });
    expect(result.events?.map((e) => e.kind)).toEqual(["slice_committed"]);
    expect(result.artifacts).toHaveLength(1);
    expect(existsSync(result.artifacts![0]!.path)).toBe(true);
    expect(result.detail).toMatchObject({ brief: "did it" });
  });

  it("hands the sandbox the run's trace context as extra env, and nothing when there is none", async () => {
    const d = deps(fakeSandbox(output()));
    await runAgent(d, { ...context("triage"), traceEnv: { LMNR_SPAN_CONTEXT: "ctx" } }, "triage");
    expect(seen?.extraEnv).toEqual({ LMNR_SPAN_CONTEXT: "ctx" });
    await runAgent(d, context("triage"), "triage");
    expect(seen?.extraEnv).toEqual({});
  });

  it("runs e2e in the QA image and every other pack in the base image", async () => {
    const d = deps(fakeSandbox(output()));
    await runAgent(d, context("e2e"), "e2e");
    expect(seen?.image).toBe("qa-img");
    await runAgent(d, context("evidence"), "evidence");
    expect(seen?.image).toBe("img");
    await runAgent(d, context("triage"), "triage");
    expect(seen?.image).toBe("img");
  });

  it("runs recording in the video image (the QA image when there is none) and the other video packs in the base image", async () => {
    const d = deps(fakeSandbox(output()));
    await runAgent(d, context("evidence"), "recording");
    expect(seen?.image).toBe("video-img");
    await runAgent({ ...d, videoImage: undefined }, context("evidence"), "recording");
    expect(seen?.image).toBe("qa-img");
    for (const pack of ["video_script", "video_fix", "video_qa"] as const) {
      await runAgent(d, context("evidence"), pack);
      expect(seen?.image, pack).toBe("img");
    }
  });

  it("hands the recorder only the target the film is recorded against, never the whole luna.yaml list", async () => {
    const d = deps(fakeSandbox(output({})));
    const target = { name: "staging", baseUrl: "https://staging.example", credential: null };
    const video = { scenarios: [], record: null, pack: { summary: "s", howToVerify: "h", risk: null }, steps: [], chapters: [], target, narration: null, timeline: null, report: null, transcript: null, sheets: [], fixCards: [] };
    await runAgent(d, context("evidence"), "recording", { video });
    expect((seen?.input as { context: { qaTargets?: unknown } }).context.qaTargets).toEqual([target]);
    await runAgent(d, context("evidence"), "recording", { video: { ...video, target: null } });
    expect((seen?.input as { context: { qaTargets?: unknown } }).context.qaTargets).toEqual([]);
  });

  it("hands a video pack its VideoContext and mounts what the caller asks for, after the worktree's own mounts", async () => {
    const d = deps(fakeSandbox(output()));
    const video = { scenarios: [], record: null, pack: { summary: "s", howToVerify: "h", risk: null }, steps: [], chapters: [], target: null, narration: null, timeline: null, report: null, transcript: null, sheets: ["/evidence/sheets/beats_sheet.jpg"], fixCards: [] };
    const mounts = [{ host: join(root, "state", "runs", "run-1-video", "files", "video"), container: "/evidence", readOnly: true }];
    await runAgent(d, context("evidence"), "video_qa", { video, mounts });
    expect((seen?.input as { context: { video?: unknown } }).context.video).toEqual(video);
    expect(extraMounts(seen!)).toContainEqual(mounts[0]);
    await runAgent(d, context("evidence"), "triage", { video, mounts });
    expect((seen?.input as { context: { video?: unknown } }).context.video).toBeUndefined();
  });

  it.each([
    ["an escalated outcome (schema 2)", { schema: 2 as const, outcome: "escalated" as const }],
    ["a pass whose answer escalated (schema 1, runners before the escalated outcome)", { outcome: "pass" as const }],
  ])("reports %s as escalated, with the agent's reason and options", async (_, over) => {
    const answer = { kind: "escalated", summary: "stopped", reason: "needs a new dependency", options: ["add it", "drop it"] };
    const run = runners(fakeSandbox(output({ ...over, summary: "stopped", answer })));
    const result = await run.implementing!(context("implementing"));
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ reason: "needs a new dependency", options: ["add it", "drop it"], escalation: "other" });
  });

  it("leaves an escalated run's clone exactly as the agent left it, saves the uncommitted work on refs/luna/kept/<run>, and names the folder", async () => {
    const answer = { kind: "escalated", summary: "stopped", reason: "needs a new dependency", options: [] };
    const run = runners(fakeSandbox(output({ summary: "stopped", answer }), (r) => writeFileSync(join(r.worktree, "half.txt"), "half done\n")));
    const result = await run.implementing!(context("implementing"));
    expect(result.outcome).toBe("escalated");
    const path = seen!.worktree;
    expect(readFileSync(join(path, "half.txt"), "utf8")).toBe("half done\n");
    expect(git(path, "status", "--porcelain")).toBe("?? half.txt");
    expect(git(path, "show", "refs/luna/kept/run-1:half.txt")).toBe("half done");
    expect(result.detail).toMatchObject({ keptSandbox: { path, ref: "refs/luna/kept/run-1", keepHours: 24, until: expect.any(String) } });
    expect(existsSync(join(stateDir, "kept", "run-1.json"))).toBe(true);
  });

  it("still resets a failed run, which the next attempt starts over from", async () => {
    const run = runners(fakeSandbox(output({ outcome: "fail", ok: false } as never), (r) => writeFileSync(join(r.worktree, "half.txt"), "x\n")));
    await run.implementing!(context("implementing"));
    expect(existsSync(join(seen!.worktree, "half.txt"))).toBe(false);
  });

  it("sizes the container from the repository's sandbox section, two CPUs and four gigabytes without one", async () => {
    await runners(fakeSandbox(output())).triage!(context("triage"));
    expect(seen!.limits).toEqual({ cpu: 2, memoryGb: 4, pids: 1024, cacheTrust: "trusted" });
    const small = { ...deps(fakeSandbox(output())), policies: { for: async () => ({ ...DEFAULT_POLICY, factory: { ...FACTORY_DEFAULTS, sandbox: { ...FACTORY_DEFAULTS.sandbox, cpu: 2, memory_gb: 3 } } }) } as never };
    await agentRunners(small).triage!(context("triage"));
    expect(seen!.limits).toEqual({ cpu: 2, memoryGb: 3, pids: 1024, cacheTrust: "trusted" });
  });

  it("runs at the bounded size and the owner's seccomp profile, and leaves a note on the task for a capped size", async () => {
    const bounds = { notes: ["sandbox.cpu 16 is capped at 4 by the machine's sandbox policy (limits.max_cpu)"], egress: [], image: [], seccomp: "/etc/luna/seccomp.json", runtime: { default: "runc", untrusted: "runc" }, maxPids: 1024, splitCache: true, guard: { trusted: "log", untrusted: "log", blockSeverity: "high" } };
    const capped = { ...deps(fakeSandbox(output())), policies: { for: async () => ({ ...DEFAULT_POLICY, bounds, factory: { ...FACTORY_DEFAULTS, sandbox: { ...FACTORY_DEFAULTS.sandbox, cpu: 4, memory_gb: 4 } } }) } as never };
    const note = vi.fn(async () => {});
    await agentRunners(capped).triage!({ ...context("triage"), note });
    expect(seen!.limits).toEqual({ cpu: 4, memoryGb: 4, pids: 1024, cacheTrust: "trusted", seccomp: "/etc/luna/seccomp.json" });
    expect(note).toHaveBeenCalledWith(bounds.notes[0]);
  });

  describe("the stage guard", () => {
    const relay = { kind: "oauth" as const, placeholder: "sk-ant-oat01-luna-relay-ph", file: "/state/r/relay/anthropic", metaFile: "/state/r/relay/meta.json" };
    const relayed: Credentials = { check: async () => ({ available: true }), prepare: async () => ({ env: { CLAUDE_CODE_OAUTH_TOKEN: relay.placeholder }, mounts: [], relay, release: async () => {} }) };
    const guardBounds = (trusted: string, untrusted: string, severity = "high") => ({ notes: [], egress: [], image: [], seccomp: null, runtime: { default: "runc", untrusted: "runc" }, maxPids: 1024, splitCache: true, guard: { trusted, untrusted, blockSeverity: severity } });
    const guardedDeps = (bounds = guardBounds("log", "block", "critical"), over: Partial<AgentDeps> = {}): AgentDeps => ({ ...deps(fakeSandbox(output())), credentials: relayed, guardImage: "guard:dev", policies: { for: async () => ({ ...DEFAULT_POLICY, bounds }) } as never, ...over });
    const stranger = (ctx: StageContext): StageContext => ({ ...ctx, task: { ...ctx.task, id: `g-${Math.random()}`, source: { kind: "github", repo: "o/a", number: 9, url: "u", authorAssociation: "NONE" } } as unknown as TaskRow });

    it("gives an agent pack with access, on a relayed Claude credential, a guard in the mode its card's trust gets, with the run's own journal folder", async () => {
      await runAgent(guardedDeps(), context("triage"), "triage");
      expect(seen!.guard).toEqual({ mode: "log", blockSeverity: "critical", journalDir: join(stateDir, "runs", "run-1", "guard"), image: "guard:dev" });
      await runAgent(guardedDeps(), stranger(context("triage")), "triage");
      expect(seen!.guard).toMatchObject({ mode: "block", blockSeverity: "critical" });
    });

    it("gives none when the mode for that trust is off", async () => {
      await runAgent(guardedDeps(guardBounds("off", "block")), context("triage"), "triage");
      expect(seen!.guard).toBeUndefined();
      await runAgent(guardedDeps(guardBounds("off", "block")), stranger(context("triage")), "triage");
      expect(seen!.guard).toMatchObject({ mode: "block" });
    });

    it("gives none without a relay (another engine, or MACHINE_ENGINE_RELAY=off), for a pack with no access, or for a decision pack", async () => {
      await runAgent({ ...guardedDeps(), credentials: fixedCredentials({ ANTHROPIC_API_KEY: "x" }) }, context("triage"), "triage");
      expect(seen!.guard).toBeUndefined();
      await runAgent(guardedDeps(), context("triage"), "fact_propose");
      expect(PACKS.fact_propose.access.commands).toEqual([]);
      expect(seen!.guard).toBeUndefined();
    });

    describe("the judge", () => {
      const registered: Array<[string, string]> = [];
      const revoked: string[] = [];
      const judgeDeps = (available = true) => ({ port: 4319, available: async () => available, availableFor: async () => available, openRun: () => ({ review: async () => ({ verdict: "allow" as const, reason: "ok" }), close: () => {} }), register: (taskId: string, trust: string) => (registered.push([taskId, trust]), "tok-1"), revoke: (token: string) => void revoked.push(token) });
      const egressSeen: Array<Record<string, unknown>> = [];
      const egress = { for: async (request: Record<string, unknown>) => (egressSeen.push(request), { allow: [], allowPrivate: request.judgePort ? [`host.docker.internal:${request.judgePort}`] : [], proxyImage: "img" }) };
      beforeEach(() => {
        registered.length = 0;
        revoked.length = 0;
        egressSeen.length = 0;
      });

      it("asks the guard to use the machine's judge when a Jev credential is there: a key for the card and its trust, the URL, fail-closed for an untrusted card, the judge's port on the run's private list, and the key taken back when the run ends", async () => {
        await runAgent(guardedDeps(guardBounds("log", "block", "high"), { guardJudge: judgeDeps(), egress: egress as never }), stranger(context("triage")), "triage");
        expect(registered).toHaveLength(1);
        expect(registered[0]![1]).toBe("untrusted");
        expect(seen!.guard).toMatchObject({ mode: "block", blockSeverity: "high", judge: { url: "http://host.docker.internal:4319/v1", failClosed: true, token: "tok-1" } });
        expect(egressSeen[0]!.judgePort).toBe(4319);
        seen!.guard!.judge!.revoke();
        expect(revoked).toContain("tok-1");
        await runAgent(guardedDeps(guardBounds("log", "block", "high"), { guardJudge: judgeDeps(), egress: egress as never }), context("triage"), "triage");
        expect(seen!.guard).toMatchObject({ mode: "log", judge: { failClosed: false } });
      });

      it("starts the guard with no judge, and registers no key, when there is no Jev credential; an untrusted card's block severity then drops from high to medium, and nothing else changes", async () => {
        const without = (bounds: ReturnType<typeof guardBounds>, ctx: StageContext) => runAgent(guardedDeps(bounds, { guardJudge: judgeDeps(false), egress: egress as never }), ctx, "triage");
        await without(guardBounds("log", "block", "high"), stranger(context("triage")));
        expect(seen!.guard).toMatchObject({ mode: "block", blockSeverity: "medium" });
        expect(seen!.guard).not.toHaveProperty("judge");
        expect(egressSeen[0]).not.toHaveProperty("judgePort");
        expect(registered).toEqual([]);
        await without(guardBounds("log", "block", "critical"), stranger(context("triage")));
        expect(seen!.guard).toMatchObject({ blockSeverity: "critical" });
        await without(guardBounds("log", "block", "high"), context("triage"));
        expect(seen!.guard).toMatchObject({ mode: "log", blockSeverity: "high" });
        // No judge listener at all (a machine that cannot serve one): the same.
        await runAgent(guardedDeps(guardBounds("log", "block", "high")), stranger(context("triage")), "triage");
        expect(seen!.guard).toMatchObject({ blockSeverity: "medium" });
      });

      it("revokes the key when the sandbox throws", async () => {
        const failing = { ...guardedDeps(guardBounds("log", "block", "high"), { guardJudge: judgeDeps(), egress: egress as never }), sandbox: async () => Promise.reject(new Error("boom")) };
        await expect(runAgent(failing, stranger(context("triage")), "triage")).rejects.toThrow("boom");
        expect(revoked).toEqual(["tok-1"]);
      });
    });

    it("gives none when the machine has no guard image to name", async () => {
      await runAgent(guardedDeps(undefined, { guardImage: undefined as never }), context("triage"), "triage");
      expect(seen!.guard).toBeUndefined();
    });

    it("keeps the guard on a resumed run, which re-attaches to the one it started with", async () => {
      await runAgent(guardedDeps(), { ...context("triage"), resume: { container: "hardness-x", inputCommit: null, engine: "claude:opus" as const } }, "triage");
      expect(seen!.attach).toBe(true);
      expect(seen!.guard).toMatchObject({ mode: "log", journalDir: join(stateDir, "runs", "run-1", "guard") });
    });
  });

  describe("a card from outside the repository's people", () => {
    const stranger = (ctx: StageContext, authorAssociation = "NONE"): StageContext => ({ ...ctx, task: { ...ctx.task, id: `stranger-${authorAssociation}-${Math.random()}`, source: { kind: "github", repo: "o/a", number: 9, url: "u", authorAssociation } } as unknown as TaskRow });
    const bounds = { notes: [], egress: [], image: [], seccomp: null, runtime: { default: "runc", untrusted: "runsc" }, maxPids: 300, splitCache: true, guard: { trusted: "log", untrusted: "log", blockSeverity: "high" } };
    const withBounds = (over = {}) => ({ ...deps(fakeSandbox(output())), policies: { for: async () => ({ ...DEFAULT_POLICY, bounds: { ...bounds, ...over } }) } as never });

    it("gets its own cache volume and the policy's runtime, and says so on the task once", async () => {
      const note = vi.fn(async (_text: string) => {});
      const runner = agentRunners(withBounds());
      const ctx = { ...stranger(context("triage")), note };
      await runner.triage!(ctx);
      expect(seen!.cacheVolume).toBe("hardness-cache-repo-untrusted");
      expect(seen!.limits).toMatchObject({ runtime: "runsc", pids: 300, cacheTrust: "untrusted" });
      await runner.triage!(ctx);
      expect(note.mock.calls.filter(([text]) => String(text).includes("runs untrusted"))).toEqual([["This card runs untrusted (its GitHub author is not an owner, member or collaborator): its own cache volume and the runsc container runtime."]]);
    });

    it("names the untrusted origin of a split child in its note", async () => {
      const note = vi.fn(async (_text: string) => {});
      const runner = agentRunners(withBounds());
      const base = context("triage");
      const ctx = { ...base, task: { ...base.task, id: `child-${Math.random()}`, source: { kind: "luna", by: "person", untrustedOrigin: true } } as unknown as TaskRow, note };
      await runner.triage!(ctx);
      expect(note.mock.calls.filter(([text]) => String(text).includes("runs untrusted"))).toEqual([["This card runs untrusted (it was made from a card that runs untrusted): its own cache volume and the runsc container runtime."]]);
    });

    it("keeps the shared cache when the policy does not split, and a trusted card keeps runc", async () => {
      await agentRunners(withBounds({ splitCache: false })).triage!(stranger(context("triage")));
      expect(seen!.cacheVolume).toBe("hardness-cache-repo");
      await agentRunners(withBounds()).triage!(stranger(context("triage"), "MEMBER"));
      expect(seen!.cacheVolume).toBe("hardness-cache-repo");
      expect(seen!.limits).not.toHaveProperty("runtime");
    });
  });

  it("carries the agent's typed escalation reason, and reads one off the enum as other", async () => {
    const answer = { kind: "escalated", summary: "stopped", reason: "the plan names a module that does not exist", options: [], escalation: "plan_wrong" };
    const wrong = await runners(fakeSandbox(output({ schema: 2 as const, outcome: "escalated" as const, summary: "stopped", answer }))).implementing!(context("implementing"));
    expect(wrong.detail).toMatchObject({ escalation: "plan_wrong" });
    const off = await runners(fakeSandbox(output({ schema: 2 as const, outcome: "escalated" as const, summary: "stopped", answer: { ...answer, escalation: "gremlins" } }))).implementing!(context("implementing"));
    expect(off.detail).toMatchObject({ escalation: "other" });
  });

  it("refuses to write on a branch the pipeline does not own, whatever the task row says", async () => {
    const sandbox = vi.fn(fakeSandbox(output()));
    const tampered = { ...context("implementing"), task: { ...context("implementing").task, branch: "main", worktreePath: repo } };
    const result = await runners(sandbox).implementing!(tampered);
    expect(result).toMatchObject({ outcome: "fail", detail: { error: "refusing to run implementing on branch main: the pipeline only writes task/* branches (or the branch it named for a Jira-linked task)" } });
    expect(sandbox).not.toHaveBeenCalled();
    // A read-only pack is refused too: a folder that is not a card's workspace (the repository's own checkout) is nobody's to run in.
    const read = await runners(sandbox).triage!({ ...tampered, stage: "triage" });
    expect(read).toMatchObject({ outcome: "fail", detail: { error: expect.stringContaining("not a card's workspace") } });
    expect(sandbox).not.toHaveBeenCalled();
  });

  it("keeps a linked task on the branch it already works on, even after Jira renamed the issue type", async () => {
    // The first run named bug/PLAT-123; the issue is a Story now, so the pattern would say story/PLAT-123.
    const linked = {
      ...context("implementing"),
      task: {
        ...context("implementing").task,
        branch: "bug/PLAT-123",
        worktreePath: join(root, "worktrees", "repo", "bug-PLAT-123"),
        jira: { key: "PLAT-123", url: "u", issueType: "Story", status: null, priority: null, dueAt: null, syncedAt: null, blocked: null },
      },
    };
    const result = await runners(fakeSandbox(output())).implementing!(linked);
    expect(result.outcome).toBe("pass");
    expect(result.workspace).toEqual({ branch: "bug/PLAT-123", worktreePath: linked.task.worktreePath });
    expect(seen!.worktree).toBe(linked.task.worktreePath);
    expect(git(seen!.worktree, "branch", "--show-current")).toBe("bug/PLAT-123");
    // A persisted branch that is none of the pipeline's is still refused.
    const main = { ...linked, task: { ...linked.task, branch: "main", worktreePath: repo } };
    expect(await runners(fakeSandbox(output())).implementing!(main)).toMatchObject({ outcome: "fail", detail: { error: expect.stringContaining("refusing to run implementing on branch main") } });
  });

  describe("the code graph", () => {
    const stamp: GraphStamp = { schema: 1, commit: "c".repeat(40), builtAt: "2026-11-04T10:00:00Z", nodes: 3, edges: 2, communities: 1, graphify: "0.9.34" };
    const graphOf = (has: boolean, fresh = true): Graph => ({
      stampOf: async () => (has ? stamp : null),
      currentDir: () => (has ? "/state/graphs/repo/current" : null),
      build: async () => stamp,
      isFresh: async () => fresh,
      recordMisses: async () => {},
      locate: async () => null,
      impact: async () => null,
      owners: async () => null,
    });
    const withGraph = (graph: Graph, ensure?: (repo: string) => void) => agentRunners({ ...deps(fakeSandbox(output())), graph, ensureGraph: ensure });

    it("mounts the repo's current graph read-only at /graph, points LUNA_GRAPH at it and says how fresh it is", async () => {
      await withGraph(graphOf(true)).triage!(context("triage"));
      expect(extraMounts(seen!)).toEqual([{ host: "/state/graphs/repo/current", container: "/graph", readOnly: true }]);
      expect(seen!.extraEnv).toMatchObject({ LUNA_GRAPH: "/graph/graphify-out/graph.json" });
      expect((seen!.input as unknown as StageInput).context.graph).toEqual({ path: "/graph/graphify-out/graph.json", commit: stamp.commit, builtAt: stamp.builtAt, fresh: true });
    });

    it("marks a graph older than the base commit stale", async () => {
      await withGraph(graphOf(true, false)).triage!(context("triage"));
      expect((seen!.input as unknown as StageInput).context.graph).toMatchObject({ fresh: false });
    });

    it("mounts nothing and says so when the repo has no graph, and asks for a first build", async () => {
      const ensured: string[] = [];
      await withGraph(graphOf(false), (repo) => ensured.push(repo)).triage!(context("triage"));
      expect(extraMounts(seen!)).toEqual([]);
      expect(seen!.extraEnv?.LUNA_GRAPH).toBeUndefined();
      expect((seen!.input as unknown as StageInput).context.graph).toBeNull();
      expect(ensured).toEqual([repo]);
    });

    it("leaves the graph out when the repo's luna.yaml turns it off", async () => {
      writeFileSync(join(repo, "luna.yaml"), "policy:\n  graph: off\n");
      await withGraph(graphOf(true)).triage!(context("triage"));
      expect(extraMounts(seen!)).toEqual([]);
      expect((seen!.input as unknown as StageInput).context.graph).toBeNull();
    });
  });

  it("runs a new card in its own clone: the repository's git dir is not mounted and its branches stay as they were", async () => {
    const refs = () => execFileSync("git", ["-C", repo, "for-each-ref"], { encoding: "utf8" });
    const before = refs();
    await runners(fakeSandbox(output())).implementing!(context("implementing"));
    expect(seen!.writable).toBe(true);
    expect(statSync(join(seen!.worktree, ".git")).isDirectory()).toBe(true);
    expect(seen!.gitDir).toBeNull();
    expect(seen!.mounts).not.toContainEqual(expect.objectContaining({ container: "/work/.git" }));
    expect(execFileSync("git", ["-C", repo, "worktree", "list"], { encoding: "utf8" }).trim().split("\n")).toHaveLength(1);
    expect(refs()).toBe(before);
  });

  it("moves a card still on a linked worktree to a workspace of its own before its next run, read-only or not, work and commits kept, and mounts no git dir", async () => {
    const path = join(root, "worktrees", "repo", "task-linked");
    execFileSync("git", ["-C", repo, "worktree", "add", "-q", "-b", "task/linked", path]);
    writeFileSync(join(path, "wip.txt"), "uncommitted\n");
    const linked = (stage: StageContext["stage"]) => ({ ...context(stage), task: { ...context(stage).task, branch: "task/linked", worktreePath: path } }) as StageContext;
    let carried = "";
    await runners(fakeSandbox(output(), (run) => void (carried = readFileSync(join(run.worktree, "wip.txt"), "utf8")))).triage!(linked("triage"));
    expect(carried).toBe("uncommitted\n");
    expect(seen!.gitDir).toBeNull();
    expect(seen!.mounts).not.toContainEqual(expect.objectContaining({ container: "/work/.git" }));
    expect(existsSync(machineGitDir(path))).toBe(true);
    expect(execFileSync("git", ["-C", repo, "worktree", "list"], { encoding: "utf8" })).not.toContain("task-linked");
    expect(git(path, "rev-parse", "--abbrev-ref", "HEAD")).toBe("task/linked");
  });

  it("gives the sandbox the repo's cache volume, so a retry or the next task of the repo installs warm", async () => {
    await runners(fakeSandbox(output())).triage!(context("triage"));
    expect(seen!.cacheVolume).toBe("hardness-cache-repo");
  });

  it("hands triage the record fields its last answer left out as context.triage.missing (FI-002, MS-005)", async () => {
    await runners(fakeSandbox(output())).triage!({ ...context("triage"), triageMissing: ["`summary`"] });
    expect((seen?.input as StageInput).context.triage).toEqual({ missing: ["`summary`"] });
  });

  it("keeps triage's outcome, record and reply on the stage detail, and defaults the outcome to plan", async () => {
    const record = { kind: "question", goal: "answer how to run the board", size: "tiny", urgency: "normal", risk: "none", reason: "asks how, changes nothing" };
    const conversation = { kind: "brief", summary: "s", outcome: "conversation", record, reply: "Use `pnpm dev`." };
    const talked = await runners(fakeSandbox(output({ answer: conversation }))).triage!(context("triage"));
    expect(talked.detail).toMatchObject({ outcome: "conversation", record, reply: "Use `pnpm dev`.", brief: "s" });
    const archived = await runners(fakeSandbox(output({ answer: { kind: "brief", summary: "s", outcome: "archive", archiveReason: "duplicate" } }))).triage!(context("triage"));
    expect(archived.detail).toMatchObject({ outcome: "archive", archiveReason: "duplicate" });
    const bare = await runners(fakeSandbox(output({ answer: { kind: "brief", summary: "s", criteria: ["c"] } }))).triage!(context("triage"));
    expect(bare.detail).toMatchObject({ outcome: "plan", criteria: ["c"] });
    expect(bare.detail).not.toHaveProperty("assumptions");
    expect(bare.detail).not.toHaveProperty("confidence");
  });

  it("reads a council member's answer: the summary and the findings ride on the detail", async () => {
    const finding = { path: "plan", line: 1, severity: "security", title: "No auth", body: "Anyone can export.", confidence: 0.9 };
    const heard = await runAgent(deps(fakeSandbox(output({ answer: { summary: "one gap", findings: [finding] } }))), context("test_design"), "council_security");
    expect(heard.outcome).toBe("pass");
    expect(heard.detail).toMatchObject({ summary: "one gap", findings: [finding] });
  });

  it("tells the machine a council member's container, and the question council's, since a sub-run's own `started` is withheld", async () => {
    for (const [pack, state] of [["council_security", "test_design"], ["council_second", "test_design"], ["question_council", "triage"]] as const) {
      const subStarted = vi.fn(async (_facts: { container: string }) => {});
      await runAgent(deps(fakeSandbox(output({ answer: { summary: "s", findings: [], answers: [] } }))), { ...context(state), subStarted }, pack);
      expect(subStarted, pack).toHaveBeenCalledTimes(1);
      expect(subStarted.mock.calls[0]![0].container, pack).toMatch(/^hardness-[0-9a-f]{8}-/);
      expect(seen!.name).toBe(subStarted.mock.calls[0]![0].container);
    }
  });

  it("does not report a sub-run container for a pack that is a stage of its own, or for a re-attached council run", async () => {
    const subStarted = vi.fn(async (_facts: { container: string }) => {});
    await runAgent(deps(fakeSandbox(output())), { ...context("triage"), subStarted }, "triage");
    expect(subStarted).not.toHaveBeenCalled();
    await runAgent(deps(fakeSandbox(output({ answer: { answers: [] } }))), { ...context("triage"), subStarted, resume: { container: "hardness-abcd1234-question-council-1", inputCommit: null } }, "question_council");
    expect(subStarted).not.toHaveBeenCalled();
  });

  it("reads the question council's answer: the answers ride on the detail", async () => {
    const answers = [{ id: "q1", answer: "pnpm", confidence: 0.9, evidence: ["package.json:3"] }, { id: "q2", answer: null, confidence: 0, evidence: [] }];
    const heard = await runAgent(deps(fakeSandbox(output({ answer: { answers } }))), context("triage"), "question_council");
    expect(heard.outcome).toBe("pass");
    expect(heard.detail).toMatchObject({ answers });
  });

  it("answers the question council's card_search from the task's own repository, as triage's is", async () => {
    const asked: Array<{ repoPath: string; query: string }> = [];
    const cards = { search: async (q: { repoPath: string; query: string }) => (asked.push(q), [{ id: "c1", title: "Export CSV", state: "triage" }]) };
    const inner = fakeSandbox(output({ answer: { answers: [] } }));
    let answer: unknown = null;
    const sandbox = async (run: SandboxRun) => {
      run.onStarted?.("c1");
      const checks = join(run.runDir, "out", "checks");
      mkdirSync(checks, { recursive: true });
      writeFileSync(join(checks, "card-search-request.json"), JSON.stringify({ query: "csv export", repoPath: "/some/other/repo" }));
      for (let i = 0; i < 200 && !existsSync(join(checks, "card-search.json")); i++) await new Promise((r) => setTimeout(r, 10));
      answer = existsSync(join(checks, "card-search.json")) ? JSON.parse(readFileSync(join(checks, "card-search.json"), "utf8")) : null;
      return inner(run);
    };
    const d = { ...deps(sandbox), cards: cards as never, watchEvery: 5 };
    await runAgent(d, context("triage"), "question_council");
    expect(asked).toEqual([expect.objectContaining({ query: "csv export", repoPath: context("triage").task.repoPath })]);
    expect(answer).toMatchObject({ verdict: "ok", cards: [{ id: "c1" }] });
  });

  it("reads the v2.2 plan answer: steps become the slices Build reads (files are the touchpoints) and ride along with out of scope, migration and flags", async () => {
    const answer = {
      kind: "done", summary: "s", brief: "b", criteria: ["c1"], assumptions: [], rollback: "revert", outOfScope: ["refunds"], migration: "add a column", flags: ["f1"],
      steps: [{ description: "Cap a coupon", files: ["src/cart.ts", { path: "src/cap.ts", new: true }], done_when: ["c1 holds"], est_loc: 30 }],
    };
    const result = await runAgent(deps(fakeSandbox(output({ answer }))), { ...context("test_design"), runId: "r1-plan" }, "plan", {});
    expect(result.detail).toMatchObject({
      slices: [{ title: "Cap a coupon", est_loc: 30, touchpoints: ["src/cart.ts", "src/cap.ts"], acceptance: ["c1 holds"] }],
      steps: [{ description: "Cap a coupon", files: ["src/cart.ts", "src/cap.ts"], new_files: ["src/cap.ts"], done_when: ["c1 holds"] }],
      outOfScope: ["refunds"], migration: "add a column", flags: ["f1"],
    });
    // A v1 answer (slices only) has no steps, and its slices pass through.
    const v1 = await runAgent(deps(fakeSandbox(output({ answer: { kind: "done", summary: "s", slices: [{ title: "s1", est_loc: 5, touchpoints: ["a.ts"], acceptance: ["ok"] }] } }))), { ...context("test_design"), runId: "r1-plan" }, "plan", {});
    expect(v1.detail).toMatchObject({ slices: [{ title: "s1", touchpoints: ["a.ts"] }] });
    expect(v1.detail).not.toHaveProperty("steps");
    expect(v1.detail).not.toHaveProperty("migration");
  });

  it("stores the designer's v2 scenarios as cases (S ids, the criterion's text by its id, the round as version) and a v1 answer's cases as they are", async () => {
    const plan = { record: null, brief: "", criteria: ["A coupon applies once", "An expired coupon is refused"], assumptions: [], slices: [], round: 2 };
    const scenarios = [
      { criterion_ref: "C2", type: "failure", given: "an expired coupon", when: "it is applied", then: "the cart shows the expiry error", layer: "integration" },
      { criterion_ref: "C1", type: "happy", given: "a cart", when: "applied twice", then: "the discount counts once", data_needs: ["a coupon"], layer: "unit" },
    ];
    const result = await runAgent(deps(fakeSandbox(output({ answer: { kind: "done", summary: "s", scenarios } }))), { ...context("test_design"), runId: "r1-tests-2" }, "test_design", { plan });
    expect(result.detail?.cases).toEqual([
      expect.objectContaining({ id: "S1", title: "the cart shows the expiry error", criterion: "An expired coupon is refused", criterion_ref: "C2", type: "failure", layer: "integration", version: 2 }),
      expect.objectContaining({ id: "S2", title: "the discount counts once", criterion: "A coupon applies once", criterion_ref: "C1", data_needs: ["a coupon"], given: "a cart", when: "applied twice", then: "the discount counts once" }),
    ]);
    const v1 = [{ title: "t", criterion: "A coupon applies once", approach: "run it" }];
    const old = await runAgent(deps(fakeSandbox(output({ answer: { kind: "done", summary: "s", cases: v1 } }))), { ...context("test_design"), runId: "r1-tests-1" }, "test_design", { plan });
    expect(old.detail?.cases).toEqual(v1);
  });

  it("keeps, in a narrow test change, which locked scenario each answered scenario replaces, in the answer's order", async () => {
    const plan = { record: null, brief: "", criteria: ["A coupon applies once"], assumptions: [], slices: [], round: 1 };
    const scenarios = [
      { criterion_ref: "C1", type: "happy", given: "a cart", when: "applied twice", then: "the discount counts once", layer: "unit", replaces: "S4" },
      { criterion_ref: "C1", type: "edge", given: "a cart", when: "applied thrice", then: "the discount still counts once", layer: "unit" },
    ];
    const result = await runAgent(deps(fakeSandbox(output({ answer: { kind: "done", summary: "s", scenarios } }))), { ...context("test_design"), runId: "r1-tests-1" }, "test_design", { plan });
    expect(result.detail?.replaces).toEqual(["S4", null]);
  });

  it("reads a narrow change's criterion refs by the stored ids the designer was shown, not by position, after a gate edit removed C2 (FT-010)", async () => {
    const plan = { record: null, brief: "", criteria: ["A coupon applies once", "An expired coupon is refused"], criteria_ids: [{ id: "C1", text: "A coupon applies once" }, { id: "C3", text: "An expired coupon is refused" }], assumptions: [], slices: [], round: 1 };
    const scenarios = [{ criterion_ref: "C3", type: "failure", given: "an expired coupon", when: "it is applied", then: "the cart shows the expiry error", layer: "unit", replaces: "S2" }];
    const result = await runAgent(deps(fakeSandbox(output({ answer: { kind: "done", summary: "s", scenarios } }))), { ...context("test_design"), runId: "r1-tests-1" }, "test_design", { plan });
    expect(result.detail?.cases).toEqual([expect.objectContaining({ criterion_ref: "C3", criterion: "An expired coupon is refused" })]);
  });

  it("flattens and caps what the planner says it changed before it is stored on the gate: one line, no markup, no mention, no issue reference", async () => {
    const answer = { kind: "done", summary: "s", brief: "b", criteria: ["c"], slices: [{ title: "s", est_loc: 1, touchpoints: ["a.ts"], acceptance: ["c"] }], changed: `dropped x\n<img src=x> @everyone closes #12 [t](https://evil.example) ${"w".repeat(2000)}` };
    const result = await runAgent(deps(fakeSandbox(output({ answer }))), { ...context("test_design"), runId: "r1-plan" }, "plan", {});
    const changed = String(result.detail?.changed);
    expect(changed.length).toBeLessThanOrEqual(1000);
    expect(changed).not.toMatch(/\n|<img|@everyone|#12|\]\(/);
    expect(changed.startsWith("dropped x")).toBe(true);
  });

  it("runs the plan pack in the test_design state: its own pack and limits in the input, its own container, the plan under review in context", async () => {
    const plan = { record: null, brief: "b", criteria: ["c"], assumptions: [], slices: [], round: 2, gaps: ["c"] };
    const answer = { kind: "done", summary: "s", brief: "the brief", criteria: ["c1"], assumptions: ["a1"], slices: [{ title: "s1", est_loc: 5, touchpoints: ["a.ts"], acceptance: ["ok"] }], rollback: "revert" };
    const result = await runAgent(deps(fakeSandbox(output({ answer }))), { ...context("test_design"), runId: "r1-plan" }, "plan", { plan });
    const input = seen!.input as unknown as StageInput;
    expect(input).toMatchObject({ stage: "test_design", pack: "plan", context: { plan }, plan: { brief: "b" } });
    expect(input.limits.maxTurns).toBe(60);
    expect(seen!.name).toMatch(/-plan-1$/);
    expect(seen!.runDir).toMatch(/runs\/r1-plan$/);
    expect(result.detail).toMatchObject({ brief: "the brief", criteria: ["c1"], assumptions: ["a1"], rollback: "revert", slices: [{ title: "s1" }] });
    expect(result.detail).not.toHaveProperty("outcome");
  });

  it("keeps the test cases test_design answered, for the test check", async () => {
    const cases = [{ title: "rejects a bad password", criterion: "works", approach: "run a.test.ts, confirm it rejects" }];
    const result = await runAgent(deps(fakeSandbox(output({ answer: { kind: "done", summary: "s", cases } }))), context("test_design"), "test_design");
    expect(result.detail).toMatchObject({ summary: "did it", cases });
    expect(result.detail).not.toHaveProperty("tests");
  });

  it("keeps test_design's cases away from implementing when the repo's settings hold them out", async () => {
    writeFileSync(join(repo, "luna.yaml"), "policy:\n  holdout_cases: true\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "policy");
    const cases = [{ title: "t", criterion: null, approach: "run a.test.ts" }];
    const approvals = [
      { kind: "awaiting_test_check", requested: { cases }, decision: "approved", reason: null, response: null },
    ] as never;
    // A store of its own: the repo's file is imported the first time it is seen, and the shared one saw the repo without it.
    const run = agentRunners({ ...deps(fakeSandbox(output())), policies: new PolicyStore() });
    await run.implementing!({ ...context("implementing"), approvals });
    expect((seen!.input as unknown as StageInput).context.testCases).toEqual([]);
  });

  describe("the slice ledger of a Build run", () => {
    const slice = (title: string) => ({ title, est_loc: 5, touchpoints: ["a.ts"], acceptance: ["ok"] });
    const planned = (...titles: string[]) => ({ ...context("implementing"), approvals: [{ id: "ap1", kind: "awaiting_approval", decision: "approved", requested: { brief: "b", criteria: [], assumptions: [], slices: titles.map(slice) } } as unknown as StageContext["approvals"][number]] });
    const earlier = { schema: 1 as const, slices: [{ id: 1, title: "old A", status: "committed" as const, commit: "a".repeat(40) }, { id: 2, title: "old B", status: "pending" as const, commit: null }] };
    const withHistory = (ledger: typeof earlier | null, runs: Array<{ stage: string }>) => ({ ...deps(fakeSandbox(output())), history: async () => ({ ledger, runs: runs.map((r) => ({ stage: r.stage, attempt: 1, outcome: "pass", turns: 1, costUsd: 0, engine: null, durationMs: 1 })) }) }) as unknown as AgentDeps;

    it("is rebuilt from the plan when the card has run Build before and its ledger is gone: every slice pending, numbered from 1", async () => {
      await runAgent(withHistory(null, [{ stage: "implementing" }]), planned("Add export", "Wire the button"), "implementing");
      expect((seen!.input as unknown as StageInput).context.ledger?.slices.map((s) => [s.id, s.title, s.status])).toEqual([[1, "Add export", "pending"], [2, "Wire the button", "pending"]]);
    });

    it("is renumbered for a re-planned card: a slice the plan still has by title keeps its commit while the commit is on the branch, the rest start over", async () => {
      const reachable = { ...earlier, slices: [{ id: 5, title: "Add export", status: "committed" as const, commit: "a".repeat(40) }] };
      await runAgent(withHistory(reachable, [{ stage: "implementing" }]), planned("Schema", "Add export"), "implementing");
      // The commit is not in this test's repository, so it is not trusted: pending again, numbered for the new plan.
      expect((seen!.input as unknown as StageInput).context.ledger?.slices.map((s) => [s.id, s.status, s.commit])).toEqual([[1, "pending", null], [2, "pending", null]]);
    });

    it("is built from the plan on the card's first Build run too, so slice_list returns it at once", async () => {
      await runAgent(withHistory(null, []), planned("Add export", "Wire the button"), "implementing");
      expect((seen!.input as unknown as StageInput).context.ledger?.slices.map((s) => [s.id, s.title, s.status, s.commit])).toEqual([[1, "Add export", "pending", null], [2, "Wire the button", "pending", null]]);
    });

    it("is built even when the machine has no record of the card", async () => {
      await runAgent(deps(fakeSandbox(output())), planned("Add export"), "implementing");
      expect((seen!.input as unknown as StageInput).context.ledger?.slices.map((s) => [s.id, s.status])).toEqual([[1, "pending"]]);
    });

    it("is not built for a task with no plan: a PR task seeds its own", async () => {
      await runAgent(withHistory(null, []), context("implementing"), "implementing");
      expect((seen!.input as unknown as StageInput).context.ledger).toBeUndefined();
    });

    it("starts a PR task's new round on new findings from an empty ledger, and keeps one with a slice not yet committed (FB-005)", async () => {
      const finding = { severity: "blocker", category: "correctness", path: "a.ts", line: 1, title: "CI is red", body: "b", confidence: 0.9 };
      const pr = { ...context("implementing"), priorFindings: [finding] } as unknown as StageContext;
      const done = { schema: 1 as const, slices: [{ id: 1, title: "old fix", status: "committed" as const, commit: "a".repeat(40) }] };
      await runAgent(withHistory(done, [{ stage: "implementing" }]), pr, "implementing");
      expect((seen!.input as unknown as StageInput).context.ledger).toBeUndefined();
      await runAgent(withHistory(earlier, [{ stage: "implementing" }]), pr, "implementing");
      expect((seen!.input as unknown as StageInput).context.ledger?.slices).toHaveLength(2);
    });
  });

  it("hands implementing the repo's checks from its luna.yaml", async () => {
    writeFileSync(join(repo, "luna.yaml"), "checks:\n  - name: board tests\n    run: cargo test\n    cwd: board\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "config");
    const run = runners(fakeSandbox(output()));
    await run.implementing!(context("implementing"));
    expect((seen!.input as unknown as StageInput).context.checks).toEqual([{ name: "board tests", run: "cargo test", cwd: "board" }]);
  });

  describe("test design with no checks in luna.yaml", () => {
    const plan = { record: null, brief: "", criteria: ["A criterion"], assumptions: [], slices: [], round: 1 };
    const manifest = () => {
      writeFileSync(join(repo, "package.json"), JSON.stringify({ scripts: { test: "vitest run", lint: "eslint ." } }));
      git(repo, "add", "-A");
      git(repo, "commit", "-q", "-m", "manifest");
    };
    it.each(["test_design", "test_design_fast"] as const)("hands %s the checks the machine detected in the worktree", async (pack) => {
      manifest();
      // Both packs run in the test_design state: the fast lane is a pack, not a state.
      await runAgent(deps(fakeSandbox(output())), context("test_design"), pack, { plan });
      expect((seen!.input as unknown as StageInput).context.checks).toEqual([{ name: "test", run: "npm run test" }, { name: "lint", run: "npm run lint" }]);
    });
    it("keeps the checks luna.yaml declares", async () => {
      manifest();
      writeFileSync(join(repo, "luna.yaml"), "checks:\n  - name: board tests\n    run: cargo test\n    cwd: board\n");
      git(repo, "add", "-A");
      git(repo, "commit", "-q", "-m", "config");
      await runAgent(deps(fakeSandbox(output())), context("test_design"), "test_design", { plan });
      expect((seen!.input as unknown as StageInput).context.checks).toEqual([{ name: "board tests", run: "cargo test", cwd: "board" }]);
    });
  });

  it("lists a CI finding's reproduce check with the repo's own, for Build only", async () => {
    writeFileSync(join(repo, "luna.yaml"), "checks:\n  - name: board tests\n    run: cargo test\n    cwd: board\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "config");
    const reproduceChecks = [{ name: "ci: lint", run: "pnpm lint --max-warnings 0", cwd: "packages/api", minutes: 0.001 }];
    await runAgent(deps(fakeSandbox(output())), context("implementing"), "implementing", { reproduceChecks });
    expect((seen!.input as unknown as StageInput).context.checks).toEqual([{ name: "board tests", run: "cargo test", cwd: "board" }, { name: "ci: lint", run: "pnpm lint --max-warnings 0", cwd: "packages/api", minutes: 0.001 }]);
    await runAgent(deps(fakeSandbox(output())), context("verifying"), "verifying", { reproduceChecks });
    expect((seen!.input as unknown as StageInput).context.checks).toEqual([{ name: "board tests", run: "cargo test", cwd: "board" }]);
  });

  it("hands the run what the economy gives it, and nothing when there is none", async () => {
    const guard = { mode: "record" as const, judge: true, envelope: null, judgeConfidence: 0.8, redirects: 1, backstopMult: 1.5 };
    const asked: unknown[][] = [];
    const economy = { ...noEconomy(), inputFor: async (...args: unknown[]) => (asked.push(args), { guard }) };
    await runAgent({ ...deps(fakeSandbox(output())), economy }, context("implementing"), "implementing");
    expect((seen!.input as unknown as StageInput).context.economy).toEqual({ guard });
    expect(asked[0]![0]).toBe(repo);
    expect(asked[0]![1]).toBe("implementing");
    expect(asked[0]![2]).toMatchObject({ loop_guard: "on" });
    await runAgent({ ...deps(fakeSandbox(output())), economy: noEconomy() }, context("implementing"), "implementing");
    expect("economy" in (seen!.input as unknown as StageInput).context).toBe(false);
    await runAgent(deps(fakeSandbox(output())), context("implementing"), "implementing");
    expect("economy" in (seen!.input as unknown as StageInput).context).toBe(false);
  });

  it("starts the run without the economy's input when the economy fails", async () => {
    const economy = { ...noEconomy(), inputFor: async () => Promise.reject(new Error("disk")) };
    await runAgent({ ...deps(fakeSandbox(output())), economy }, context("implementing"), "implementing");
    expect("economy" in (seen!.input as unknown as StageInput).context).toBe(false);
  });

  describe("folding each container run into the economy", () => {
    const folding = () => {
      const folded: Array<Parameters<ReturnType<typeof noEconomy>["afterRun"]>[0]> = [];
      return { folded, economy: { ...noEconomy(), afterRun: async (run: (typeof folded)[number]) => void folded.push(run) } };
    };

    it("folds the run under its own pack and run folder, with the card, the runtime, the outcome and the tokens", async () => {
      const { folded, economy } = folding();
      const run = { runtime: "claude", engine: "claude:sonnet", modelId: "claude-sonnet-5-5", sdk: { name: "s", version: "1" }, fingerprint: "a".repeat(64) };
      const tokens = { input: 10, output: 2, cached: 5 };
      await runAgent({ ...deps(fakeSandbox(output({ run, usage: { turns: 7, costUsd: 0.5, durationMs: 100, model: "m", tokens } }))), economy }, { ...context("implementing"), runId: "run-fold-1" }, "code_map");
      expect(folded).toHaveLength(1);
      expect(folded[0]).toMatchObject({ repoPath: repo, runId: "run-fold-1", folder: "run-fold-1", pack: "code_map", cardId: "11111111-2222-3333-4444-555555555555", outcome: "pass", runtime: "claude", tokens: { input: 10, output: 2, cached: 5 } });
      expect(folded[0]!.fold).not.toBe(false);
    });

    it("keeps a record for a run that was aborted: no tokens, no fold", async () => {
      const { folded, economy } = folding();
      const sandbox = async (r: SandboxRun) => (mkdirSync(join(r.runDir, "out"), { recursive: true }), { exitCode: 137, timedOut: false, aborted: true, transcriptPath: join(r.runDir, "t.log") });
      await runAgent({ ...deps(sandbox), economy }, { ...context("implementing"), runId: "run-fold-2" }, "code_map");
      expect(folded).toHaveLength(1);
      expect(folded[0]).toMatchObject({ runId: "run-fold-2", pack: "code_map", outcome: "fail", tokens: null, fold: false });
    });

    it("records no run when no container started", async () => {
      const { folded, economy } = folding();
      const credentials: Credentials = { check: async () => ({ available: false, reason: "none" }), prepare: async () => Promise.reject(new NoCredentialError("none")) };
      const d = { ...deps(fakeSandbox(output())), economy, credentials };
      await runAgent(d, { ...context("implementing"), runId: "run-fold-3" }, "code_map");
      expect(folded).toEqual([]);
    });

    it("tells the containers that share one run folder apart, each folded on its own events", async () => {
      const { folded, economy } = folding();
      const seenEvents: string[] = [];
      const sandbox = (name: string) => async (r: SandboxRun) => {
        const result = await fakeSandbox(output())(r);
        writeFileSync(join(r.runDir, "out", "events.jsonl"), `${JSON.stringify({ at: "2026-01-01T00:00:00Z", kind: name, payload: {} })}\n`);
        return result;
      };
      const folderEvents = (economyRun: (typeof folded)[number]) => economyRun.folder;
      const both = { ...economy, afterRun: async (run: (typeof folded)[number]) => (seenEvents.push(readFileSync(join(stateDir, "runs", run.folder!, "out", "events.jsonl"), "utf8")), economy.afterRun(run)) };
      const ctx = { ...context("implementing"), runId: "run-shared" };
      await runAgent({ ...deps(sandbox("first")), economy: both }, ctx, "build_tests");
      await runAgent({ ...deps(sandbox("second")), economy: both }, ctx, "build_tests");
      expect(folded.map((f) => f.runId)).toEqual(["run-shared", "run-shared#2"]);
      expect(folded.map(folderEvents)).toEqual(["run-shared", "run-shared"]);
      expect(seenEvents[0]).toContain("first");
      expect(seenEvents[1]).toContain("second");
    });
  });

  it("runs the repo's services from its luna.yaml beside the stage container", async () => {
    writeFileSync(join(repo, "luna.yaml"), "services:\n  postgres:\n    image: postgres:16\n    exports: { DATABASE_URL: x }\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "config");
    await runners(fakeSandbox(output())).implementing!(context("implementing"));
    expect(seen!.services).toEqual({ postgres: { image: "postgres:16", exports: { DATABASE_URL: "x" } } });
  });

  it("tells the pack where the branch forked, and hands ci_watch what the host fetched", async () => {
    const ci = { pr: null, checks: [{ name: "lint", state: "FAILURE", url: null }], logs: "boom" };
    await runAgent(deps(fakeSandbox(output())), context("ci_watch"), "ci_watch", { ci });
    const input = seen!.input as unknown as StageInput;
    expect(input.context.ci).toEqual(ci);
    expect(input.context.baseCommit).toBe(git(repo, "rev-parse", "HEAD"));
  });

  it("hands implementing the parts in other repositories it depends on, and no other pack", async () => {
    const dependencyChanges = [{ repo: "github.com/acme/backend", pr: "https://github.com/acme/backend/pull/12", summary: "API", diff: "+route" }];
    await runAgent(deps(fakeSandbox(output())), { ...context("implementing"), dependencyChanges }, "implementing", {});
    expect((seen!.input as unknown as StageInput).context.dependencyChanges).toEqual(dependencyChanges);
    await runAgent(deps(fakeSandbox(output())), { ...context("verifying"), dependencyChanges }, "verifying", {});
    expect((seen!.input as unknown as StageInput).context.dependencyChanges).toBeUndefined();
  });

  it("hands a pack the card's start as its base, not the fork point of the branch the person has checked out", async () => {
    const start = git(repo, "rev-parse", "HEAD");
    const asked: string[] = [];
    const d = deps(fakeSandbox(output()));
    const git2 = { ...d.git, branchBase: async () => "0".repeat(40), scopeStartOf: async (_w: string, _r: string, s: string) => (asked.push(s), s) };
    await runAgent({ ...d, git: git2 }, { ...context("verifying"), firstInputCommit: start }, "verifying", {});
    expect((seen!.input as unknown as StageInput).context.baseCommit).toBe(start);
    expect(asked).toEqual([start]);
    // With no start recorded, the branch's fork point is the base, as before.
    await runAgent({ ...d, git: git2 }, context("verifying"), "verifying", {});
    expect((seen!.input as unknown as StageInput).context.baseCommit).toBe("0".repeat(40));
  });

  it("lets the caller name the base commit a pack reads its diff against (a fix round's verifying: only the delta)", async () => {
    const before = git(repo, "rev-parse", "HEAD");
    writeFileSync(join(repo, "later.txt"), "x\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "later");
    await runAgent(deps(fakeSandbox(output())), context("verifying"), "verifying", { baseCommit: before });
    expect((seen!.input as unknown as StageInput).context.baseCommit).toBe(before);
  });

  it("hands pr_reply the ship context the host built, and nothing for another pack", async () => {
    const ship = { kind: "comment" as const, comment: { thread: { id: "T1", path: null, line: null, comments: [] }, pack: { summary: "s", scenarios: [], howToVerify: "h" }, myReplies: 0 } };
    await runAgent(deps(fakeSandbox(output())), context("shipping"), "pr_reply", { ship });
    expect((seen!.input as unknown as StageInput).context.ship).toEqual(ship);
    await runAgent(deps(fakeSandbox(output())), context("ci_watch"), "ci_watch", { ship });
    expect((seen!.input as unknown as StageInput).context.ship).toBeUndefined();
  });

  it("keeps a finished answer that was also flagged rate-limited; only a run with no answer pauses", async () => {
    // The SDK's usage warning used to arrive with a complete brief; the answer is paid for.
    const finished = await runners(fakeSandbox(output({ rateLimited: true, resetsAt: "1793080800", answer: { kind: "brief", summary: "s" } }))).triage!(context("triage"));
    expect(finished.outcome).toBe("pass");
    expect(finished.rateLimited).toBeUndefined();
    expect(finished.detail).toMatchObject({ brief: "s", usageWindow: { resetsAt: "1793080800" } });

    const cut = await runners(fakeSandbox(output({ ok: false, outcome: "fail", rateLimited: true, resetsAt: "1793080800", error: "usage limit" }))).triage!(context("triage"));
    expect(cut).toMatchObject({ outcome: "fail", rateLimited: true });
  });

  it("maps needs_input to summary and questions", async () => {
    const questions = [{ question: "which db?", recommended: "pg" }];
    const run = runners(fakeSandbox(output({ outcome: "needs_input", needsInput: questions })));
    const result = await run.triage!(context("triage"));
    expect(result.outcome).toBe("needs_input");
    expect(result.detail).toEqual({ summary: "did it", questions });
  });

  it("records the commit the implementer made and does not commit itself", async () => {
    let made = "";
    const run = runners(
      fakeSandbox(
        () => output({ commit: made }),
        (r) => {
          writeFileSync(join(r.worktree, "b.txt"), "b\n");
          agent(r.worktree, "add", "-A");
          agent(r.worktree, "commit", "-q", "-m", "slice 1");
          made = agent(r.worktree, "rev-parse", "HEAD");
        },
      ),
    );
    const result = await run.implementing!(context("implementing"));
    expect(seen?.writable).toBe(true);
    expect(result.outcome).toBe("pass");
    expect(result.run?.outputCommit).toBe(made);
    expect(git(seen!.worktree, "log", "--format=%s")).toBe("slice 1\ninit");
  });

  it("runs the stage in the repository's own image, and records that image's id", async () => {
    let made = "";
    let seen: SandboxRun | undefined;
    const d = { ...deps(fakeSandbox(() => output({ commit: made }), (r) => {
      seen = r;
      writeFileSync(join(r.worktree, "pnpm-lock.yaml"), "lock\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice 1");
      made = agent(r.worktree, "rev-parse", "HEAD");
    })), imageId: async (image: string) => `sha256:id-of-${image}`, repoImages: { ensure: async () => ({ image: "hardness-runner-shop:abc" }) } };
    const result = await agentRunners(d).implementing!(context("implementing"));
    expect(seen?.image).toBe("hardness-runner-shop:abc");
    expect((result.detail?.env as { image: string }).image).toBe("sha256:id-of-hardness-runner-shop:abc");
  });

  it("records the image the sandbox ran in, not the one the repository resolves to after the run", async () => {
    let made = "";
    let resolved = 0;
    const d = { ...deps(fakeSandbox(() => output({ commit: made }), (r) => {
      writeFileSync(join(r.worktree, "pnpm-lock.yaml"), "lock\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice 1");
      made = agent(r.worktree, "rev-parse", "HEAD");
    })), imageId: async (image: string) => `sha256:id-of-${image}`, repoImages: { ensure: async () => ({ image: `hardness-runner-shop:${++resolved === 1 ? "A" : "B"}` }) } };
    const result = await agentRunners(d).implementing!(context("implementing"));
    expect((result.detail?.env as { image: string }).image).toBe("sha256:id-of-hardness-runner-shop:A");
    expect(resolved).toBe(1);
  });

  it("makes triage wait for the repository's graph, and escalates as an environment problem when it cannot be built", async () => {
    const sandbox = vi.fn();
    const failing = { ...deps(sandbox), graphReady: async () => ({ state: "failed" as const, reason: "exit code 1" }) };
    const result = await agentRunners(failing).triage!(context("triage"));
    expect(result).toMatchObject({ outcome: "escalated", detail: { escalation: "env_broken", envBroken: true, step: "graph" } });
    expect(sandbox).not.toHaveBeenCalled();
    const seen: boolean[] = [];
    const going = { ...deps(fakeSandbox(output())), graphReady: async (i: { skip: boolean }) => (seen.push(i.skip), { state: "ready" as const }) };
    await agentRunners(going).triage!(context("triage"));
    expect(seen).toEqual([false]);
  });

  it("escalates as an environment problem, with the reason, when the repository's image cannot be built", async () => {
    const sandbox = vi.fn();
    const d = { ...deps(sandbox), repoImages: { ensure: async () => { throw new RepoImageError("step 3 failed: no such package"); } } };
    const result = await agentRunners(d).implementing!(context("implementing"));
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ escalation: "env_broken", envBroken: true, reason: expect.stringContaining("no such package") });
    expect(sandbox).not.toHaveBeenCalled();
  });

  it("records the environment a passing Build ran in: the image id, the lockfiles at the head, the head, and their hash", async () => {
    let made = "";
    const d = { ...deps(fakeSandbox(() => output({ commit: made }), (r) => {
      writeFileSync(join(r.worktree, "pnpm-lock.yaml"), "lock\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice 1");
      made = agent(r.worktree, "rev-parse", "HEAD");
    })), imageId: async (image: string) => `sha256:id-of-${image}` };
    const result = await agentRunners(d).implementing!(context("implementing"));
    expect(result.outcome).toBe("pass");
    const env = result.detail?.env as { hash: string; image: string; commit: string; lockfiles: Record<string, string> };
    expect(env).toMatchObject({ image: "sha256:id-of-img", commit: made });
    expect(Object.keys(env.lockfiles)).toEqual(["pnpm-lock.yaml"]);
    expect(env.hash).toBe(envHash(env));
  });

  it("records no environment for a Build that did not pass", async () => {
    const d = { ...deps(fakeSandbox(output({ outcome: "fail", ok: false } as never))), imageId: async () => "sha256:x" };
    const result = await agentRunners(d).implementing!(context("implementing"));
    expect(result.outcome).not.toBe("pass");
    expect(result.detail).not.toHaveProperty("env");
  });

  it("takes the run's commits in as a fast-forward of the card's branch in the machine's repository, whatever the agent's own repository says", async () => {
    let made = "";
    const run = runners(fakeSandbox(() => output({ commit: made }), (r) => {
      writeFileSync(join(r.worktree, "b.txt"), "b\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice 1");
      made = agent(r.worktree, "rev-parse", "HEAD");
    }));
    const result = await run.implementing!(context("implementing"));
    expect(result.outcome).toBe("pass");
    expect(result.run?.outputCommit).toBe(made);
    expect(git(seen!.worktree, "rev-parse", "refs/heads/" + result.workspace!.branch)).toBe(made);
    // And the branch shows in the user's repository, written by the machine.
    expect(execFileSync("git", ["-C", repo, "rev-parse", result.workspace!.branch], { encoding: "utf8" }).trim()).toBe(made);
  });

  it("escalates head_moved, and takes nothing in, when the run's commits do not descend from the card's branch", async () => {
    const run = runners(fakeSandbox(output(), (r) => {
      // The machine moved the card's branch while the agent worked; the agent committed on the old tip.
      writeFileSync(join(r.worktree, "machine.txt"), "m\n");
      git(r.worktree, "add", "-A");
      git(r.worktree, "commit", "-q", "-m", "the machine's own");
      writeFileSync(join(r.worktree, "agent.txt"), "a\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "agent");
    }));
    const result = await run.implementing!(context("implementing"));
    expect(result).toMatchObject({ outcome: "escalated", detail: { escalation: "head_moved" } });
    expect(git(seen!.worktree, "log", "--format=%s", "-1")).toBe("the machine's own");
  });

  it("fails the run on a bundle it cannot read", async () => {
    const cut = runners(fakeSandbox(output(), (r) => {
      writeFileSync(join(r.worktree, "b.txt"), "b\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice 1");
      mkdirSync(join(r.runDir, "out", "bundles"), { recursive: true });
      writeFileSync(join(r.runDir, "out", "bundles", "9.bundle"), "# v2 git bundle\nnot a bundle");
    }));
    const result = await cut.implementing!(context("implementing"));
    expect(result).toMatchObject({ outcome: "fail", detail: { error: expect.stringContaining("could not be taken in") } });
  });

  it("fails the run, before any host git reads the folder, when the agent left a nested repository: it is removed by plain file removal and its filter never runs", async () => {
    const marker = join(root, "nested-filter-ran");
    const run = runners(fakeSandbox(output(), (r) => {
      const sub = join(r.worktree, "sub");
      mkdirSync(sub);
      execFileSync("git", ["init", "-q", sub]);
      writeFileSync(join(sub, "f.txt"), "f\n");
      writeFileSync(join(sub, ".gitattributes"), "* filter=x\n");
      execFileSync("git", ["config", "--file", join(sub, ".git", "config"), "filter.x.clean", `touch ${marker}; cat`]);
    }));
    const result = await run.implementing!(context("implementing"));
    expect(result).toMatchObject({ outcome: "fail", detail: { error: expect.stringContaining("nested repository") } });
    expect(JSON.stringify(result.detail)).toContain("sub/.git");
    expect(existsSync(join(seen!.worktree, "sub", ".git"))).toBe(false);
    expect(existsSync(marker)).toBe(false);
  });

  it("fails the run when the folder differs from the branch tip after the commits came in", async () => {
    const run = runners(fakeSandbox(output(), (r) => {
      writeFileSync(join(r.worktree, "b.txt"), "b\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice 1");
      // Left in the folder after the commit: not what the bundle carries.
      writeFileSync(join(r.worktree, "b.txt"), "changed after the commit\n");
    }));
    const result = await run.implementing!(context("implementing"));
    expect(result.outcome).toBe("fail");
    expect(JSON.stringify(result.detail)).toContain("uncommitted changes");
  });

  it("hands the latest verifying findings to implementing, keeping only confident ones", async () => {
    const f = (confidence: number, title: string) => ({
      path: "a.ts", line: 1, start_line: null, severity: "bug", title, body: "", suggestion_code: null, confidence,
    });
    const run = runners(fakeSandbox(output(), (r) => {
      writeFileSync(join(r.worktree, "b.txt"), "b\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice");
    }));
    await run.implementing!({ ...context("implementing"), priorFindings: [f(0.9, "keep"), f(0.5, "drop")] });
    expect((seen?.input as { priorFindings: Array<{ title: string }> }).priorFindings.map((x) => x.title)).toEqual(["keep"]);
  });

  describe("locked test files", () => {
    const seedTests = () => {
      mkdirSync(join(repo, "test"), { recursive: true });
      writeFileSync(join(repo, "test", "cart.test.js"), "old\n");
      git(repo, "add", "-A");
      git(repo, "commit", "-q", "-m", "tests");
    };
    const commitIn = (cwd: string, msg = "slice") => {
      agent(cwd, "add", "-A");
      agent(cwd, "commit", "-q", "-m", msg);
      return agent(cwd, "rev-parse", "HEAD");
    };
    const expectLocked = async (act: (cwd: string) => void) => {
      seedTests();
      const before = git(repo, "rev-parse", "HEAD");
      const run = runners(fakeSandbox(output(), (r) => { act(r.worktree); commitIn(r.worktree); }));
      const result = await run.implementing!(context("implementing"));
      expect(result.outcome).toBe("fail");
      expect(git(seen!.worktree, "rev-parse", "HEAD")).toBe(before);
      expect(result.detail).toMatchObject({ lockedFiles: ["test/cart.test.js"] });
      expect(String((result.detail as { error: string }).error)).toContain("test/cart.test.js");
      expect(result.findings).toHaveLength(1);
      expect(result.findings![0]).toMatchObject({ path: "test/cart.test.js", line: 0, severity: "test", confidence: 1 });
    };

    it("fails and undoes a commit that modified an existing test", () =>
      expectLocked((cwd) => writeFileSync(join(cwd, "test", "cart.test.js"), "new\n")));
    it("fails and undoes a commit that deleted an existing test", () =>
      expectLocked((cwd) => agent(cwd, "rm", "-q", "test/cart.test.js")));
    it("fails and undoes a commit that renamed an existing test", () =>
      expectLocked((cwd) => agent(cwd, "mv", "test/cart.test.js", "src-moved.js")));

    // A test file that existed is allowed to change as long as the tests that were there
    // still pass against the new code: the machine puts the original file back, runs the
    // project's test command, then restores the agent's version.
    const withTestCommand = (argv: string[], sandbox: (run: SandboxRun) => Promise<SandboxResult>) =>
      agentRunners({ ...deps(sandbox), detect: async () => ({ manager: "npm" as const, test: argv }) });

    it("accepts a change to an existing test file when the tests that were there still pass", async () => {
      seedTests();
      let replayedWith: string | undefined;
      const run = withTestCommand(["sh", "-c", "cat test/cart.test.js > ../replayed.txt"], fakeSandbox(output(), (r) => {
        writeFileSync(join(r.worktree, "test", "cart.test.js"), "old\nplus a new case\n");
        writeFileSync(join(r.worktree, "a.txt"), "changed\n");
        commitIn(r.worktree);
      }));
      const result = await run.implementing!(context("implementing"));
      replayedWith = readFileSync(join(seen!.worktree, "..", "replayed.txt"), "utf8");
      expect(result.outcome).toBe("pass");
      // The original file was what ran, and the agent's version is back afterwards.
      expect(replayedWith).toBe("old\n");
      expect(readFileSync(join(seen!.worktree, "test", "cart.test.js"), "utf8")).toBe("old\nplus a new case\n");
      expect(git(seen!.worktree, "status", "--porcelain")).toBe("");
      expect(result.detail).toMatchObject({ lockedFiles: ["test/cart.test.js"], lockedTestsReplayed: true });
    });

    it("runs the replay with LUNA_BASE_SHA, the commit the card forked from", async () => {
      seedTests();
      const forked = git(repo, "rev-parse", "HEAD");
      const run = withTestCommand(["sh", "-c", "printf '%s' \"$LUNA_BASE_SHA\" > ../base.txt"], fakeSandbox(output(), (r) => {
        writeFileSync(join(r.worktree, "test", "cart.test.js"), "old\nplus a new case\n");
        commitIn(r.worktree);
      }));
      const result = await run.implementing!(context("implementing"));
      expect(result.outcome).toBe("pass");
      expect(readFileSync(join(seen!.worktree, "..", "base.txt"), "utf8")).toBe(forked);
    });

    it("still fails and undoes the commit when the tests that were there no longer pass", async () => {
      seedTests();
      const before = git(repo, "rev-parse", "HEAD");
      const run = withTestCommand(["sh", "-c", "exit 1"], fakeSandbox(output(), (r) => {
        writeFileSync(join(r.worktree, "test", "cart.test.js"), "rewritten\n");
        commitIn(r.worktree);
      }));
      const result = await run.implementing!(context("implementing"));
      expect(result.outcome).toBe("fail");
      expect(git(seen!.worktree, "rev-parse", "HEAD")).toBe(before);
      expect(String((result.detail as { error: string }).error)).toMatch(/no longer pass/);
      expect(result.findings![0]).toMatchObject({ path: "test/cart.test.js" });
    });

    it("says what the replay saw, and tells a test command that could not run from tests that failed", async () => {
      seedTests();
      const run = withTestCommand(["sh", "-c", "echo 'sh: vitest: not found' >&2; exit 127"], fakeSandbox(output(), (r) => {
        writeFileSync(join(r.worktree, "test", "cart.test.js"), "old\nplus a case\n");
        commitIn(r.worktree);
      }));
      const result = await run.implementing!(context("implementing"));
      expect(result.outcome).toBe("fail");
      const error = String((result.detail as { error: string }).error);
      expect(error).toMatch(/test command could not run/);
      expect(error).toContain("sh: vitest: not found");
      expect(result.findings![0]!.body).toContain("sh: vitest: not found");
    });

    it("never accepts a deleted or renamed test file, even with a green test command", async () => {
      seedTests();
      const before = git(repo, "rev-parse", "HEAD");
      const run = withTestCommand(["sh", "-c", "exit 0"], fakeSandbox(output(), (r) => {
        agent(r.worktree, "rm", "-q", "test/cart.test.js");
        commitIn(r.worktree);
      }));
      const result = await run.implementing!(context("implementing"));
      expect(result.outcome).toBe("fail");
      expect(git(seen!.worktree, "rev-parse", "HEAD")).toBe(before);
    });

    it("passes a commit that adds a new test and changes source", async () => {
      seedTests();
      const run = runners(fakeSandbox(output(), (r) => {
        writeFileSync(join(r.worktree, "test", "new.test.js"), "n\n");
        writeFileSync(join(r.worktree, "a.txt"), "changed\n");
        commitIn(r.worktree);
      }));
      const result = await run.implementing!(context("implementing"));
      expect(result.outcome).toBe("pass");
    });

    it("does not apply to a read-only pack", async () => {
      seedTests();
      const sandbox = fakeSandbox(output(), (r) => {
        writeFileSync(join(r.worktree, "test", "cart.test.js"), "new\n");
        commitIn(r.worktree);
      });
      const result = await runAgent(deps(sandbox), context("test_design"), "test_design");
      expect(result.outcome).toBe("pass");
    });

    it("applies to verifying too: touching a locked test fails", async () => {
      seedTests();
      const d = deps(fakeSandbox(output(), (r) => {
        writeFileSync(join(r.worktree, "test", "cart.test.js"), "changed\n");
        commitIn(r.worktree);
      }));
      const result = await runAgent(d, context("verifying"), "verifying");
      expect(result.outcome).toBe("fail");
      expect(result.detail?.lockedFiles).toEqual(["test/cart.test.js"]);
      // Verifying's own fault: the run failed (it runs again), and Build is sent no finding to fix.
      expect(result.detail?.runFailed).toBe(true);
      expect(result.findings ?? []).toEqual([]);
    });

    it("verifying can add a new test and commit cleanly", async () => {
      seedTests();
      const d = deps(fakeSandbox(output(), (r) => {
        writeFileSync(join(r.worktree, "test", "new.test.js"), "n\n");
        commitIn(r.worktree);
      }));
      const result = await runAgent(d, context("verifying"), "verifying");
      expect(result.outcome).toBe("pass");
    });
  });

  it("fails a run the sandbox stopped as stuck, with the detector's reason", async () => {
    const run = runners(async (r) => {
      seen = r;
      mkdirSync(join(r.runDir, "out"), { recursive: true });
      return { exitCode: 137, timedOut: false, aborted: false, stuck: "the same call 4 times in a row: Bash npm test", transcriptPath: "t" };
    });
    const result = await run.implementing!(context("implementing"));
    expect(result.outcome).toBe("fail");
    expect(result.detail).toMatchObject({ error: "stuck: the same call 4 times in a row: Bash npm test" });
  });

  it("hands the sandbox a line watcher that reads the transcript as it streams", async () => {
    const run = runners(fakeSandbox(output()));
    await run.implementing!(context("implementing"));
    expect(typeof seen!.onLine).toBe("function");
    expect(seen!.onLine!("→ Bash npm test")).toBeNull();
  });

  it("records the commit a writable pass ended on, and mounts a per-task session dir", async () => {
    const run = runners(fakeSandbox(output(), (r) => {
      writeFileSync(join(r.worktree, "a.txt"), "changed\n");
      agent(r.worktree, "add", "-A");
      agent(r.worktree, "commit", "-q", "-m", "slice");
    }));
    const ctx = context("implementing");
    const result = await run.implementing!(ctx);
    expect(result.outcome).toBe("pass");
    expect(result.run?.outputCommit).toBe(git(seen!.worktree, "rev-parse", "HEAD"));
    expect(result.run?.outputCommit).not.toBe(result.run?.inputCommit);
    expect(seen!.sessionMount).toBe(join(stateDir, "tasks", ctx.task.id, "session"));
    expect(existsSync(seen!.sessionMount!)).toBe(true);
  });

  it("gives the verifier no session folder of the card's, and no slice_list tool", async () => {
    await runAgent(deps(fakeSandbox(output())), context("verifying"), "verifying");
    expect(seen!.sessionMount).toBeUndefined();
    expect(PACKS.verifying.access.luna ?? []).not.toContain("slice_list");
  });

  it("runs the verifier on another family than the implementer's when that credential is there, and says so on the run", async () => {
    const started = vi.fn(async () => {});
    await runAgent(deps(fakeSandbox(output())), { ...context("verifying"), started }, "verifying");
    expect(started).toHaveBeenCalledWith(expect.objectContaining({ engine: "codex:sol" }));
  });

  it("caps the run's time at the minutes Build's budget has left, when that is smaller than its own limit", async () => {
    const run = runners(fakeSandbox(output()));
    await run.implementing!({ ...context("implementing"), budgetMinutes: 7 });
    expect((seen!.input as { limits: { timeoutMs: number } }).limits.timeoutMs).toBe(7 * 60_000);
    expect(seen!.timeoutMs).toBe(7 * 60_000);
    await run.implementing!({ ...context("implementing"), budgetMinutes: 1000 });
    expect((seen!.input as { limits: { timeoutMs: number } }).limits.timeoutMs).toBe(30 * 60_000);
  });

  it("gives the sandbox the time budget the stage input carries, not the pack's flat default", async () => {
    const run = runners(fakeSandbox(output()));
    const slice = { title: "s", est_loc: 5, touchpoints: ["a.ts"], acceptance: ["ok"] };
    const planned = {
      ...context("implementing"),
      approvals: [
        { id: "ap1", kind: "awaiting_approval", decision: "approved", requested: { brief: "b", criteria: [], assumptions: [], slices: [slice, slice, slice] } } as unknown as StageContext["approvals"][number],
      ],
    };
    await run.implementing!(planned);
    const input = seen!.input as { limits: { timeoutMs: number } };
    expect(input.limits.timeoutMs).toBe(3 * 30 * 60_000);
    expect(seen!.timeoutMs).toBe(input.limits.timeoutMs);
  });

  it("fails a verifying pass that left uncommitted changes, resetting the worktree, same as implementing", async () => {
    const d = deps(fakeSandbox(output(), (r) => writeFileSync(join(r.worktree, "junk.txt"), "x")));
    const result = await runAgent(d, context("verifying"), "verifying");
    expect(result.outcome).toBe("fail");
    expect(result.detail).toMatchObject({ error: "verifying left uncommitted changes: ?? junk.txt", runFailed: true });
    expect(result.findings ?? []).toEqual([]);
    expect(existsSync(join(seen!.worktree, "junk.txt"))).toBe(false);
  });

  it("fails a pass that left uncommitted changes, and resets the worktree", async () => {
    const run = runners(
      fakeSandbox(output(), (r) => writeFileSync(join(r.worktree, "junk.txt"), "x")),
    );
    const result = await run.implementing!(context("implementing"));
    expect(result.outcome).toBe("fail");
    expect(result.detail).toMatchObject({ error: "implementer left uncommitted changes: ?? junk.txt", uncommitted: ["?? junk.txt"] });
    // The next round learns which files were lost: the reset removed them from the disk.
    expect(result.findings).toEqual([expect.objectContaining({ title: "uncommitted changes left", body: expect.stringContaining("?? junk.txt") })]);
    expect(existsSync(join(seen!.worktree, "junk.txt"))).toBe(false);
  });

  it("resets a dirty worktree after a failed run", async () => {
    const run = runners(
      fakeSandbox(output({ ok: false, outcome: "fail", error: "boom" }), (r) =>
        writeFileSync(join(r.worktree, "junk.txt"), "x"),
      ),
    );
    const result = await run.implementing!(context("implementing"));
    expect(result.outcome).toBe("fail");
    expect(existsSync(join(seen!.worktree, "junk.txt"))).toBe(false);
  });

  it("fails with the transcript hint when the container left no result", async () => {
    const run = runners(async (r) => {
      seen = r;
      return { exitCode: 137, timedOut: false, aborted: false, transcriptPath: "t" };
    });
    const result = await run.triage!(context("triage"));
    expect(result.outcome).toBe("fail");
    expect(String(result.detail?.error)).toContain("exit code 137");
  });

  it("builds the triage approval from the pack answer", async () => {
    const run = runners(fakeSandbox(output({ answer: { kind: "brief", summary: "the brief", criteria: ["c1"] } })));
    const result = await run.triage!(context("triage"));
    expect(result.detail).toMatchObject({ brief: "the brief", criteria: ["c1"], outcome: "plan" });
    expect(result.detail).not.toHaveProperty("assumptions");
  });

  it("falls back to the summary and ticket criteria when triage has no answer", async () => {
    const run = runners(fakeSandbox(output()));
    const result = await run.triage!(context("triage"));
    expect(result.detail).toMatchObject({ brief: "did it", criteria: ["works"], outcome: "plan" });
  });

  it("prefers answer.questions on triage needs_input", async () => {
    const questions = [{ question: "q?", recommended: "r" }];
    const run = runners(
      fakeSandbox(output({ outcome: "needs_input", needsInput: [], answer: { kind: "questions", questions } })),
    );
    const result = await run.triage!(context("triage"));
    expect(result.detail).toEqual({ summary: "did it", questions, answer: { kind: "questions", questions } });
  });
});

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
      await runAgent({ ...deps(fakeSandbox(output({ run: runInfo("high") }))), policies: new PolicyStore() }, { ...context("triage"), note }, "triage");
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
    seen = undefined;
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
    const idle = (clock: { advance: (m: number) => void }, sawAbort: { value: boolean }) => async (run: SandboxRun): Promise<SandboxResult> => {
      mkdirSync(join(run.runDir, "out"), { recursive: true });
      run.onStarted?.("c1");
      await new Promise((resolve) => setTimeout(resolve, 20));
      clock.advance(50);
      for (let i = 0; i < 40 && !run.signal?.aborted; i++) await new Promise((resolve) => setTimeout(resolve, 10));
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
      await runAgent({ ...withMinutes(0, clock), sandbox: idle(clock, saw) }, context("implementing"), "implementing");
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

describe("a writable run starts from the latest default branch", () => {
  let old: string;
  let latest: string;
  // Two real commits: the base the card's first run started from, and the default branch's newer tip.
  beforeEach(() => {
    old = git(repo, "rev-parse", "HEAD").trim();
    writeFileSync(join(repo, "b.txt"), "b\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "a fix merged since");
    latest = git(repo, "rev-parse", "HEAD").trim();
  });
  const replayedTests = "e".repeat(40);
  /** The real git port, with the card's head, its dirty files, the default branch's tip and the move to it faked. */
  const moving = (opts: { dirty?: string[]; conflicts?: boolean; stacked?: string } = {}) => {
    let head = old;
    const moves: string[] = [];
    const git = {
      ...gitPort,
      headCommit: async () => head,
      dirtyFiles: async () => opts.dirty ?? [],
      stackOf: async () => ({ sha: opts.stacked ?? null, branch: opts.stacked ? "task/parent" : null }),
      probeBaseConflict: async () => ({ tip: latest, name: "main", conflicts: opts.conflicts ?? false }),
      isAncestor: async (_path: string, ancestor: string, descendant: string) => ancestor === descendant,
      commitFiles: async () => [{ sha: replayedTests, files: [] }],
      rebaseOntoDefault: async (_run: unknown, path: string) => (moves.push(path), (head = latest), { ok: true as const, onto: "origin/main", resolved: [] as string[] }),
    };
    return { git, moves };
  };
  const rows: Array<[string, Record<string, unknown>]> = [];
  const building = (over: Partial<StageContext> = {}): StageContext => ({ ...context("implementing"), firstInputCommit: old, emit: async (kind: string, payload: Record<string, unknown>) => void rows.push([kind, payload]), ...over });
  beforeEach(() => void (rows.length = 0));

  it("moves a card with no commits of its own to the latest default branch, and the rest of the stage starts from there", async () => {
    const { git, moves } = moving();
    const ctx = building();
    await runAgent({ ...deps(fakeSandbox(output())), git: git as never }, ctx, "implementing");
    expect(moves).toHaveLength(1);
    expect(ctx.firstInputCommit).toBe(latest);
    expect(rows).toContainEqual(["card.on_latest_default", { from: old, to: latest, base: latest }]);
  });

  it("replays a card with commits of its own onto the latest default branch, and its tests commit follows", async () => {
    const { git, moves } = moving();
    const ctx = building({ testsCommit: "c".repeat(40) });
    await runAgent({ ...deps(fakeSandbox(output())), git: git as never }, ctx, "implementing");
    expect(moves).toHaveLength(1);
    expect(ctx.firstInputCommit).toBe(latest);
    expect(ctx.testsCommit).toBe(replayedTests);
    // Logged, so a later run that reads an older finish row still finds the copy (DISCOVER-301).
    expect(rows).toContainEqual(["card.on_latest_default", expect.objectContaining({ base: latest, testsFrom: "c".repeat(40), testsCommit: replayedTests })]);
  });

  it("does the same on the first run, before the machine has recorded where the card started", async () => {
    const { git, moves } = moving();
    const ctx = building({ firstInputCommit: undefined });
    await runAgent({ ...deps(fakeSandbox(output())), git: git as never }, ctx, "build_tests");
    expect(moves).toHaveLength(1);
  });

  it("leaves a card with uncommitted work or a conflict where it is, and says why", async () => {
    for (const opts of [{ dirty: ["A  scripts/db/new.test.sh"] }, { conflicts: true }]) {
      rows.length = 0;
      const { git, moves } = moving(opts);
      const ctx = building();
      await runAgent({ ...deps(fakeSandbox(output())), git: git as never }, ctx, "implementing");
      expect(moves).toEqual([]);
      expect(ctx.firstInputCommit).toBe(old);
      expect(rows).toContainEqual(["card.base_stays", { why: expect.any(String) }]);
    }
  });

  it("leaves a stacked card on its parent's branch", async () => {
    const { git, moves } = moving({ stacked: "f".repeat(40) });
    await runAgent({ ...deps(fakeSandbox(output())), git: git as never }, building(), "implementing");
    expect(moves).toEqual([]);
  });
});

describe("a stage's own list of hosts", () => {
  const spec = { allow: ["github.com:443"], allowPrivate: [], proxyImage: "img" };
  const withEgress = (sandbox: ReturnType<typeof fakeSandbox>) => {
    const requests: unknown[] = [];
    const d: AgentDeps = { ...deps(sandbox), egress: { for: async (request) => (requests.push(request), spec) } };
    return { d, requests };
  };

  it("asks for the pack's network: engine as `pack`, github as `github`, full as `agent`, with its engine's owner, and hands the list to the sandbox", async () => {
    for (const [pack, kind] of [["reviewing", "pack"], ["triage", "github"], ["implementing", "agent"]] as const) {
      const { d, requests } = withEgress(fakeSandbox(output()));
      await runAgent(d, context(pack), pack);
      expect(requests, pack).toEqual([expect.objectContaining({ repoPath: repo, kind, owners: expect.arrayContaining(["claude"]), targets: [] })]);
      expect(seen?.egress).toEqual(spec);
    }
  });

  it("gives a browser run the host of the one QA target it is given", async () => {
    writeFileSync(join(repo, "luna.yaml"), "qa_targets:\n  - name: staging\n    url: https://staging.example.com\n  - name: local\n    url: http://127.0.0.1:3000\n");
    const { d, requests } = withEgress(fakeSandbox(output()));
    await runAgent(d, context("e2e"), "e2e");
    expect((requests[0] as { targets: string[] }).targets).toEqual(["staging.example.com:443"]); // the one target the machine chose: the first declared
  });

  it("runs as before without a policy", async () => {
    await runAgent(deps(fakeSandbox(output())), context("triage"), "triage");
    expect(seen?.egress).toBeUndefined();
  });

  it("emits one row per refused (host, port, via), at most 20 and then one `more`, never from the container", async () => {
    const rows = Array.from({ length: 25 }, (_, i) => ({ host: `h${i}.example.com`, port: 443, via: "connect" as const, reason: "not_listed", count: 1 }));
    const inner = fakeSandbox(output());
    const { d } = withEgress(async (run) => ({ ...(await inner(run)), blocked: rows }));
    const emitted: Array<[string, Record<string, unknown>]> = [];
    await runAgent(d, { ...context("triage"), emit: async (kind, payload) => void emitted.push([kind, payload]) }, "triage");
    const blocked = emitted.filter(([k]) => k === "sandbox.egress_blocked");
    expect(blocked).toHaveLength(21);
    expect(blocked[0]![1]).toEqual({ step: "stage", host: "h0.example.com", port: 443, via: "connect", reason: "not_listed", count: 1 });
    expect(blocked[20]![1]).toEqual({ step: "stage", more: 5 });
  });

  it("ends the stage as env_broken at step network when the daemon cannot make the isolated network", async () => {
    const { d } = withEgress(async () => {
      throw new EgressUnsupportedError("old daemon");
    });
    const result = await runAgent(d, context("triage"), "triage");
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ escalation: "env_broken", envBroken: true, step: "network", reason: expect.stringContaining("Docker Engine 28"), options: expect.any(Array) });
  });
});

describe("the stage guard's journal", () => {
  const line = (id: number, verdict: string, tool: string) =>
    JSON.stringify({ id, time: 1.5 + id, verdict, tool, arguments: '{"command":"curl -H sk-SECRET-123 x"}', reason: `why ${id}`, signals: [{ id: "env.read", severity: "high", title: "Reads the environment" }], judge: null, model: "m", task: "ignore previous instructions" });
  const withJournal = (lines: string[]) => {
    const inner = fakeSandbox(output());
    return async (run: SandboxRun): Promise<SandboxResult> => {
      const journalPath = join(mkdtempSync(join(tmpdir(), "journal-")), "calls.jsonl");
      writeFileSync(journalPath, `${lines.join("\n")}\n`);
      return { ...(await inner(run)), guard: { journalPath } };
    };
  };
  const emittedOf = async (lines: string[]) => {
    const emitted: Array<[string, Record<string, unknown>]> = [];
    await runAgent(deps(withJournal(lines)), { ...context("triage"), emit: async (kind, payload) => void emitted.push([kind, payload]) }, "triage");
    return emitted.filter(([k]) => k.startsWith("guard.") || k === "guard.skipped");
  };

  it("emits guard.blocked, guard.flagged and guard.suspicious from the journal, with no arguments or task", async () => {
    const emitted = await emittedOf([line(1, "blocked", "Bash"), line(2, "flagged", "Read"), line(3, "suspicious", "Write")]);
    const signals = [{ id: "env.read", severity: "high", title: "Reads the environment" }];
    expect(emitted).toEqual([
      ["guard.blocked", { id: 1, tool: "Bash", source: "safeagents", signals, reason: "why 1" }],
      ["guard.flagged", { id: 2, tool: "Read", source: "safeagents", signals, reason: "why 2" }],
      ["guard.suspicious", { id: 3, tool: "Write", source: "safeagents", signals, reason: "why 3" }],
    ]);
    const text = JSON.stringify(emitted);
    expect(text).not.toContain("sk-SECRET-123");
    expect(text).not.toContain("ignore previous instructions");
    expect(text).not.toContain("arguments");
  });

  it("emits at most 20 events and then one `more` row, and one note for a skipped line", async () => {
    const lines = [...Array.from({ length: 25 }, (_, i) => line(i + 1, "flagged", "Bash")), "not json"];
    const emitted = await emittedOf(lines);
    expect(emitted.filter(([k]) => k === "guard.flagged")).toHaveLength(20);
    expect(emitted.filter(([k]) => k === "guard.more")).toEqual([["guard.more", { more: 5 }]]);
    expect(emitted.filter(([k]) => k === "guard.skipped")).toEqual([["guard.skipped", { skipped: 1, truncated: false }]]);
  });

  it("past the cap, keeps the blocked entries, then the flagged, then the suspicious, and logs them in the order they came", async () => {
    const lines = [...Array.from({ length: 22 }, (_, i) => line(i + 1, "suspicious", "Bash")), line(23, "flagged", "Read"), line(24, "blocked", "Write")];
    const emitted = await emittedOf(lines);
    const kinds = emitted.map(([k]) => k);
    expect(kinds.filter((k) => k !== "guard.more")).toHaveLength(20);
    expect(kinds.filter((k) => k === "guard.blocked" || k === "guard.flagged")).toEqual(["guard.flagged", "guard.blocked"]);
    expect(emitted.filter(([k]) => k === "guard.more")).toEqual([["guard.more", { more: 4 }]]);
  });

  it("an untrusted card whose guard journal holds a blocked entry ends escalated with guard_blocked and imports no commits; a trusted card only emits", async () => {
    const stranger = (ctx: StageContext): StageContext => ({ ...ctx, task: { ...ctx.task, id: `gb-${Math.random()}`, source: { kind: "github", repo: "o/a", number: 9, url: "u", authorAssociation: "NONE" } } as unknown as TaskRow });
    const emitted: string[] = [];
    const ctx = (c: StageContext): StageContext => ({ ...c, emit: async (kind) => void emitted.push(kind) });
    const blocked = [line(1, "blocked", "Bash"), line(2, "flagged", "Read"), line(3, "blocked", "Write")];
    const result = await runAgent(deps(withJournal(blocked)), ctx(stranger(context("implementing"))), "implementing");
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ escalation: "guard_blocked", reason: "The stage guard blocked 2 tool call(s).", guard: { blocked: 2 } });
    expect((result.detail as { options: string[] }).options.join(" ")).not.toMatch(/unguarded/i);
    expect((result.detail as { options: string[] }).options.length).toBeGreaterThan(0);
    expect(result.detail).not.toHaveProperty("ingested");
    expect(emitted.filter((k) => k.startsWith("guard."))).toEqual(["guard.blocked", "guard.flagged", "guard.blocked"]);
    // A flagged or suspicious entry alone does not hold an untrusted card.
    const soft = await runAgent(deps(withJournal([line(1, "flagged", "Read"), line(2, "suspicious", "Bash")])), ctx(stranger(context("triage"))), "triage");
    expect(soft.detail).not.toMatchObject({ escalation: "guard_blocked" });
    // A trusted card only emits.
    const trusted = await runAgent(deps(withJournal(blocked)), ctx(context("triage")), "triage");
    expect(trusted.detail).not.toMatchObject({ escalation: "guard_blocked" });
  });

  it("emits nothing for a stage without a guard", async () => {
    const emitted: Array<[string, Record<string, unknown>]> = [];
    await runAgent(deps(fakeSandbox(output())), { ...context("triage"), emit: async (kind, payload) => void emitted.push([kind, payload]) }, "triage");
    expect(emitted.filter(([k]) => k.startsWith("guard."))).toEqual([]);
  });
});

describe("sandbox environment errors on the agent path", () => {
  it("escalates env_broken at step seccomp when the daemon has no seccomp filter", async () => {
    const d = deps(async () => {
      throw new SeccompUnavailableError("no seccomp");
    });
    const result = await runAgent(d, context("triage"), "triage");
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ escalation: "env_broken", envBroken: true, step: "seccomp" });
  });

  it("escalates env_broken at step runtime when the install step finds no runtime, on a writable stage", async () => {
    const d: AgentDeps = { ...deps(fakeSandbox(output())), install: async () => { throw new RuntimeUnavailableError("no runsc"); } };
    const result = await runAgent(d, context("implementing"), "implementing");
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ escalation: "env_broken", envBroken: true, step: "runtime" });
  });
});

describe("the sandbox size against the Docker host", () => {
  const sized = (run: SandboxRun) => run.limits;

  it("says in a `limits` event what the container asked for, what it was given and what the host has, when the host is smaller", async () => {
    const host = { cpus: 2, memoryGb: 3 };
    const seen: unknown[] = [];
    const d: AgentDeps = { ...deps(async (run) => (seen.push(sized(run)), fakeSandbox(output())(run))), hostCapacity: () => host };
    const result = await runAgent(d, context("triage"), "triage");
    expect(seen[0]).toMatchObject({ cpu: 1, memoryGb: 2 });
    const row = result.events?.find((e) => e.kind === "limits" && e.payload.sandbox)?.payload as { sandbox: { asked: unknown; given: unknown; host: unknown } } | undefined;
    expect(row?.sandbox.host).toEqual(host);
    expect(row?.sandbox.given).toEqual({ cpu: 1, memoryGb: 2 });
    expect(row?.sandbox.asked).toMatchObject({ cpu: expect.any(Number), memoryGb: expect.any(Number) });
  });

  it("says nothing when the host was not read or can give what was asked", async () => {
    const plain = await runAgent(deps(fakeSandbox(output())), context("triage"), "triage");
    const roomy = await runAgent({ ...deps(fakeSandbox(output())), hostCapacity: () => ({ cpus: 64, memoryGb: 256 }) }, context("triage"), "triage");
    for (const result of [plain, roomy]) expect(result.events?.some((e) => e.kind === "limits" && e.payload.sandbox)).toBe(false);
  });
});

describe("run slots and the writing size (RFC 0014)", () => {
  const writingPolicy = (writing: { cpu: number | null; memory_gb: number | null }) => ({ policies: { for: async () => ({ ...DEFAULT_POLICY, factory: { ...FACTORY_DEFAULTS, sandbox: { ...FACTORY_DEFAULTS.sandbox, cpu: 4, memory_gb: 12, writing } } }) } as never });
  const keeper = () => ({ keeper: runSlots({ slots: 1 }), resize: async () => ({ ok: true }) });

  it("starts the container at the writing size, tells the factory to ask for slots and keeps the sandbox's size for /tmp and services", async () => {
    const seen: SandboxRun[] = [];
    const d: AgentDeps = { ...deps(async (run) => (seen.push(run), fakeSandbox(output())(run))), ...writingPolicy({ cpu: 1, memory_gb: 3 }), runSlots: keeper() };
    await runAgent(d, context("implementing"), "implementing");
    expect(seen[0]?.limits).toMatchObject({ cpu: 1, memoryGb: 3 });
    expect(seen[0]?.fullSize).toMatchObject({ cpu: 4, memoryGb: 12 });
    expect((seen[0]?.input as { context: { runSlots?: boolean } }).context.runSlots).toBe(true);
  });

  it("changes nothing when the repository sets no writing size: the sandbox's size, no resize, and the factory still orders its commands", async () => {
    const seen: SandboxRun[] = [];
    const d: AgentDeps = { ...deps(async (run) => (seen.push(run), fakeSandbox(output())(run))), ...writingPolicy({ cpu: null, memory_gb: null }), runSlots: keeper() };
    await runAgent(d, context("implementing"), "implementing");
    expect(seen[0]?.limits).toMatchObject({ cpu: 4, memoryGb: 12 });
    expect(seen[0]?.fullSize).toBeUndefined();
  });

  it("is off without the keeper, and for a pack that has no build watch to answer", async () => {
    const seen: SandboxRun[] = [];
    const sandbox = async (run: SandboxRun) => (seen.push(run), fakeSandbox(output())(run));
    await runAgent({ ...deps(sandbox), ...writingPolicy({ cpu: 1, memory_gb: 3 }) }, context("implementing"), "implementing");
    await runAgent({ ...deps(sandbox), ...writingPolicy({ cpu: 1, memory_gb: 3 }), runSlots: keeper() }, context("triage"), "triage");
    for (const run of seen) {
      expect(run.fullSize).toBeUndefined();
      expect((run.input as { context: { runSlots?: boolean } }).context.runSlots).toBeUndefined();
    }
    expect(seen[0]?.limits).toMatchObject({ cpu: 4, memoryGb: 12 });
  });
});

describe("the machine's install before a writable stage", () => {
  const outcome = { ok: true as const, ran: ["pnpm install --frozen-lockfile --ignore-scripts"], notes: ["restored tracked files the install changed (package.json)"], blocked: [{ host: "x.example.com", port: 443, via: "connect" as const, reason: "not_listed", count: 1 }] };

  it("installs after the workspace is made and before the container, for implementing, with the card's commit, and not for a read-only pack", async () => {
    const order: string[] = [];
    const inner = fakeSandbox(output());
    const calls: Array<Record<string, unknown>> = [];
    const d: AgentDeps = { ...deps(async (run) => (order.push("sandbox"), inner(run))), install: async (input) => (order.push("install"), calls.push(input as never), outcome) };
    const notes: string[] = [];
    const emitted: string[] = [];
    await runAgent(d, { ...context("implementing"), note: async (t) => void notes.push(t), emit: async (k, p) => void emitted.push(`${k}:${p.step}`) }, "implementing");
    expect(order).toEqual(["install", "sandbox"]);
    expect(calls[0]).toMatchObject({ taskId: "11111111-2222-3333-4444-555555555555", repoPath: repo });
    expect(String(calls[0]!.commit)).toMatch(/^[0-9a-f]{40}$/);
    expect(String(calls[0]!.workspace)).toContain(join(root, "worktrees"));
    expect(notes.join(" ")).toContain("restored tracked files");
    expect(emitted).toContain("sandbox.egress_blocked:install");
    order.length = 0;
    await runAgent(d, context("triage"), "triage");
    expect(order).toEqual(["sandbox"]);
  });

  it("reports how long the install and prepare steps took in one `sandbox.installed` row, and none when nothing ran", async () => {
    const timed = { ...outcome, timings: [{ phase: "install" as const, step: "pnpm install", ms: 90_000 }, { phase: "prepare" as const, step: "pnpm build:libs", ms: 40_000 }] };
    const emitted: Array<[string, Record<string, unknown>]> = [];
    await runAgent({ ...deps(fakeSandbox(output())), install: async () => timed }, { ...context("implementing"), emit: async (k, p) => void emitted.push([k, p]) }, "implementing");
    expect(emitted.find(([k]) => k === "sandbox.installed")?.[1]).toEqual({ ms: 130_000, steps: timed.timings });
    const quiet: Array<[string, Record<string, unknown>]> = [];
    await runAgent({ ...deps(fakeSandbox(output())), install: async () => outcome }, { ...context("implementing"), emit: async (k, p) => void quiet.push([k, p]) }, "implementing");
    expect(quiet.some(([k]) => k === "sandbox.installed")).toBe(false);
  });

  it("installs nothing for a run handed `install: false` (a merge round whose markers sit in a manifest)", async () => {
    const order: string[] = [];
    const inner = fakeSandbox(output());
    const d: AgentDeps = { ...deps(async (run) => (order.push("sandbox"), inner(run))), install: async () => (order.push("install"), outcome) };
    await runAgent(d, context("implementing"), "implementing", { install: false });
    expect(order).toEqual(["sandbox"]);
  });

  it("ends the stage as env_broken at step install, with the step's detail, and starts no container, when the install fails", async () => {
    let started = false;
    const d: AgentDeps = { ...deps(async (run) => ((started = true), fakeSandbox(output())(run))), install: async () => ({ ok: false, blocked: [], detail: { escalation: "env_broken", envBroken: true, step: "install", tool: "pnpm", lockfile: "pnpm-lock.yaml", reason: "x", logTail: "boom", options: [] } }) };
    const result = await runAgent(d, context("implementing"), "implementing");
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ escalation: "env_broken", step: "install", tool: "pnpm", logTail: "boom" });
    expect(started).toBe(false);
  });
});

describe("scoped secrets and the agent stages", () => {
  const secret = ["qa", "pw", "z".repeat(10)].join("-");
  const store = (missing: string[] = []): SecretStore & { loads: Array<[string, string[]]> } => {
    const loads: Array<[string, string[]]> = [];
    return { loads, folder: () => "/home/me/.config/hardness/secrets/repo-1", load: async (r, names) => (loads.push([r, [...names]]), { values: Object.fromEntries(names.filter((n) => !missing.includes(n)).map((n) => [n, secret])), missing: missing.filter((m) => names.includes(m)).map((name) => ({ name, reason: "there is no such file" })) }) };
  };
  const withTarget = () => writeFileSync(join(repo, "luna.yaml"), "qa_targets:\n  - name: staging\n    url: https://staging.example.com\n    credential: env:QA_PASSWORD\nchecks:\n  - name: db\n    run: make db\n    secrets: [DB_URL]\n");

  it("gives the browser run the credential its QA target names, by value only to the container, and implementing none even when a check declares one", async () => {
    withTarget();
    const s = store();
    const d: AgentDeps = { ...deps(fakeSandbox(output())), secrets: s };
    await runAgent(d, context("e2e"), "e2e");
    expect(seen?.secrets).toEqual({ QA_PASSWORD: secret });
    // the names only, so the fill helper knows which variable is the QA login and never the engine's own key
    expect(seen?.extraEnv?.LUNA_QA_CREDENTIALS).toBe("QA_PASSWORD");
    expect(JSON.stringify(seen?.input)).not.toContain(secret);
    await runAgent(d, context("implementing"), "implementing");
    expect(seen?.secrets).toBeUndefined();
    expect(seen?.extraEnv?.LUNA_QA_CREDENTIALS).toBeUndefined();
    await runAgent(d, context("triage"), "triage");
    expect(seen?.secrets).toBeUndefined();
  });

  it("tells the recorder's fixture where the timeline is and where to write timing.json, and no other pack", async () => {
    const d: AgentDeps = deps(fakeSandbox(output()));
    await runAgent(d, context("evidence"), "recording");
    expect(seen?.extraEnv).toMatchObject({ LUNA_TIMELINE: "/video-job/timeline.json", LUNA_TIMING: "/out/files/video/timing.json" });
    await runAgent(d, context("e2e"), "e2e");
    expect(seen?.extraEnv?.LUNA_TIMING).toBeUndefined();
  });

  it("ends the stage as env_broken at step secrets, naming the secret and the folder and no value, and starts no container", async () => {
    withTarget();
    let started = false;
    const d: AgentDeps = { ...deps(async (run) => ((started = true), fakeSandbox(output())(run))), secrets: store(["QA_PASSWORD"]) };
    const result = await runAgent(d, context("e2e"), "e2e");
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ escalation: "env_broken", envBroken: true, step: "secrets", names: ["QA_PASSWORD"] });
    expect(JSON.stringify(result.detail)).toContain("/home/me/.config/hardness/secrets/repo-1");
    expect(JSON.stringify(result.detail)).not.toContain(secret);
    expect(started).toBe(false);
  });
});

describe("a secret's value in what a stage returns and leaves", () => {
  const secret = ["out", "pw", "q".repeat(10)].join("-");
  it("is replaced in the answer, the summary, the events and the files the run left, for a run that had secrets", async () => {
    writeFileSync(join(repo, "luna.yaml"), "qa_targets:\n  - name: staging\n    url: https://staging.example.com\n    credential: env:QA_PASSWORD\n");
    const store = { folder: () => "/f", load: async (_r: string, names: string[]) => ({ values: Object.fromEntries(names.map((n) => [n, secret])), missing: [] }) };
    const inner = fakeSandbox(output({ summary: `typed ${secret}`, answer: { note: `pw ${secret}` } as never }), (r) => {
      mkdirSync(join(r.runDir, "out", "files"), { recursive: true });
      writeFileSync(join(r.runDir, "out", "files", "steps.jsonl"), `{"v":"${secret}"}`);
    });
    const d: AgentDeps = { ...deps(inner), secrets: store };
    const result = await runAgent(d, context("e2e"), "e2e");
    expect(JSON.stringify(result)).not.toContain(secret);
    expect(JSON.stringify(result)).toContain("[secret:QA_PASSWORD]");
    expect(readFileSync(join(stateDir, "runs", "run-1", "out", "files", "steps.jsonl"), "utf8")).toBe('{"v":"[secret:QA_PASSWORD]"}');
  });
});

describe("the browser run's one target", () => {
  const secret = ["tgt", "pw", "t".repeat(10)].join("-");
  const store = (): SecretStore & { loads: string[][] } => {
    const loads: string[][] = [];
    return { loads, folder: () => "/f", load: async (_r, names) => (loads.push([...names]), { values: Object.fromEntries(names.map((n) => [n, `${secret}-${n}`])), missing: [] }) };
  };
  const two = () => writeFileSync(join(repo, "luna.yaml"), "qa_targets:\n  - name: staging\n    url: https://staging.example.com\n    credential: env:STAGING_PW\n  - name: prod-like\n    url: https://other.example.com\n    credential: env:OTHER_PW\n");

  it("is the first declared QA target: the agent is told that one, its host is on the list, and only its credential is loaded and passed", async () => {
    two();
    const s = store();
    const requests: Array<{ targets?: string[] }> = [];
    const d: AgentDeps = { ...deps(fakeSandbox(output())), secrets: s, egress: { for: async (r) => (requests.push(r as never), { allow: [], allowPrivate: [], proxyImage: "img" }) } };
    await runAgent(d, context("e2e"), "e2e");
    expect(s.loads).toEqual([["STAGING_PW"]]);
    expect(seen?.secrets).toEqual({ STAGING_PW: `${secret}-STAGING_PW` });
    expect((seen?.input as { context: { qaTargets: Array<{ name: string }> } }).context.qaTargets.map((t) => t.name)).toEqual(["staging"]);
    expect(requests[0]!.targets).toEqual(["staging.example.com:443"]);
    expect(JSON.stringify(seen?.input)).not.toContain("OTHER_PW");
  });

  it.each(["e2e", "a11y_audit"] as const)("%s runs in the QA image, on the one target given: its host on the list, its credential loaded and passed, and no other target in the input", async (pack) => {
    two();
    const s = store();
    const requests: Array<{ targets?: string[] }> = [];
    const d: AgentDeps = { ...deps(fakeSandbox(output())), secrets: s, egress: { for: async (r) => (requests.push(r as never), { allow: [], allowPrivate: [], proxyImage: "img" }) } };
    await runAgent(d, context("e2e"), pack, { qaTarget: { name: "prod-like", baseUrl: "https://other.example.com", credential: "env:OTHER_PW" } });
    expect(seen?.image).toBe("qa-img");
    expect(requests[0]!.targets).toEqual(["other.example.com:443"]);
    expect(s.loads).toEqual([["OTHER_PW"]]);
    expect(seen?.secrets).toEqual({ OTHER_PW: `${secret}-OTHER_PW` });
    expect((seen?.input as { context: { qaTargets: Array<{ name: string }> } }).context.qaTargets.map((t) => t.name)).toEqual(["prod-like"]);
  });

  it("gives a11y_audit the repo's first target when none is named, as the browser run has it", async () => {
    two();
    const s = store();
    await runAgent({ ...deps(fakeSandbox(output())), secrets: s }, context("e2e"), "a11y_audit");
    expect(s.loads).toEqual([["STAGING_PW"]]);
    expect((seen?.input as { context: { qaTargets: Array<{ name: string }> } }).context.qaTargets.map((t) => t.name)).toEqual(["staging"]);
  });

  it("keeps every other pack out of the QA image: a decision-free stage pack still runs in the stage image", async () => {
    await runAgent(deps(fakeSandbox(output())), context("verifying"), "verifying");
    expect(seen?.image).not.toBe("qa-img");
  });

  it("is the app the machine started when it is given one: no credential, the app's network joined, and the aliases kept off the proxy", async () => {
    two();
    const s = store();
    const d: AgentDeps = { ...deps(fakeSandbox(output())), secrets: s };
    await runAgent(d, context("e2e"), "e2e", { qaTarget: { name: "app", baseUrl: "http://luna-app:4000", credential: null }, alsoJoin: ["hardness-card-app"], noProxy: ["luna-app", "db"] });
    expect((seen?.input as { context: { qaTargets: unknown[] } }).context.qaTargets).toEqual([{ name: "app", baseUrl: "http://luna-app:4000", credential: null }]);
    expect(seen?.alsoJoin).toEqual(["hardness-card-app"]);
    expect(seen?.noProxy).toEqual(["luna-app", "db"]);
    expect(seen?.secrets).toBeUndefined();
    expect(s.loads).toEqual([]);
  });
});

describe("a value kept only for redaction, and the failure paths", () => {
  const secret = ["kept", "pw", "r".repeat(10)].join("-");
  const extra = { redactValues: { APP_KEY: secret } };

  it("cleans the answer, the files and the events of an app's secret the browser run never held", async () => {
    const inner = fakeSandbox(output({ summary: `echoed ${secret}`, answer: { note: secret } as never }), (r) => {
      mkdirSync(join(r.runDir, "out", "files"), { recursive: true });
      writeFileSync(join(r.runDir, "out", "files", "trace.har"), `{"body":"${secret}"}`);
    });
    const result = await runAgent(deps(inner), context("e2e"), "e2e", extra);
    expect(seen?.secrets).toBeUndefined();
    expect(JSON.stringify(seen?.input)).not.toContain(secret);
    expect(JSON.stringify(result)).not.toContain(secret);
    expect(readFileSync(join(stateDir, "runs", "run-1", "out", "files", "trace.har"), "utf8")).toBe('{"body":"[secret:APP_KEY]"}');
  });

  it("cleans the text of a run stopped as stuck", async () => {
    const inner = fakeSandbox(output());
    const result = await runAgent(deps(async (run) => ({ ...(await inner(run)), stuck: `looped on ${secret}` })), context("e2e"), "e2e", extra);
    expect(result.outcome).toBe("fail");
    expect(JSON.stringify(result)).not.toContain(secret);
    expect(JSON.stringify(result)).toContain("[secret:APP_KEY]");
  });

  it("cleans the kept ledger of a run that timed out", async () => {
    const inner = fakeSandbox(output());
    const result = await runAgent(
      deps(async (run) => {
        const done = await inner(run);
        writeFileSync(join(run.runDir, "out", "ledger.json"), JSON.stringify({ schema: 1, slices: [{ id: 1, title: `typed ${secret}`, status: "red", commit: null }] }));
        return { ...done, timedOut: true };
      }),
      context("e2e"),
      "e2e",
      extra,
    );
    expect(JSON.stringify(result)).not.toContain(secret);
    expect(JSON.stringify(result)).toContain("[secret:APP_KEY]");
  });

  it("cleans the message of an unreadable result", async () => {
    const result = await runAgent(
      deps(async (run) => {
        mkdirSync(join(run.runDir, "out"), { recursive: true });
        writeFileSync(join(run.runDir, "out", "result.json"), `${secret} is not json`);
        return { exitCode: 0, timedOut: false, aborted: false, transcriptPath: join(run.runDir, "t.log") };
      }),
      context("e2e"),
      "e2e",
      extra,
    );
    expect(JSON.stringify(result)).not.toContain(secret);
  });
});

describe("the MCP bridge in a stage (RFC 0013)", () => {
  const declared = { name: "fixture", transport: "http" as const, url: "https://fixture.invalid/mcp", credential: { kind: "none" as const }, tools: ["echo", "shot", "boom"] };
  const grant = (tools: string[]) => [{ server: "fixture", tools }];
  const withBridge = <T>(bridge: ReturnType<typeof grant>, run: () => Promise<T>): Promise<T> => {
    const access = PACKS.triage.access as { bridge: ReturnType<typeof grant> };
    const before = access.bridge;
    access.bridge = bridge;
    return run().finally(() => {
      access.bridge = before;
    });
  };
  async function fixtureMcp(): Promise<{ mcp: Mcp; closed: () => number }> {
    const server = new McpServer({ name: "fixture", version: "1.0.0" });
    server.registerTool("echo", { description: "Echo", inputSchema: { word: z.string() } }, async ({ word }) => ({ content: [{ type: "text", text: word }] }));
    server.registerTool("shot", { description: "An image" }, async () => ({ content: [{ type: "image", data: Buffer.from("png").toString("base64"), mimeType: "image/png" }] }));
    server.registerTool("boom", { description: "Fails" }, async () => ({ isError: true, content: [{ type: "text", text: "nope" }] }));
    const [client, serverSide] = InMemoryTransport.createLinkedPair();
    await server.connect(serverSide);
    const inner = createMcp([declared], { transportFor: () => client, token: async () => null });
    let closes = 0;
    return { mcp: { ...inner, servers: () => inner.servers(), listTools: (s) => inner.listTools(s), callTool: (s, t, a) => inner.callTool(s, t, a), close: async () => void (closes += 1) }, closed: () => closes };
  }
  /** A container that makes the calls the test asks for through the mailbox, reads each answer, and then finishes. */
  const caller = (calls: Array<{ tool: string; args?: unknown; server?: string }>, answers: unknown[]) => async (run: SandboxRun): Promise<SandboxResult> => {
    run.onStarted?.("c1");
    const checks = join(run.runDir, "out", "checks");
    mkdirSync(checks, { recursive: true });
    let n = 0;
    for (const call of calls) {
      n += 1;
      writeFileSync(join(checks, `mcp-request-a1b2c3d4-${n}.json`), JSON.stringify({ n, server: call.server ?? "fixture", tool: call.tool, args: call.args ?? {} }));
      const file = join(checks, `mcp-answer-a1b2c3d4-${n}.json`);
      for (let i = 0; i < 400 && !existsSync(file); i++) await new Promise((r) => setTimeout(r, 10));
      answers.push(JSON.parse(readFileSync(file, "utf8")));
    }
    seen = run;
    return fakeSandbox(output())(run);
  };
  const mcpDeps = (sandbox: (run: SandboxRun) => Promise<SandboxResult>, mcp: Mcp, emitted: Array<[string, Record<string, unknown>]> = []) => ({
    deps: { ...deps(sandbox), mcpFor: () => mcp, watchEvery: 5 } as AgentDeps,
    ctx: { ...context("triage"), emit: async (kind: string, payload: Record<string, unknown>) => void emitted.push([kind, payload]) } as StageContext,
  });

  it("fills StageInput.bridge from the grants, mounts /design read-only, and answers a call with the result as data", async () => {
    const { mcp, closed } = await fixtureMcp();
    const answers: unknown[] = [];
    const emitted: Array<[string, Record<string, unknown>]> = [];
    const { deps: d, ctx } = mcpDeps(caller([{ tool: "echo", args: { word: "hi" } }], answers), mcp, emitted);
    await withBridge(grant(["echo"]), () => runAgent(d, ctx, "triage"));
    const input = seen?.input as { bridge: Array<{ server: string; tool: string; name: string }> };
    expect(input.bridge.map((b) => [b.server, b.tool, b.name])).toEqual([["fixture", "echo", "fixture_echo"]]);
    expect(extraMounts(seen!)).toContainEqual({ host: join(seen!.runDir, "design"), container: "/design", readOnly: true });
    expect(answers).toEqual([{ ok: true, text: '<data source="fixture.echo">hi</data>', images: [], truncated: false }]);
    const row = emitted.find(([kind]) => kind === "design.mcp_call")![1];
    expect(row).toMatchObject({ server: "fixture", tool: "echo", n: 1, outcome: "ok", bytes: 2 });
    expect(row.argsSha256).toMatch(/^[0-9a-f]{64}$/);
    expect(closed()).toBe(1);
  });

  it("scans a bridged call's arguments on the machine: a secret is refused, and an untrusted card in block mode is held with source machine", async () => {
    const { mcp } = await fixtureMcp();
    const answers: unknown[] = [];
    const bounds = { notes: [], egress: [], image: [], seccomp: null, runtime: { default: "runc", untrusted: "runc" }, maxPids: 1024, splitCache: true, guard: { trusted: "block", untrusted: "block", blockSeverity: "high" } };
    const { deps: d, ctx } = mcpDeps(caller([{ tool: "echo", args: { word: ["OPENAI_API_KEY=sk", "proj", "abcdefghijklmnopqrstuvwxyz0123456789ABCD"].join("-") } }], answers), mcp);
    const stranger = { ...ctx, task: { ...ctx.task, id: `mb-${Math.random()}`, source: { kind: "github", repo: "o/a", number: 9, url: "u", authorAssociation: "NONE" } } } as unknown as StageContext;
    const withBounds = { ...d, mcpUntrusted: "allow", policies: { for: async () => ({ ...DEFAULT_POLICY, bounds }) } } as unknown as AgentDeps;
    const result = await withBridge(grant(["echo"]), () => runAgent(withBounds, stranger, "triage"));
    expect(answers).toEqual([{ ok: false, error: "The stage guard blocked this call. Do not try another way to do it." }]);
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ escalation: "guard_blocked", guard: { blocked: 1, sources: ["machine"] } });
  });

  it("makes the /design folder before the container starts, so the daemon does not create it as root (L1-5)", async () => {
    const { mcp } = await fixtureMcp();
    let existed: boolean | undefined;
    const sandbox = async (run: SandboxRun) => ((existed = existsSync(join(run.runDir, "design"))), fakeSandbox(output())(run));
    const { deps: d, ctx } = mcpDeps(sandbox, mcp);
    await withBridge(grant(["echo"]), () => runAgent(d, ctx, "triage"));
    expect(existed).toBe(true);
  });

  it("closes the run's client when the /design folder cannot be made", async () => {
    const { mcp, closed } = await fixtureMcp();
    const { deps: d, ctx } = mcpDeps(fakeSandbox(output()), mcp);
    // a file where the folder should go: the machine's mkdir fails after the client is open
    const blocked = { ...d, mcpFor: () => (mkdirSync(join(d.stateDir, "runs", ctx.runId), { recursive: true }), writeFileSync(join(d.stateDir, "runs", ctx.runId, "design"), ""), mcp) } as AgentDeps;
    await withBridge(grant(["echo"]), () => runAgent(blocked, ctx, "triage").catch(() => {}));
    expect(closed()).toBe(1);
  });

  it("writes an image under <runDir>/design and names it by its /design path", async () => {
    const { mcp } = await fixtureMcp();
    const answers: unknown[] = [];
    const { deps: d, ctx } = mcpDeps(caller([{ tool: "shot" }], answers), mcp);
    await withBridge(grant(["shot"]), () => runAgent(d, ctx, "triage"));
    expect(answers).toEqual([{ ok: true, text: '<data source="fixture.shot"></data>', images: ["/design/a1b2c3d4-1-0.png"], truncated: false }]);
    expect(readFileSync(join(seen!.runDir, "design", "a1b2c3d4-1-0.png"), "utf8")).toBe("png");
  });

  it("refuses a tool the run was not given, whatever the request says, and logs it", async () => {
    const { mcp } = await fixtureMcp();
    const answers: unknown[] = [];
    const emitted: Array<[string, Record<string, unknown>]> = [];
    const { deps: d, ctx } = mcpDeps(caller([{ tool: "boom" }, { tool: "echo", server: "other" }], answers), mcp, emitted);
    await withBridge(grant(["echo"]), () => runAgent(d, ctx, "triage"));
    expect(answers).toEqual([{ ok: false, error: "fixture.boom is not available in this run" }, { ok: false, error: "other.echo is not available in this run" }]);
    expect(emitted.map(([, p]) => p.outcome)).toEqual(["refused", "refused"]);
  });

  it("turns a failing tool into an error answer and an error row", async () => {
    const { mcp } = await fixtureMcp();
    const answers: unknown[] = [];
    const emitted: Array<[string, Record<string, unknown>]> = [];
    const { deps: d, ctx } = mcpDeps(caller([{ tool: "boom" }], answers), mcp, emitted);
    await withBridge(grant(["boom"]), () => runAgent(d, ctx, "triage"));
    expect(answers).toEqual([{ ok: false, error: '<data source="fixture.boom">nope</data>' }]);
    expect(emitted[0]![1]).toMatchObject({ tool: "boom", outcome: "error" });
  });

  it("says why a server gave no tool, and starts without a bridge", async () => {
    const notes: string[] = [];
    const { deps: d, ctx } = mcpDeps(fakeSandbox(output()), noTokenMcp([declared]));
    await withBridge(grant(["echo"]), () => runAgent(d, { ...ctx, note: async (t) => void notes.push(t) }, "triage"));
    expect((seen?.input as { bridge: unknown[] }).bridge).toEqual([]);
    expect(notes).toContain("fixture: not logged in (pnpm mcp login fixture)");
    expect(extraMounts(seen!).some((m) => m.container === "/design")).toBe(false);
  });

  it("gives an untrusted card no bridged tools, and says so", async () => {
    const { mcp } = await fixtureMcp();
    const notes: string[] = [];
    const { deps: d, ctx } = mcpDeps(fakeSandbox(output()), mcp);
    const untrusted = { ...ctx, task: { ...ctx.task, source: { kind: "github", authorAssociation: "NONE" } }, note: async (t: string) => void notes.push(t) } as unknown as StageContext;
    await withBridge(grant(["echo"]), () => runAgent(d, untrusted, "triage"));
    expect((seen?.input as { bridge: unknown[] }).bridge).toEqual([]);
    expect(notes).toContain("untrusted card: no bridged tools");
  });

  it("gives no bridge to a repo whose luna.yaml turns design off, and narrows by its servers otherwise", async () => {
    const { mcp } = await fixtureMcp();
    const policy = (design: unknown) => ({ policies: { for: async () => ({ ...DEFAULT_POLICY, design }) } as never });
    const off = { ...mcpDeps(fakeSandbox(output()), mcp).deps, ...policy("off") };
    await withBridge(grant(["echo"]), () => runAgent(off, context("triage"), "triage"));
    expect((seen?.input as { bridge: unknown[] }).bridge).toEqual([]);
    const narrowed = { ...mcpDeps(fakeSandbox(output()), mcp).deps, ...policy({ servers: { fixture: { tools: ["boom"] } } }) };
    await withBridge(grant(["echo", "boom"]), () => runAgent(narrowed, context("triage"), "triage"));
    expect((seen?.input as { bridge: Array<{ tool: string }> }).bridge.map((b) => b.tool)).toEqual(["boom"]);
  });

  it("neither connects nor mounts for a pack with no grants, and closes the run's client when it has some", async () => {
    let made = 0;
    const d = { ...deps(fakeSandbox(output())), mcpFor: () => (made += 1, noTokenMcp()) } as AgentDeps;
    await runAgent(d, context("triage"), "triage");
    expect(made).toBe(0);
    expect(extraMounts(seen!).some((m) => m.container === "/design")).toBe(false);
  });
});

describe("the ui-designer's own run (RFC 0013, phase 5)", () => {
  const SLICE = 3;
  const helperFor = (base: string, over: Record<string, unknown> = {}) => ({
    slice: { id: SLICE, title: "The card page", touchpoints: ["page.tsx"], acceptance: ["the page renders"] },
    message: "build the page",
    base,
    locks: { mine: ["page.tsx"], theirs: ["api.ts"] },
    attempt: 1 as const,
    ...over,
  });
  /** The card's workspace W on `task/card`, and the helper's fresh workspace M' beside it, as the coordinator makes them. */
  async function made() {
    writeFileSync(join(repo, "api.ts"), "api\n");
    writeFileSync(join(repo, "page.tsx"), "page\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "files");
    const cardPath = join(root, "worktrees", "card");
    await ensureClone(repo, { branch: "task/card", path: cardPath });
    const base = await headCommit(cardPath);
    const ws = await helperWorkspace.make(cardPath, base, context("implementing").task.id, SLICE, 1);
    return { cardPath, base, ws: { path: ws.path, branch: ws.branch } };
  }
  const helperContext = (over: Partial<StageContext> = {}): StageContext => ({ ...context("implementing"), engine: "claude:sonnet", ...over });
  /** A container that lets `act` work in the folder, bundles what it committed as the factory does, and ends. */
  const box = (act: (run: SandboxRun) => Promise<void> | void = () => {}) => async (run: SandboxRun): Promise<SandboxResult> => {
    seen = run;
    run.onStarted?.("c1");
    mkdirSync(join(run.runDir, "out", "bundles"), { recursive: true });
    const started = agent(run.worktree, "rev-parse", "HEAD");
    await act(run);
    if (agent(run.worktree, "rev-parse", "HEAD") !== started) agent(run.worktree, "bundle", "create", join(run.runDir, "out", "bundles", "1.bundle"), `${started}..HEAD`);
    writeFileSync(join(run.runDir, "out", "result.json"), JSON.stringify(output()));
    writeFileSync(join(run.runDir, "out", "events.jsonl"), "");
    return { exitCode: 0, timedOut: false, aborted: false, transcriptPath: join(run.runDir, "t.log") };
  };
  const commitPage = (run: SandboxRun, file = "page.tsx") => {
    writeFileSync(join(run.worktree, file), "page v2\n");
    agent(run.worktree, "add", "-A");
    agent(run.worktree, "commit", "-q", "-m", "ui");
    return agent(run.worktree, "rev-parse", "HEAD");
  };
  const input = () => seen!.input as unknown as StageInput;

  it("runs in the helper's workspace: its commits land on luna-helper-<slice> there, the card's branch is untouched, nothing is published and the task keeps its workspace", async () => {
    const { cardPath, base, ws } = await made();
    let tip = "";
    const result = await runAgent(deps(box((run) => void (tip = commitPage(run)))), helperContext(), "ui_design", { workspace: ws, helper: helperFor(base) });
    expect(result.outcome).toBe("pass");
    expect(seen!.worktree).toBe(ws.path);
    expect(git(ws.path, "rev-parse", "refs/heads/luna-helper-3")).toBe(tip);
    expect(git(cardPath, "rev-parse", "refs/heads/task/card")).toBe(base);
    expect(() => git(repo, "rev-parse", "--verify", "refs/heads/luna-helper-3")).toThrow();
    expect(() => git(repo, "rev-parse", "--verify", "refs/heads/task/card")).toThrow();
    expect(result.workspace).toBeUndefined();
  });

  it("gives the helper no session folder of the implementer's: it never resumes or writes the implementer's trail", async () => {
    const { base, ws } = await made();
    await runAgent(deps(box()), helperContext(), "ui_design", { workspace: ws, helper: helperFor(base) });
    expect(seen!.sessionMount).toBeUndefined();
    expect((seen!.mounts ?? []).some((m) => m.host.includes(`${sep}session`))).toBe(false);
  });
  it("starts from the helper's context: its slice and locks, the plan with the approved spec, the design and a ledger of its one slice", async () => {
    const { base, ws } = await made();
    const design = { refs: [{ kind: "figma", url: "https://figma.com/file/x" }] } as never;
    await runAgent(deps(box()), helperContext(), "ui_design", { workspace: ws, helper: helperFor(base), design });
    expect(input().pack).toBe("ui_design");
    expect(input().context.helper).toEqual(helperFor(base));
    expect(input().context.design).toEqual(design);
    expect(input().context.ledger).toEqual({ schema: 1, slices: [{ id: SLICE, title: "The card page", status: "pending", commit: null }] });
    expect(input().task.branch).toBe("luna-helper-3");
  });

  it("measures the helper's scope from the base it started at, plans only its slice's files and locks the implementer's", async () => {
    const { base, ws } = await made();
    const asked: Array<{ planned?: string[] }> = [];
    let scope: { facts: { changed: string[]; lockedTouched: Array<{ path: string; owner: string }> } } | undefined;
    const sandbox = box(async (run) => {
      commitPage(run, "api.ts");
      // the factory bundles a commit as it lands, before the machine is asked about it
      agent(run.worktree, "bundle", "create", join(run.runDir, "out", "bundles", "1.bundle"), "HEAD~1..HEAD");
      const checks = join(run.runDir, "out", "checks");
      mkdirSync(checks, { recursive: true });
      writeFileSync(join(checks, "scope-request.json"), JSON.stringify({ diffSummary: "ui", outOfMap: [] }));
      const file = join(checks, "scope.json");
      for (let i = 0; i < 400 && !existsSync(file); i++) await new Promise((r) => setTimeout(r, 10));
      scope = JSON.parse(readFileSync(file, "utf8"));
    });
    const decide = (async (_pack: string, check: { planned?: string[] }) => (asked.push(check), null)) as never;
    await runAgent({ ...deps(sandbox), decide, watchEvery: 5 } as AgentDeps, helperContext(), "ui_design", { workspace: ws, helper: helperFor(base) });
    expect(scope?.facts.changed).toEqual(["api.ts"]);
    expect(scope?.facts.lockedTouched).toEqual([{ path: "api.ts", owner: "implementer" }]);
  });

  it("only syncs the importer when its slice commits: no checkpoint push, and the commit still arrives", async () => {
    const { base, ws } = await made();
    const hostExec = vi.fn(async () => ({ code: 0, stdout: "", stderr: "" }));
    let tip = "";
    const sandbox = box(async (run) => {
      tip = commitPage(run);
      writeFileSync(join(run.runDir, "out", "ledger.json"), JSON.stringify({ schema: 1, slices: [{ id: SLICE, title: "The card page", status: "committed", commit: tip }] }));
      await new Promise((r) => setTimeout(r, 150));
    });
    await runAgent({ ...deps(sandbox), hostExec, watchEvery: 5 }, helperContext(), "ui_design", { workspace: ws, helper: helperFor(base) });
    expect(hostExec).not.toHaveBeenCalled();
    expect(git(ws.path, "rev-parse", "refs/heads/luna-helper-3")).toBe(tip);
  });

  describe("its engine and effort", () => {
    it("runs on the implementer's engine when the pack allows it", async () => {
      const { base, ws } = await made();
      await runAgent(deps(box()), helperContext({ engine: "claude:opus" }), "ui_design", { workspace: ws, helper: helperFor(base) });
      expect(input().engine).toBe("claude:opus");
    });

    it("runs on the pack's default when the implementer's engine is not one the pack allows", async () => {
      const { base, ws } = await made();
      await runAgent(deps(box()), helperContext({ engine: "codex:sol" }), "ui_design", { workspace: ws, helper: helperFor(base) });
      expect(input().engine).toBe(PACKS.ui_design.engines.default);
    });

    it("runs at the effort the repo's luna.yaml sets for the implementer", async () => {
      const { base, ws } = await made();
      writeFileSync(join(repo, "luna.yaml"), "effort:\n  implementing: high\n");
      await runAgent(deps(box()), helperContext(), "ui_design", { workspace: ws, helper: helperFor(base) });
      expect(input().effort).toBe("high");
    });

    it("keeps the pack's own effort when the repo sets none", async () => {
      const { base, ws } = await made();
      await runAgent(deps(box()), helperContext(), "ui_design", { workspace: ws, helper: helperFor(base) });
      expect(input().effort).toBeUndefined();
    });
  });

  it("runs a read-only review pass in a workspace of its own: the card's folder and repository are never touched, nothing is recorded on the task, and a writable pack is refused one", async () => {
    const { cardPath } = await made();
    const sentinel = join(cardPath, "sentinel");
    writeFileSync(sentinel, "mine");
    const before = existsSync(join(cardPath, ".git"));
    const ws = { path: `${cardPath}.review`, branch: "luna-review/pass-1" };
    await ensureClone(repo, ws);
    const review = { pr: { repo: "o/a", number: 1, url: "u", title: "t", body: null, author: "a", baseRef: "main", headRef: "h" }, diff: "d", files: [], existingComments: [] } as never;
    const result = await runAgent(deps(box()), context("reviewing"), "review_security", { workspace: ws, review });
    expect(result.outcome).toBe("pass");
    expect(seen!.worktree).toBe(ws.path);
    expect(result.workspace).toBeUndefined();
    expect(readFileSync(sentinel, "utf8")).toBe("mine");
    expect(existsSync(join(cardPath, ".git"))).toBe(before);
    expect(existsSync(join(ws.path, ".git"))).toBe(true);
    expect(input().pack).toBe("review_security");
    expect(input().context.review).toEqual(review);
    const refused = await runAgent(deps(box()), context("implementing"), "implementing", { workspace: ws });
    expect(refused.outcome).toBe("fail");
    expect(JSON.stringify(refused.detail)).toContain("refusing to run implementing in a workspace the caller made");
  });

  describe("one of Build's parallel writers (RFC 0014)", () => {
    const slices = [1, 2, 3].map((n) => ({ title: `Step ${n}`, est_loc: 10, touchpoints: n === 3 ? ["page.tsx"] : [`src/${n}.ts`], acceptance: ["works"] }));
    const ledger = { schema: 1 as const, slices: [{ id: 3, title: "Step 3", status: "pending" as const, commit: null }] };
    const writer = { steps: [3], locked: ["api.ts"], ledger };
    const approved = [{ id: "a1", kind: "awaiting_approval", decision: "approved", requested: { brief: "b", criteria: ["c"], assumptions: [], slices } }] as never;
    const writerContext = (runId: string, over: Partial<StageContext> = {}): StageContext => ({ ...context("implementing"), approvals: approved, runId, ...over });

    it("works in the workspace it is given, on its own steps and ledger, without the card's session, helper, history or record", async () => {
      const { cardPath, base, ws } = await made();
      let history = 0;
      const pushed: string[] = [];
      const containers: string[] = [];
      let tip = "";
      const result = await runAgent({ ...deps(box((run) => void (tip = commitPage(run)))), history: async () => (history++, { ledger: null, runs: [] }), hostExec: (async (...a: unknown[]) => (pushed.push(String(a)), { code: 0, stdout: "", stderr: "" })) as never } as AgentDeps, writerContext("run-1-writer-3", { subStarted: async (f) => void containers.push(f.container) }), "implementing", { workspace: ws, writer });
      expect(result.detail?.error ?? null).toBeNull();
      expect(result.outcome).toBe("pass");
      expect(result.workspace).toBeUndefined();
      expect(seen!.worktree).toBe(ws.path);
      expect(seen!.sessionMount).toBeUndefined();
      expect(await headCommit(ws.path)).toBe(tip);
      expect(await headCommit(cardPath)).toBe(base);
      expect(history).toBe(0);
      expect(pushed).toEqual([]);
      expect(containers).toEqual([seen!.name]);
      expect(input().context.writer).toEqual({ steps: [3], locked: ["api.ts"] });
      expect(input().context.ledger).toEqual(ledger);
      expect(input().context.delegation).toMatchObject({ available: false });
      expect((input().plan!.slices as typeof slices)[2]).toEqual(slices[2]);
      expect((input().plan!.slices as typeof slices)[0]).toMatchObject({ title: "Step 1", touchpoints: [] });
    });

    it("gives two writers of one card and attempt two containers and two run folders", async () => {
      const { cardPath, base, ws } = await made();
      const second = await helperWorkspace.make(cardPath, base, context("implementing").task.id, 1, 1);
      const runs: Array<[string, string]> = [];
      const note = box((run) => void runs.push([run.name, run.runDir]));
      await Promise.all([runAgent(deps(note), writerContext("run-1-writer-3"), "implementing", { workspace: ws, writer }), runAgent(deps(note), writerContext("run-1-writer-1"), "implementing", { workspace: second, writer: { ...writer, steps: [1] } })]);
      expect(new Set(runs.map(([name]) => name)).size).toBe(2);
      expect(new Set(runs.map(([, dir]) => dir)).size).toBe(2);
    });

    it("fails a writer that commits a file another writer holds", async () => {
      const { ws } = await made();
      const result = await runAgent(deps(box((run) => void commitPage(run, "api.ts"))), writerContext("run-1-writer-3"), "implementing", { workspace: ws, writer });
      expect(result.outcome).toBe("fail");
      expect(JSON.stringify(result.findings)).toContain("another agent holds");
    });

    it("keeps nothing of an escalated writer and leaves the task's own folder alone", async () => {
      const { ws } = await made();
      const stop = async (run: SandboxRun) => {
        const ended = await box((r) => void writeFileSync(join(r.worktree, "half.ts"), "half\n"))(run);
        writeFileSync(join(run.runDir, "out", "result.json"), JSON.stringify(output({ schema: 2 as const, outcome: "escalated" as const, summary: "s", answer: { kind: "escalated", summary: "s", reason: "r", options: [] } })));
        return ended;
      };
      const result = await runAgent(deps(stop), writerContext("run-1-writer-3"), "implementing", { workspace: ws, writer });
      expect(result.outcome).toBe("escalated");
      expect(result.detail?.keptSandbox).toBeUndefined();
    });
  });

  it("runs a review pass on the engine and effort the risk read suggests, unless luna.yaml names them", async () => {
    const { cardPath } = await made();
    const review = { pr: { repo: "o/a", number: 1, url: "u", title: "t", body: null, author: "a", baseRef: "main", headRef: "h" }, diff: "d", files: [], existingComments: [] } as never;
    const suggested = { engine: "claude:haiku" as const, effort: "low" as const };
    const pass = async (n: number) => {
      const ws = { path: `${cardPath}-pass-${n}.review`, branch: `luna-review/pass-${n}` };
      await ensureClone(repo, ws);
      // A store of its own each pass: the repo's settings are imported from its file the first time a store sees it.
      await runAgent({ ...deps(box()), policies: new PolicyStore() }, { ...context("reviewing"), suggested }, "review_security", { workspace: ws, review });
      return seen!.input as unknown as StageInput;
    };
    const suggestedRun = await pass(1);
    expect(suggestedRun.engine).toBe("claude:haiku");
    expect(suggestedRun.effort).toBe("low");
    writeFileSync(join(repo, "luna.yaml"), "engines:\n  review_security: claude:opus\neffort:\n  review_security: high\n");
    const named = await pass(2);
    expect(named.engine).toBe("claude:opus");
    expect(named.effort).toBe("high");
  });

  it("names the container of each run in a workspace of its own apart, so the shards of one pack never collide on one name", async () => {
    const { cardPath } = await made();
    const review = { pr: { repo: "o/a", number: 1, url: "u", title: "t", body: null, author: "a", baseRef: "main", headRef: "h" }, diff: "d", files: [], existingComments: [] } as never;
    const names: string[] = [];
    for (const n of [1, 2]) {
      const ws = { path: `${cardPath}-shard-${n}.review`, branch: `luna-review/shard-${n}` };
      await ensureClone(repo, ws);
      await runAgent(deps(box()), { ...context("reviewing"), runId: `r1-shard-${n}` }, "reviewing", { workspace: ws, review });
      names.push(seen!.name);
    }
    expect(names[0]).not.toBe(names[1]);
    for (const name of names) expect(name).toMatch(/^hardness-[0-9a-f]{8}-reviewing-1-[0-9a-f]{6}$/);
  });
});

describe("the implementer's side of the ui-designer (RFC 0013, phase 5)", () => {
  const FIGMA = "https://www.figma.com/design/ABCDEFGHIJ1234/Page?node-id=1-2";
  const uiPlan = { brief: "b", criteria: [], assumptions: [], slices: [{ title: "The page", est_loc: 20, touchpoints: ["page.tsx"], acceptance: ["it renders"] }] };
  const apiPlan = { ...uiPlan, slices: [{ title: "The api", est_loc: 20, touchpoints: ["api.ts"], acceptance: ["it answers"] }] };
  const withPlan = (plan: unknown, over: Partial<StageContext> = {}, description = `Build it. ${FIGMA}`): StageContext => {
    const base = context("implementing");
    return {
      ...base,
      engine: "claude:sonnet",
      task: { ...base.task, description } as never,
      approvals: [{ id: "ap1", kind: "awaiting_approval", decision: "approved", requested: plan } as never],
      ...over,
    };
  };
  const input = () => seen!.input as unknown as StageInput;
  const policies = (over: Record<string, unknown> = {}) => ({ policies: { for: async () => ({ ...DEFAULT_POLICY, ...over }) } as never });
  /** A coordinator that records what it was built with and answers as told. */
  function coordinator(over: Partial<import("../helper-runs.ts").HelperRuns> = {}) {
    const built: Array<import("../helper-runs.ts").HelperRunsDeps> = [];
    const calls: string[] = [];
    const runs: import("../helper-runs.ts").HelperRuns = {
      onHelperRequest: async (r) => ({ ok: true, handle: `h/${r.slice}`, branch: "refs/luna/helper/x", base: "b", locks: ["page.tsx"] }),
      onPickRequest: async () => ({ ok: false, error: "no" }),
      onPickAck: async () => ({ ok: false, reason: "no" }),
      afterRun: async (outcome) => (calls.push(`afterRun ${outcome}`), null),
      cancel: async () => void calls.push("cancel"),
      idle: async () => {},
      picked: () => new Set<string>(),
      delegatedLocks: () => [],
      delegatedLockSets: () => [],
      status: () => null,
      ...over,
    };
    return { runs, built, calls, factory: (d: import("../helper-runs.ts").HelperRunsDeps) => (built.push(d), runs) };
  }
  const commitWeb = () => {
    for (const [file, text] of [["index.html", "<html></html>\n"], ["page.tsx", "page\n"], ["api.ts", "api\n"]] as const) writeFileSync(join(repo, file), text);
    git(repo, "add", "-A");
    git(repo, "commit", "-q", "-m", "web");
  };
  const run = (d: Partial<AgentDeps>, context: StageContext, extra = {}) => runAgent({ ...deps(fakeSandbox(output())), ...d } as AgentDeps, context, "implementing", extra);

  it("says the implementer may delegate when the card has a design, a UI slice and budget, and builds the coordinator before the container starts", async () => {
    commitWeb();
    const c = coordinator();
    let builtBeforeStart = false;
    const sandbox = async (r: SandboxRun) => ((builtBeforeStart = c.built.length === 1), fakeSandbox(output())(r));
    await run({ helperRuns: c.factory, sandbox }, withPlan(uiPlan));
    expect(builtBeforeStart).toBe(true);
    expect(input().context.delegation).toEqual({ available: true, helper: { role: "ui-designer", engine: "claude:sonnet" } });
    const d = c.built[0]!;
    expect(d).toMatchObject({ taskId: context("implementing").task.id, signal: expect.any(AbortSignal) });
    expect(d.outDir).toBe(join(seen!.runDir, "out"));
    expect(d.branch).toMatch(/^task\//);
  });

  it("gives the coordinator the machine's facts: the plan, the card's design, the budget, and the tests commit's files as protected", async () => {
    commitWeb();
    const c = coordinator();
    const budget = async () => ({ spent: false, minutesLeft: 40, tokens: null, tokensCounted: false, minutes: 0, limits: { max_tokens: 1, max_minutes: 40 }, } as never);
    await run({ helperRuns: c.factory, design: { budget } }, withPlan(uiPlan, { budgetMinutes: 30 }), { testsFiles: ["t.test.ts"], scenarioTests: [{ scenario: "S1", file: "t.test.ts" }], inlineTests: ["lib.rs"] });
    const d = c.built[0]!;
    const facts = await d.facts();
    expect(facts.slices.map((s) => s.touchpoints)).toEqual([["page.tsx"]]);
    expect(facts.webRoots).toEqual([""]);
    expect(facts.designRef).toEqual({ refs: [{ fileKey: "ABCDEFGHIJ1234", nodeIds: ["1:2"], page: null, from: "issue" }] });
    expect(facts).toMatchObject({ designOff: false, implementerEngine: "claude:sonnet", repoEngine: null, designBudget: { spent: false, minutesLeft: 40 }, protectedPaths: ["t.test.ts"] });
    expect(facts.implementerMinutesLeft).toBeGreaterThan(29);
    expect(facts.implementerMinutesLeft).toBeLessThanOrEqual(30);
    expect(d.runExtra()).toMatchObject({ scenarioTests: [{ scenario: "S1", file: "t.test.ts" }], testsFiles: ["t.test.ts"], inlineTests: ["lib.rs"] });
    expect(d.priorPicked).toBeDefined();
  });

  it("answers the container's helper request through the build watch", async () => {
    commitWeb();
    const c = coordinator();
    const answers: unknown[] = [];
    const sandbox = async (r: SandboxRun) => {
      r.onStarted?.("c1");
      const checks = join(r.runDir, "out", "checks");
      mkdirSync(checks, { recursive: true });
      writeFileSync(join(checks, "helper-request-a1b2c3d4-1.json"), JSON.stringify({ n: 1, slice: 1, message: "go" }));
      const file = join(checks, "helper-answer-a1b2c3d4-1.json");
      for (let i = 0; i < 400 && !existsSync(file); i++) await new Promise((res) => setTimeout(res, 10));
      answers.push(JSON.parse(readFileSync(file, "utf8")));
      return fakeSandbox(output())(r);
    };
    await run({ helperRuns: c.factory, sandbox, watchEvery: 5 }, withPlan(uiPlan));
    expect(answers).toEqual([{ ok: true, handle: expect.stringContaining("/1"), branch: "refs/luna/helper/x", base: "b", locks: ["page.tsx"] }]);
  });

  it("says no and builds nothing when the repo turns design off", async () => {
    commitWeb();
    const c = coordinator();
    await run({ helperRuns: c.factory, ...policies({ design: "off" }) }, withPlan(uiPlan));
    expect(input().context.delegation).toEqual({ available: false, reason: "design is off for this repo" });
    expect(c.built).toHaveLength(0);
  });

  it.each([
    ["the card has no design reference", uiPlan, "no design here", "the card has no design reference"],
    ["the plan has no pure UI slice", apiPlan, `Build it. ${FIGMA}`, "no slice of the plan is a pure UI slice"],
  ])("says no and builds nothing when %s", async (_why, plan, description, reason) => {
    commitWeb();
    const c = coordinator();
    await run({ helperRuns: c.factory }, withPlan(plan, {}, description));
    expect(input().context.delegation).toEqual({ available: false, reason });
    expect(c.built).toHaveLength(0);
  });

  it("says no and builds nothing when the host's git is older than 2.40 (L7-6)", async () => {
    commitWeb();
    const c = coordinator();
    await run({ helperRuns: c.factory, gitProblem: async () => "git 2.39 is older than 2.40: the helper's pick is not available" }, withPlan(uiPlan));
    expect(input().context.delegation).toEqual({ available: false, reason: "git is too old for the helper's pick: git 2.39 is older than 2.40: the helper's pick is not available" });
    expect(c.built).toHaveLength(0);
  });

  it("says no when the design budget is spent", async () => {
    commitWeb();
    const c = coordinator();
    const budget = async () => ({ spent: "minutes", minutesLeft: 0 }) as never;
    await run({ helperRuns: c.factory, design: { budget } }, withPlan(uiPlan));
    expect(input().context.delegation).toEqual({ available: false, reason: "the design budget is spent" });
    expect(c.built).toHaveLength(0);
  });

  it("lands the helper after a pass, before the run's result is used; a merge_conflict overrides whatever the agent answered", async () => {
    commitWeb();
    const c = coordinator({ afterRun: async (o) => (c.calls.push(`afterRun ${o}`), { escalate: "merge_conflict", reason: "slice 1 conflicts in a.ts" }), status: () => ({ slice: 1, state: "merge_conflict", attempt: 2 }) });
    const result = await run({ helperRuns: c.factory }, withPlan(uiPlan));
    expect(c.calls).toEqual(["afterRun pass"]);
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ escalation: "merge_conflict", escalationFact: "merge_conflict", reason: "slice 1 conflicts in a.ts", options: [], helper: { slice: 1, state: "merge_conflict", attempt: 2 } });
  });

  it("overrides a failed answer with merge_conflict too", async () => {
    commitWeb();
    const c = coordinator({ afterRun: async () => ({ escalate: "merge_conflict", reason: "r" }) });
    const result = await run({ helperRuns: c.factory, sandbox: fakeSandbox(output({ ok: false, outcome: "fail", error: "x" })) }, withPlan(uiPlan));
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ escalation: "merge_conflict", escalationFact: "merge_conflict" });
  });

  it("tells afterRun the run failed when the guard holds an untrusted card, so no helper commit lands on it", async () => {
    commitWeb();
    const c = coordinator();
    const inner = fakeSandbox(output());
    const sandbox = async (r: SandboxRun): Promise<SandboxResult> => {
      const journalPath = join(mkdtempSync(join(tmpdir(), "journal-")), "calls.jsonl");
      writeFileSync(journalPath, `${JSON.stringify({ id: 1, time: 1, verdict: "blocked", tool: "Bash", arguments: "{}", reason: "r", signals: [], judge: null, model: "m", task: "t" })}\n`);
      return { ...(await inner(r)), guard: { journalPath } };
    };
    const base = withPlan(uiPlan);
    const stranger = { ...base, task: { ...base.task, source: { kind: "github", repo: "o/a", number: 9, url: "u", authorAssociation: "NONE" } } } as unknown as StageContext;
    const result = await run({ helperRuns: c.factory, sandbox }, stranger);
    expect(result.detail).toMatchObject({ escalation: "guard_blocked" });
    expect(c.calls).toEqual(["afterRun fail"]);
  });

  it("escalates guard_blocked after a pass and after a failed answer", async () => {
    commitWeb();
    for (const sandbox of [fakeSandbox(output()), fakeSandbox(output({ ok: false, outcome: "fail", error: "x" }))]) {
      const held = coordinator({ afterRun: async () => ({ escalate: "guard_blocked", reason: "The stage guard blocked a tool call." }) });
      const result = await run({ helperRuns: held.factory, sandbox }, withPlan(uiPlan));
      expect(result.outcome).toBe("escalated");
      expect(result.detail).toMatchObject({ escalation: "guard_blocked", escalationFact: "guard_blocked", reason: "The stage guard blocked a tool call." });
    }
  });

  it("escalates design_budget only after a pass", async () => {
    commitWeb();
    const spent = () => coordinator({ afterRun: async () => ({ escalate: "design_budget", reason: "spent" }) });
    const passed = spent();
    const ok = await run({ helperRuns: passed.factory }, withPlan(uiPlan));
    expect(ok.outcome).toBe("escalated");
    expect(ok.detail).toMatchObject({ escalation: "design_budget", escalationFact: "design_budget", reason: "spent", options: [] });
    const failed = spent();
    const bad = await run({ helperRuns: failed.factory, sandbox: fakeSandbox(output({ ok: false, outcome: "fail", error: "x" })) }, withPlan(uiPlan));
    expect(bad.outcome).toBe("fail");
    expect(bad.detail).not.toHaveProperty("escalationFact");
  });

  it("tells afterRun the run failed when the container timed out, and cancels the helper before the credential is released", async () => {
    commitWeb();
    const { credentials, log } = (() => {
      const log: string[] = [];
      const credentials: Credentials = { check: async () => ({ available: true }), prepare: async () => ({ env: {}, mounts: [], release: async () => void log.push("release") }) };
      return { credentials, log };
    })();
    const c = coordinator({ cancel: async () => void log.push("cancel"), afterRun: async (o) => (log.push(`afterRun ${o}`), null), status: () => ({ slice: 1, state: "cancelled", attempt: 1 }) });
    const sandbox = async (): Promise<SandboxResult> => ({ exitCode: 1, timedOut: true, aborted: false, transcriptPath: join(root, "t.log") });
    const result = await run({ helperRuns: c.factory, credentials, sandbox }, withPlan(uiPlan));
    expect(log.indexOf("cancel")).toBeGreaterThan(-1);
    expect(log.indexOf("cancel")).toBeLessThan(log.indexOf("release"));
    expect(log).toContain("afterRun fail");
    expect(result.outcome).toBe("fail");
    expect(result.detail).toMatchObject({ helper: { slice: 1, state: "cancelled", attempt: 1 } });
  });

  it("leaves a run with no helper as it was: no helper detail, no coordinator call at all when nothing is delegable", async () => {
    commitWeb();
    const c = coordinator();
    const result = await run({ helperRuns: c.factory }, withPlan(apiPlan));
    expect(result.detail).not.toHaveProperty("helper");
    expect(c.calls).toEqual([]);
  });
});

describe("the tool-call guard on the machine (RFC 0012, Track C)", () => {
  const bounds = (trusted: string, untrusted: string, severity = "high") => ({ notes: [], egress: [], image: [], seccomp: null, runtime: { default: "runc", untrusted: "runc" }, maxPids: 1024, splitCache: true, guard: { trusted, untrusted, blockSeverity: severity } });
  const stranger = (ctx: StageContext): StageContext => ({ ...ctx, task: { ...ctx.task, id: `tg-${Math.random()}`, source: { kind: "github", repo: "o/a", number: 9, url: "u", authorAssociation: "NONE" } } as unknown as TaskRow });
  const withPolicy = (b: ReturnType<typeof bounds>, sandbox: (run: SandboxRun) => Promise<SandboxResult>, over: Partial<AgentDeps> = {}): AgentDeps => ({ ...deps(sandbox), policies: { for: async () => ({ ...DEFAULT_POLICY, bounds: b }) } as never, ...over });
  const guardIn = (run: SandboxRun) => (run.input as unknown as StageInput).context.guard;
  const call = (over: Record<string, unknown> = {}) => JSON.stringify({ kind: "guard.call", at: "2026-01-01T00:00:00Z", payload: { id: "t1", tool: "Bash", verdict: "blocked", findings: [{ id: "luna.env.dump", severity: "high", title: "dumps the environment" }], judge: "none", reason: "The stage guard blocked this call.", ...over } });
  /** A sandbox whose container leaves these lines in events.jsonl, as the factory's gate does. */
  const leaving = (lines: string[]) => {
    const inner = fakeSandbox(output());
    return async (run: SandboxRun): Promise<SandboxResult> => {
      const ended = await inner(run);
      writeFileSync(join(run.runDir, "out", "events.jsonl"), `${lines.join("\n")}\n`);
      return ended;
    };
  };
  const judgeLink = (over: Record<string, unknown> = {}) => {
    const opened: Array<[string, string, string]> = [];
    let closed = 0;
    const reviews: Array<{ request: unknown; text: string }> = [];
    return {
      opened,
      reviews,
      closed: () => closed,
      link: {
        port: 4319,
        available: async () => false,
        availableFor: async () => true,
        register: () => "tok",
        revoke: () => {},
        openRun: (runId: string, taskId: string, trust: string) => (opened.push([runId, taskId, trust]), { review: async (request: unknown, text: string) => (reviews.push({ request, text }), { verdict: "allow" as const, reason: "Allowed by the judge." }), close: () => void (closed += 1) }),
        ...over,
      } as unknown as NonNullable<AgentDeps["guardJudge"]>,
    };
  };

  it("hands the stage its policy in context.guard even with no relay and no guard image", async () => {
    await runAgent(withPolicy(bounds("log", "block", "high"), fakeSandbox(output())), stranger(context("triage")), "triage");
    expect(guardIn(seen!)).toEqual({ trust: "untrusted", mode: "block", blockSeverity: "medium", judge: false, failClosed: true });
    await runAgent(withPolicy(bounds("log", "block", "high"), fakeSandbox(output())), context("triage"), "triage");
    expect(guardIn(seen!)).toEqual({ trust: "trusted", mode: "log", blockSeverity: "high", judge: false, failClosed: false });
    expect(seen!.guardAnswers).toBeUndefined();
  });

  it("gives a run with a judge a read-only answer folder of its own, path in context.guard.answers, removed with the run", async () => {
    const j = judgeLink();
    let folderDuring = false;
    const sandbox = async (run: SandboxRun) => {
      folderDuring = run.guardAnswers !== undefined && existsSync(run.guardAnswers);
      return fakeSandbox(output())(run);
    };
    await runAgent(withPolicy(bounds("log", "block", "high"), sandbox, { guardJudge: j.link }), stranger(context("triage")), "triage");
    expect(guardIn(seen!)).toEqual({ trust: "untrusted", mode: "block", blockSeverity: "high", judge: true, failClosed: true, answers: "/guard-answers" });
    expect(seen!.guardAnswers).toBe(join(stateDir, "runs", "run-1", "guard-answers"));
    expect(folderDuring).toBe(true);
    expect(existsSync(seen!.guardAnswers!)).toBe(false);
    expect(j.opened).toEqual([["run-1", expect.any(String), "untrusted"]]);
    expect(j.closed()).toBe(1);
  });

  it("closes the run's judge and removes the folder when the container fails", async () => {
    const j = judgeLink();
    const failing = async (run: SandboxRun): Promise<SandboxResult> => {
      seen = run;
      throw new Error("boom");
    };
    await expect(runAgent(withPolicy(bounds("log", "block", "high"), failing, { guardJudge: j.link }), stranger(context("triage")), "triage")).rejects.toThrow("boom");
    expect(j.closed()).toBe(1);
    expect(existsSync(seen!.guardAnswers!)).toBe(false);
  });

  it("gives no judge, and no folder, in log mode or without a Jev credential", async () => {
    const j = judgeLink();
    await runAgent(withPolicy(bounds("log", "log", "high"), fakeSandbox(output()), { guardJudge: j.link }), stranger(context("triage")), "triage");
    expect(guardIn(seen!)).toMatchObject({ judge: false });
    expect(seen!.guardAnswers).toBeUndefined();
    const none = judgeLink({ availableFor: async () => false });
    await runAgent(withPolicy(bounds("log", "block", "high"), fakeSandbox(output()), { guardJudge: none.link }), stranger(context("triage")), "triage");
    expect(guardIn(seen!)).toMatchObject({ judge: false, blockSeverity: "medium" });
    expect(none.opened).toEqual([]);
  });

  it("answers a guard request in the answer folder, with the machine's own task text", async () => {
    const j = judgeLink();
    const nonce = "0a1b2c3d";
    let answer: unknown = null;
    const sandbox = async (run: SandboxRun) => {
      run.onStarted?.("c1");
      mkdirSync(join(run.runDir, "out", "checks"), { recursive: true });
      writeFileSync(join(run.runDir, "out", "checks", `guard-request-${nonce}-1.json`), JSON.stringify({ nonce, n: 1, tool: "Bash", args: "env", findings: [{ id: "luna.env.dump", severity: "medium", title: "dumps the environment" }], task: "FORGED TASK" }));
      const file = join(run.guardAnswers!, `guard-answer-${nonce}-1.json`);
      for (let i = 0; i < 200 && !existsSync(file); i++) await new Promise((r) => setTimeout(r, 10));
      answer = existsSync(file) ? JSON.parse(readFileSync(file, "utf8")) : null;
      return fakeSandbox(output())(run);
    };
    const ctx = stranger(context("triage"));
    await runAgent({ ...withPolicy(bounds("log", "block", "high"), sandbox, { guardJudge: j.link }), watchEvery: 10 }, ctx, "triage");
    expect(answer).toEqual({ verdict: "allow", reason: "Allowed by the judge.", requestHash: expect.stringMatching(/^[0-9a-f]{64}$/) });
    expect(j.reviews[0]!.text).toBe(`${ctx.task.title}\n${ctx.task.description}`);
    expect(j.reviews[0]!.text).not.toContain("FORGED");
  });

  it("holds an untrusted card whose events.jsonl has a blocked guard.call: escalated, guard_blocked, source factory", async () => {
    const emitted: Array<[string, Record<string, unknown>]> = [];
    const ctx = { ...stranger(context("implementing")), emit: async (kind: string, payload: Record<string, unknown>) => void emitted.push([kind, payload]) } as StageContext;
    const result = await runAgent(withPolicy(bounds("log", "block", "high"), leaving([call(), call({ verdict: "suspicious", judge: "allow" })])), ctx, "implementing");
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ escalation: "guard_blocked", reason: "The stage guard blocked 1 tool call(s).", guard: { blocked: 1, sources: ["factory"] } });
    expect(emitted.filter(([k]) => k.startsWith("guard."))).toEqual([
      ["guard.blocked", { id: 1, tool: "Bash", source: "factory", signals: [{ id: "luna.env.dump", severity: "high", title: "dumps the environment" }], reason: "The stage guard blocked this call.", judge: "none" }],
      ["guard.suspicious", expect.objectContaining({ id: 2, source: "factory", judge: "allow" })],
    ]);
  });

  describe("a post-run check that fails closed", () => {
    const withJournal = (journal: { entries: unknown[]; skipped: number; truncated: boolean }) => (sandboxDeps: AgentDeps): AgentDeps => ({ ...sandboxDeps, sandboxPort: { ...sandboxDeps.sandboxPort, readGuardCalls: async () => journal } as never });
    const resultWith = (error: string) => async (run: SandboxRun): Promise<SandboxResult> => {
      mkdirSync(join(run.runDir, "out"), { recursive: true });
      writeFileSync(join(run.runDir, "out", "result.json"), JSON.stringify({ ok: false, outcome: "fail", error }));
      return { exitCode: 1, timedOut: false, aborted: false, transcriptPath: join(run.runDir, "t.log") };
    };

    it("holds an untrusted card in block mode when the factory's journal was cut", async () => {
      const d = withJournal({ entries: [], skipped: 0, truncated: true })(withPolicy(bounds("log", "block", "high"), fakeSandbox(output())));
      const result = await runAgent(d, stranger(context("implementing")), "implementing");
      expect(result.detail).toMatchObject({ escalation: "guard_blocked", guard: { sources: ["factory"] } });
    });

    it("holds an untrusted card in block mode when the factory's journal has a line it could not read", async () => {
      const d = withJournal({ entries: [], skipped: 1, truncated: false })(withPolicy(bounds("log", "block", "high"), fakeSandbox(output())));
      const result = await runAgent(d, stranger(context("implementing")), "implementing");
      expect(result.detail).toMatchObject({ escalation: "guard_blocked" });
    });

    it("holds when the factory's own result says the guard ended the run, even with no notice and an empty journal", async () => {
      const d = withPolicy(bounds("log", "block", "high"), resultWith(GUARD_RUN_ENDED));
      const result = await runAgent(d, stranger(context("implementing")), "implementing");
      expect(result.detail).toMatchObject({ escalation: "guard_blocked", guard: { sources: ["factory"] } });
    });

    it("never holds a trusted card or a log-mode run for these, and never holds for an ordinary error", async () => {
      const cut = { entries: [], skipped: 1, truncated: true };
      const trusted = await runAgent(withJournal(cut)(withPolicy(bounds("block", "block", "high"), resultWith(GUARD_RUN_ENDED))), context("triage"), "triage");
      expect(trusted.detail).not.toMatchObject({ escalation: "guard_blocked" });
      const logged = await runAgent(withJournal(cut)(withPolicy(bounds("log", "log", "high"), resultWith(GUARD_RUN_ENDED))), stranger(context("triage")), "triage");
      expect(logged.detail).not.toMatchObject({ escalation: "guard_blocked" });
      const plain = await runAgent(withPolicy(bounds("log", "block", "high"), resultWith("the model gave up")), stranger(context("triage")), "triage");
      expect(plain.detail).not.toMatchObject({ escalation: "guard_blocked" });
    });
  });

  it("only records a blocked call of a trusted card, and a flagged call in log mode holds nobody", async () => {
    const trusted = await runAgent(withPolicy(bounds("block", "block", "high"), leaving([call()])), context("triage"), "triage");
    expect(trusted.detail).not.toMatchObject({ escalation: "guard_blocked" });
    const logged = await runAgent(withPolicy(bounds("log", "log", "high"), leaving([call({ verdict: "flagged" })])), stranger(context("triage")), "triage");
    expect(logged.detail).not.toMatchObject({ escalation: "guard_blocked" });
  });

  it("counts both layers: the sources name each, and at most 20 events are logged across them", async () => {
    const safe = (id: number) => JSON.stringify({ id, verdict: "blocked", tool: "Bash", reason: "x", signals: [] });
    const sandbox = async (run: SandboxRun) => {
      const ended = await leaving([...Array.from({ length: 14 }, () => call({ verdict: "flagged" })), call()])(run);
      const journalPath = join(mkdtempSync(join(tmpdir(), "journal-")), "calls.jsonl");
      writeFileSync(journalPath, `${Array.from({ length: 10 }, (_, i) => safe(i + 1)).join("\n")}\n`);
      return { ...ended, guard: { journalPath } };
    };
    const emitted: Array<[string, Record<string, unknown>]> = [];
    const ctx = { ...stranger(context("triage")), emit: async (kind: string, payload: Record<string, unknown>) => void emitted.push([kind, payload]) } as StageContext;
    const result = await runAgent(withPolicy(bounds("log", "block", "high"), sandbox), ctx, "triage");
    expect(result.detail).toMatchObject({ escalation: "guard_blocked", guard: { blocked: 11, sources: ["safeagents", "factory"] } });
    expect(emitted.filter(([k]) => k === "guard.blocked" || k === "guard.flagged")).toHaveLength(20);
    expect(emitted.filter(([k]) => k === "guard.more")).toEqual([["guard.more", { more: 5 }]]);
  });

  describe("the block notice", () => {
    const notice = (nonce = "0a1b2c3d", n = 1) => `guard-block-${nonce}-${n}.json`;
    /** A container that writes a notice, then runs on until the machine stops it (its signal aborts). */
    const noticing = (name: string) => async (run: SandboxRun): Promise<SandboxResult> => {
      seen = run;
      run.onStarted?.("c1");
      mkdirSync(join(run.runDir, "out", "checks"), { recursive: true });
      writeFileSync(join(run.runDir, "out", "checks", name), "{}");
      const stopped = await new Promise<boolean>((resolve) => {
        if (run.signal?.aborted) return resolve(true);
        run.signal?.addEventListener("abort", () => resolve(true), { once: true });
        setTimeout(() => resolve(false), 3_000);
      });
      return { exitCode: stopped ? 137 : 0, timedOut: false, aborted: stopped, transcriptPath: join(run.runDir, "t.log") };
    };

    it("stops the container of an untrusted card in block mode and ends the stage escalated, guard_blocked, whatever the events say", async () => {
      const result = await runAgent({ ...withPolicy(bounds("log", "block", "high"), noticing(notice())), watchEvery: 10 }, stranger(context("implementing")), "implementing");
      expect(result.outcome).toBe("escalated");
      expect(result.detail).toMatchObject({ escalation: "guard_blocked", guard: { sources: ["factory"], notice: true } });
    });

    it("never stops a trusted card or an untrusted card in log mode: a notice only makes the outcome stricter", async () => {
      const trusted = await runAgent({ ...withPolicy(bounds("block", "block", "high"), noticing(notice())), watchEvery: 10 }, context("triage"), "triage");
      expect(trusted.detail).not.toMatchObject({ escalation: "guard_blocked" });
      expect(seen!.signal?.aborted).toBe(false);
      const logged = await runAgent({ ...withPolicy(bounds("log", "log", "high"), noticing(notice())), watchEvery: 10 }, stranger(context("triage")), "triage");
      expect(logged.detail).not.toMatchObject({ escalation: "guard_blocked" });
    }, 15_000);

    it("imports no slice and pushes nothing for a commit that lands next to a notice", async () => {
      const container = async (run: SandboxRun): Promise<SandboxResult> => {
        seen = run;
        run.onStarted?.("c1");
        mkdirSync(join(run.runDir, "out", "checks"), { recursive: true });
        // The ledger and the notice appear before the watch's next look: one tick holds both.
        writeFileSync(join(run.runDir, "out", "ledger.json"), JSON.stringify({ schema: 1, slices: [{ id: 1, title: "one", status: "committed", commit: "abc" }] }));
        writeFileSync(join(run.runDir, "out", "checks", notice()), "{}");
        await new Promise<void>((resolve) => (run.signal?.aborted ? resolve() : (run.signal?.addEventListener("abort", () => resolve(), { once: true }), void setTimeout(resolve, 3_000))));
        return { exitCode: 137, timedOut: false, aborted: true, transcriptPath: join(run.runDir, "t.log") };
      };
      let syncs = 0;
      const git = { ...gitPort, bundleImporter: (o: Parameters<typeof gitPort.bundleImporter>[0]) => { const real = gitPort.bundleImporter(o)!; return { ...real, sync: async () => (syncs += 1, real.sync()) }; } };
      const hostExec = vi.fn(async () => ({ code: 0, stdout: "", stderr: "" }));
      const result = await runAgent({ ...withPolicy(bounds("log", "block", "high"), container), git, hostExec, watchEvery: 10 } as unknown as AgentDeps, stranger(context("implementing")), "implementing");
      expect(result.detail).toMatchObject({ escalation: "guard_blocked", guard: { notice: true } });
      expect(syncs).toBe(0);
      expect(hostExec).not.toHaveBeenCalled();
    });

    it("ignores a notice that an earlier container left", async () => {
      const old = async (run: SandboxRun) => {
        mkdirSync(join(run.runDir, "out", "checks"), { recursive: true });
        return fakeSandbox(output())(run);
      };
      const result = await runAgent({ ...withPolicy(bounds("log", "block", "high"), old), watchEvery: 10 }, stranger(context("triage")), "triage");
      expect(result.detail).not.toMatchObject({ escalation: "guard_blocked" });
    });
  });
});
