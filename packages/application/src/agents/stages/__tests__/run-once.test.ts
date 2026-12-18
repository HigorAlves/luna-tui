import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { GUARD_RUN_ENDED, MachinePolicySchema, type StageInput } from "@hardness/contracts";
import { describe, expect, it, vi } from "vitest";

import { CredentialWaitError, NoCredentialError, type PrepareWait } from "@application/shared/ports/credentials.ts";
import type { SandboxResult, SandboxRun } from "@application/shared/ports/sandbox.ts";
import { buildJiraIntakeInput } from "@hardness/domain/pipeline";
import { PolicyStore } from "@application/projects/policy.ts";
import { outputError, runPackOnce } from "../run-once.ts";

const input: StageInput = buildJiraIntakeInput({ key: "PLAT-1", url: "https://a.atlassian.net/browse/PLAT-1", summary: "Login page", description: "", issueType: null, priority: null, labels: [], dueAt: null, comments: [], repoPath: null }, "claude:sonnet");
const result = { schema: 3, ok: true, outcome: "pass", summary: "", answer: { items: [] }, needsInput: null, requested: [], findings: [], artifacts: [], slices: { done: 0, total: 0 }, commit: null, usage: { turns: 1, costUsd: null, durationMs: 5, model: "m" }, error: null, rateLimited: false, resetsAt: null };

function setup(leave: string | null, over: Partial<SandboxResult> = {}, extraEnv?: Record<string, string>) {
  const runDir = mkdtempSync(join(tmpdir(), "run-once-"));
  const seen: SandboxRun[] = [];
  const released: string[] = [];
  const credentials = {
    prepare: async (engine: string) => ({ env: { TOKEN: "t" }, mounts: [], release: async () => void released.push(engine) }),
  };
  const sandbox = async (run: SandboxRun): Promise<SandboxResult> => {
    seen.push(run);
    mkdirSync(join(run.runDir, "out"), { recursive: true });
    if (leave !== null) writeFileSync(join(run.runDir, "out", "result.json"), leave);
    return { exitCode: 3, timedOut: false, aborted: false, transcriptPath: "", ...over };
  };
  const go = () => runPackOnce({ name: "c", image: "img", runDir, worktree: join(runDir, "work"), input, engine: "claude:haiku", labels: { luna: "x" }, extraEnv }, { credentials, sandbox });
  return { go, seen, released };
}

describe("runPackOnce", () => {
  it("runs read-only with only the engine's credential, releases it, and reads the result back", async () => {
    const { go, seen, released } = setup(JSON.stringify(result));
    const run = await go();
    expect(run.error).toBeNull();
    expect(run.output?.answer).toEqual({ items: [] });
    expect(seen[0]).toMatchObject({ name: "c", image: "img", writable: false, gitDir: null, timeoutMs: input.limits.timeoutMs, credential: { env: { TOKEN: "t" }, mounts: [] }, labels: { luna: "x" } });
    expect(released).toEqual(["claude:haiku"]);
  });

  it("sizes the container by the machine's sandbox policy for an untrusted input: runtime, process limit, seccomp, cpu and memory", async () => {
    const machinePolicy = MachinePolicySchema.parse({ limits: { max_cpu: 1, max_memory_gb: 2, max_pids: 200 }, runtime: { untrusted: "runsc" }, seccomp: "/etc/luna/s.json" });
    const policies = new PolicyStore({ warn: () => {}, machinePolicy });
    const runDir = mkdtempSync(join(tmpdir(), "run-once-"));
    const seen: SandboxRun[] = [];
    const sandbox = async (run: SandboxRun): Promise<SandboxResult> => (seen.push(run), { exitCode: 0, timedOut: false, aborted: false, transcriptPath: "" });
    const credentials = { prepare: async () => ({ env: {}, mounts: [], release: async () => {} }) };
    const base = { name: "c", image: "img", runDir, worktree: runDir, input, engine: "claude:haiku" as const, labels: {} };
    await runPackOnce(base, { credentials, sandbox, policies });
    expect(seen[0]!.limits).toMatchObject({ cpu: 1, memoryGb: 2, pids: 200, seccomp: "/etc/luna/s.json", runtime: "runsc", cacheTrust: "untrusted" });
    await runPackOnce({ ...base, trust: "trusted" }, { credentials, sandbox, policies });
    expect(seen[1]!.limits).toMatchObject({ pids: 200, cacheTrust: "trusted" });
    expect(seen[1]!.limits).not.toHaveProperty("runtime");
    await runPackOnce(base, { credentials, sandbox });
    expect(seen[2]!.limits).toBeUndefined();
  });

  it("mounts the folders it is handed read-only, and none when it has none", async () => {
    const runDir = mkdtempSync(join(tmpdir(), "run-once-m-"));
    const sandbox = vi.fn(async (_run: unknown) => ({ exitCode: 0, timedOut: false, aborted: false, transcriptPath: "" }));
    const credentials = { prepare: async () => ({ env: {}, mounts: [], release: async () => {} }) };
    const base = { name: "c", image: "img", runDir, worktree: join(runDir, "work"), input, engine: "claude:haiku" as const, labels: {} };
    await runPackOnce({ ...base, mounts: [{ host: "/h/evidence", container: "/evidence", readOnly: true }] }, { credentials, sandbox: sandbox as never });
    expect((sandbox.mock.calls[0]![0] as { mounts?: unknown }).mounts).toEqual([{ host: "/h/evidence", container: "/evidence", readOnly: true }]);
    await runPackOnce(base, { credentials, sandbox: sandbox as never });
    expect(sandbox.mock.calls[1]![0]).not.toHaveProperty("mounts");
  });

  it("hands the run's extra env to the container, and an empty one when none is given", async () => {
    const withEnv = setup(JSON.stringify(result), {}, { A: "1" });
    await withEnv.go();
    expect(withEnv.seen[0]!.extraEnv).toEqual({ A: "1" });
    const without = setup(JSON.stringify(result));
    await without.go();
    expect(without.seen[0]!.extraEnv).toEqual({});
  });

  it("says why when there is no readable result", async () => {
    expect((await setup(null).go()).error).toBe("the container left no result (exit code 3)");
    expect((await setup("{").go()).error).toBe("unreadable result: not JSON");
    expect((await setup("{}").go()).error).toMatch(/^unreadable result: /);
    expect((await setup(null, { aborted: true }).go()).error).toBe("aborted");
    expect((await setup(null, { timedOut: true }).go()).error).toBe("timed out after 5 minutes");
  });

  it("waits for a held credential within the pack's timeout; one held past it is the run's error, a missing one still rejects", async () => {
    const runDir = mkdtempSync(join(tmpdir(), "run-once-"));
    const waits: Array<PrepareWait | undefined> = [];
    const once = (error: Error) =>
      runPackOnce(
        { name: "c", image: "img", runDir, worktree: runDir, input, engine: "codex:luna", labels: {} },
        {
          credentials: {
            prepare: async (_engine, _dir, wait) => {
              waits.push(wait);
              throw error;
            },
          },
          sandbox: async () => {
            throw new Error("no container should start");
          },
        },
      );
    expect(await once(new CredentialWaitError("waited 3 min for the Codex login"))).toEqual({ output: null, error: "waited 3 min for the Codex login", credentialBusy: true });
    expect(waits[0]).toMatchObject({ timeoutMs: input.limits.timeoutMs });
    await expect(once(new NoCredentialError("no Codex login"))).rejects.toThrow(/no Codex login/);
  });

  it("names a failed result's error, else its summary", () => {
    expect(outputError({ ...result, ok: false, error: "boom" } as never)).toBe("boom");
    expect(outputError({ ...result, ok: false, error: { code: 1 } } as never)).toBe('{"code":1}');
    expect(outputError({ ...result, ok: false, summary: "s" } as never)).toBe("s");
  });
});

describe("runPackOnce's list", () => {
  it("asks for the pack list (no repository) of the engine's owner and hands it to the sandbox; without a policy it passes none", async () => {
    const { seen, released: _ } = setup(JSON.stringify(result));
    const runDir = mkdtempSync(join(tmpdir(), "run-once-"));
    const asked: unknown[] = [];
    const spec = { allow: ["api.anthropic.com:443"], allowPrivate: [], proxyImage: "img" };
    const sandbox = async (run: SandboxRun): Promise<SandboxResult> => {
      seen.push(run);
      mkdirSync(join(run.runDir, "out"), { recursive: true });
      writeFileSync(join(run.runDir, "out", "result.json"), JSON.stringify(result));
      return { exitCode: 0, timedOut: false, aborted: false, transcriptPath: "" };
    };
    const credentials = { prepare: async () => ({ env: {}, mounts: [], release: async () => {} }) };
    await runPackOnce({ name: "c", image: "img", runDir, worktree: join(runDir, "work"), input, engine: "claude:haiku", labels: {} }, { credentials, sandbox, egress: { for: async (r) => (asked.push(r), spec) } });
    expect(asked).toEqual([{ repoPath: null, kind: "pack", owners: ["claude"] }]);
    expect(seen.at(-1)?.egress).toEqual(spec);
    await runPackOnce({ name: "c", image: "img", runDir, worktree: join(runDir, "work"), input, engine: "claude:haiku", labels: {} }, { credentials, sandbox });
    expect(seen.at(-1)?.egress).toBeUndefined();
  });
});

describe("runPackOnce for a pack that needs GitHub", () => {
  it("asks for the github list when the pack says so", async () => {
    const runDir = mkdtempSync(join(tmpdir(), "run-once-"));
    const asked: unknown[] = [];
    const sandbox = async (run: SandboxRun): Promise<SandboxResult> => {
      mkdirSync(join(run.runDir, "out"), { recursive: true });
      writeFileSync(join(run.runDir, "out", "result.json"), JSON.stringify(result));
      return { exitCode: 0, timedOut: false, aborted: false, transcriptPath: "" };
    };
    const credentials = { prepare: async () => ({ env: {}, mounts: [], release: async () => {} }) };
    await runPackOnce({ name: "c", image: "img", runDir, worktree: join(runDir, "work"), input, engine: "claude:haiku", labels: {}, egressKind: "github" }, { credentials, sandbox, egress: { for: async (r) => (asked.push(r), { allow: [], allowPrivate: [], proxyImage: "img" }) } });
    expect(asked).toEqual([{ repoPath: null, kind: "github", owners: ["claude"] }]);
  });
});

describe("runPackOnce for an eval", () => {
  it("can ask for the list a real run of the pack gets (kind agent) instead of the pack list", async () => {
    const runDir = mkdtempSync(join(tmpdir(), "run-once-"));
    const asked: unknown[] = [];
    const sandbox = async (run: SandboxRun): Promise<SandboxResult> => {
      mkdirSync(join(run.runDir, "out"), { recursive: true });
      writeFileSync(join(run.runDir, "out", "result.json"), JSON.stringify(result));
      return { exitCode: 0, timedOut: false, aborted: false, transcriptPath: "" };
    };
    const credentials = { prepare: async () => ({ env: {}, mounts: [], release: async () => {} }) };
    await runPackOnce({ name: "c", image: "img", runDir, worktree: join(runDir, "work"), input, engine: "claude:haiku", labels: {}, egressKind: "agent" }, { credentials, sandbox, egress: { for: async (r) => (asked.push(r), { allow: [], allowPrivate: [], proxyImage: "img" }) } });
    expect(asked).toEqual([{ repoPath: null, kind: "agent", owners: ["claude"] }]);
  });
});

describe("runPackOnce with bridged tools, a QA image and a QA target (RFC 0013)", () => {
  const credentials = { prepare: async () => ({ env: {}, mounts: [], release: async () => {} }) };
  const tools = [{ server: "figma", tool: "get_design_context", name: "figma_get_design_context", description: "d", inputSchema: {} }];
  const waitFor = async (ok: () => boolean) => {
    for (let i = 0; i < 100 && !ok(); i++) await new Promise((r) => setTimeout(r, 20));
    if (!ok()) throw new Error("timed out waiting");
  };

  it("serves the bridged tools of the run through the mailbox, mounts /design and closes the client", async () => {
    const runDir = mkdtempSync(join(tmpdir(), "once-"));
    const closed = vi.fn(async () => {});
    const callTool = vi.fn(async () => ({ ok: true as const, text: "frame", images: [], truncated: false }));
    const mcp = { servers: () => [], listTools: async () => [], callTool, close: closed };
    const rows: unknown[] = [];
    let seen: SandboxRun | undefined;
    const sandbox = async (run: SandboxRun): Promise<SandboxResult> => {
      seen = run;
      // the container's side: one bridged call, then the result
      mkdirSync(join(runDir, "out", "checks"), { recursive: true });
      writeFileSync(join(runDir, "out", "checks", "mcp-request-abcd1234-1.json"), JSON.stringify({ n: 1, server: "figma", tool: "get_design_context", args: { nodeId: "1:2" } }));
      await waitFor(() => existsSync(join(runDir, "out", "checks", "mcp-answer-abcd1234-1.json")));
      writeFileSync(join(runDir, "out", "result.json"), JSON.stringify(result));
      return { exitCode: 0, timedOut: false, aborted: false, transcriptPath: "" };
    };
    const out = await runPackOnce(
      { name: "c", image: "img", runDir, worktree: runDir, input: { ...input }, engine: "claude:haiku", labels: {}, bridge: { tools, mcp, designDir: join(runDir, "design"), log: (r) => void rows.push(r) } },
      { credentials, sandbox },
    );
    expect(out.error).toBeNull();
    expect((seen!.input as { bridge: unknown[] }).bridge).toEqual(tools);
    expect(seen!.mounts).toContainEqual({ host: join(runDir, "design"), container: "/design", readOnly: true });
    expect(callTool).toHaveBeenCalledWith("figma", "get_design_context", { nodeId: "1:2" });
    expect(JSON.parse(readFileSync(join(runDir, "out", "checks", "mcp-answer-abcd1234-1.json"), "utf8"))).toMatchObject({ ok: true, text: expect.stringContaining("frame") });
    expect(rows).toEqual([expect.objectContaining({ server: "figma", tool: "get_design_context", outcome: "ok" })]);
    expect(closed).toHaveBeenCalledOnce();
  });

  it("closes the client when the sandbox throws", async () => {
    const runDir = mkdtempSync(join(tmpdir(), "once-"));
    const closed = vi.fn(async () => {});
    const mcp = { servers: () => [], listTools: async () => [], callTool: async () => ({ ok: false as const, error: "x" }), close: closed };
    await expect(
      runPackOnce({ name: "c", image: "img", runDir, worktree: runDir, input, engine: "claude:haiku", labels: {}, bridge: { tools, mcp, designDir: join(runDir, "design"), log: () => {} } }, { credentials, sandbox: async () => { throw new Error("docker down"); } }),
    ).rejects.toThrow("docker down");
    expect(closed).toHaveBeenCalledOnce();
  });

  it("closes the client when the run ends before the sandbox starts: no credential, a held one, a refused egress list or policy", async () => {
    const closeAfter = async (deps: Omit<Parameters<typeof runPackOnce>[1], "sandbox">) => {
      const runDir = mkdtempSync(join(tmpdir(), "once-"));
      const closed = vi.fn(async () => {});
      const mcp = { servers: () => [], listTools: async () => [], callTool: async () => ({ ok: false as const, error: "x" }), close: closed };
      await runPackOnce({ name: "c", image: "img", runDir, worktree: runDir, input, engine: "claude:haiku", labels: {}, bridge: { tools, mcp, designDir: join(runDir, "design"), log: () => {} } }, { ...deps, sandbox: async () => { throw new Error("docker down"); } }).catch(() => {});
      return closed;
    };
    const held = { prepare: async () => { throw new CredentialWaitError("held"); } };
    const missing = { prepare: async () => { throw new NoCredentialError("claude:haiku"); } };
    expect(await closeAfter({ credentials: missing })).toHaveBeenCalledOnce();
    expect(await closeAfter({ credentials: held })).toHaveBeenCalledOnce();
    expect(await closeAfter({ credentials, egress: { for: async () => { throw new Error("no list"); } } as never })).toHaveBeenCalledOnce();
    expect(await closeAfter({ credentials, policies: { for: async () => { throw new Error("no policy"); } } as never })).toHaveBeenCalledOnce();
  });

  it("runs in the image it is given, with the QA target's hosts, the secret values and the networks it is handed", async () => {
    const runDir = mkdtempSync(join(tmpdir(), "once-"));
    const asked: unknown[] = [];
    let seen: SandboxRun | undefined;
    const sandbox = async (run: SandboxRun): Promise<SandboxResult> => ((seen = run), { exitCode: 0, timedOut: false, aborted: false, transcriptPath: "" });
    await runPackOnce(
      { name: "c", image: "hardness-runner-qa:dev", runDir, worktree: runDir, input, engine: "claude:haiku", labels: {}, egressKind: "agent", egressTargets: ["staging.example.com"], secrets: { QA_PASSWORD: "pw" }, alsoJoin: ["net-app"], noProxy: ["luna-app"], redactValues: { K: "v" } },
      { credentials, sandbox, egress: { for: async (r) => (asked.push(r), { allow: [], allowPrivate: [], proxyImage: "img" }) } },
    );
    expect(seen!.image).toBe("hardness-runner-qa:dev");
    expect(asked).toEqual([{ repoPath: null, kind: "agent", owners: ["claude"], targets: ["staging.example.com"] }]);
    expect(seen).toMatchObject({ secrets: { QA_PASSWORD: "pw" }, alsoJoin: ["net-app"], noProxy: ["luna-app"], redactValues: { K: "v" } });
  });

  it("passes none of these to the sandbox when it is given none", async () => {
    let seen: SandboxRun | undefined;
    const runDir = mkdtempSync(join(tmpdir(), "once-"));
    await runPackOnce({ name: "c", image: "img", runDir, worktree: runDir, input, engine: "claude:haiku", labels: {} }, { credentials, sandbox: async (r) => ((seen = r), { exitCode: 0, timedOut: false, aborted: false, transcriptPath: "" }) });
    for (const key of ["mounts", "secrets", "alsoJoin", "noProxy", "redactValues"]) expect(seen).not.toHaveProperty(key);
    expect((seen!.input as { bridge: unknown[] }).bridge).toEqual([]);
  });
});

describe("runPackOnce for a pack that writes (an eval of implementing, verifying, ...)", () => {
  const done = async (run: SandboxRun): Promise<SandboxResult> => {
    mkdirSync(join(run.runDir, "out"), { recursive: true });
    writeFileSync(join(run.runDir, "out", "result.json"), JSON.stringify(result));
    return { exitCode: 0, timedOut: false, aborted: false, transcriptPath: "" };
  };

  it("mounts /work writable with the git identity it is handed; read-only with no identity by default; never a git dir", async () => {
    const runDir = mkdtempSync(join(tmpdir(), "run-once-w-"));
    const seen: SandboxRun[] = [];
    const credentials = { prepare: async () => ({ env: {}, mounts: [], release: async () => {} }) };
    const base = { name: "c", image: "img", runDir, worktree: join(runDir, "work"), input, engine: "claude:haiku" as const, labels: {} };
    await runPackOnce({ ...base, writable: true, gitIdentity: { name: "evals", email: "evals@example.invalid" } }, { credentials, sandbox: async (r) => (seen.push(r), done(r)) });
    expect(seen[0]).toMatchObject({ writable: true, gitDir: null, gitIdentity: { name: "evals", email: "evals@example.invalid" } });
    await runPackOnce(base, { credentials, sandbox: async (r) => (seen.push(r), done(r)) });
    expect(seen[1]).toMatchObject({ writable: false, gitDir: null });
    expect(seen[1]).not.toHaveProperty("gitIdentity");
  });

  it("with helpers on, prepares each helper's credential on another engine too, adds its owner to the list and releases both", async () => {
    const runDir = mkdtempSync(join(tmpdir(), "run-once-h-"));
    const released: string[] = [];
    const asked: Array<{ owners: string[] }> = [];
    let seen: SandboxRun | undefined;
    const credentials = {
      prepare: async (engine: string) => ({ env: { [engine.startsWith("codex") ? "CODEX" : "CLAUDE"]: "x" }, mounts: [], release: async () => void released.push(engine) }),
      check: async () => ({ available: true as const }),
    };
    const verifying = { ...input, pack: "verifying" as const, stage: "verifying" as const };
    await runPackOnce(
      { name: "c", image: "img", runDir, worktree: runDir, input: verifying, engine: "claude:opus", labels: {}, egressKind: "agent", helperCredentials: true },
      { credentials, sandbox: async (r) => ((seen = r), done(r)), egress: { for: async (r) => (asked.push(r as never), { allow: [], allowPrivate: [], proxyImage: "img" }) } },
    );
    expect(seen!.credential.env).toEqual({ CLAUDE: "x", CODEX: "x" });
    expect(asked[0]!.owners.sort()).toEqual(["claude", "codex"]);
    expect(released.sort()).toEqual(["claude:opus", "codex:sol"]);
  });

  it("without helpers, a pack with a helper on another engine gets only its own engine's credential (as before)", async () => {
    const runDir = mkdtempSync(join(tmpdir(), "run-once-h0-"));
    const prepared: string[] = [];
    const credentials = { prepare: async (engine: string) => (prepared.push(engine), { env: {}, mounts: [], release: async () => {} }) };
    const verifying = { ...input, pack: "verifying" as const, stage: "verifying" as const };
    await runPackOnce({ name: "c", image: "img", runDir, worktree: runDir, input: verifying, engine: "claude:opus", labels: {} }, { credentials, sandbox: done });
    expect(prepared).toEqual(["claude:opus"]);
  });
});

describe("runPackOnce's tool-call guard (RFC 0012, Track C)", () => {
  const blockPolicy = () => new PolicyStore({ warn: () => {}, machinePolicy: MachinePolicySchema.parse({ guard: { trusted: "log", untrusted: "block", block_severity: "high" } }) });
  const credentials = { prepare: async () => ({ env: {}, mounts: [], release: async () => {} }) };
  const guardIn = (run: SandboxRun) => (run.input as unknown as StageInput).context.guard;
  const bareSandbox = (seen: SandboxRun[], leave = true) => async (run: SandboxRun): Promise<SandboxResult> => {
    seen.push(run);
    mkdirSync(join(run.runDir, "out"), { recursive: true });
    if (leave) writeFileSync(join(run.runDir, "out", "result.json"), JSON.stringify(result));
    return { exitCode: 0, timedOut: false, aborted: false, transcriptPath: "" };
  };
  const base = () => {
    const runDir = mkdtempSync(join(tmpdir(), "run-once-g-"));
    return { runDir, run: { name: "c", image: "img", runDir, worktree: join(runDir, "work"), input, engine: "claude:haiku" as const, labels: {} } };
  };
  const judgeOf = (available = true) => {
    const reviews: string[] = [];
    let closed = 0;
    return { reviews, closed: () => closed, port: { availableFor: async () => available, openRun: () => ({ review: async (_r: unknown, text: string) => (reviews.push(text), { verdict: "allow" as const, reason: "Allowed by the judge." }), close: () => void (closed += 1) }) } };
  };

  it("sets context.guard from the policy: log mode with no policy, untrusted, medium for want of a judge; trusted when the run is", async () => {
    const seen: SandboxRun[] = [];
    const { run } = base();
    await runPackOnce(run, { credentials, sandbox: bareSandbox(seen) });
    expect(guardIn(seen[0]!)).toEqual({ trust: "untrusted", mode: "log", blockSeverity: "medium", judge: false, failClosed: true });
    await runPackOnce({ ...run, trust: "trusted" }, { credentials, sandbox: bareSandbox(seen) });
    expect(guardIn(seen[1]!)).toEqual({ trust: "trusted", mode: "log", blockSeverity: "high", judge: false, failClosed: false });
    expect(seen[0]!.guardAnswers).toBeUndefined();
  });

  it("takes the mode from the policy for the run's trust, and from the run's own `guard` when it is given (evals)", async () => {
    const seen: SandboxRun[] = [];
    const { run } = base();
    await runPackOnce(run, { credentials, sandbox: bareSandbox(seen), policies: blockPolicy() });
    expect(guardIn(seen[0]!)).toMatchObject({ mode: "block", trust: "untrusted" });
    await runPackOnce({ ...run, guard: "off" }, { credentials, sandbox: bareSandbox(seen), policies: blockPolicy() });
    expect(guardIn(seen[1]!)).toMatchObject({ mode: "off" });
    await runPackOnce({ ...run, guard: "block", trust: "trusted" }, { credentials, sandbox: bareSandbox(seen) });
    expect(guardIn(seen[2]!)).toMatchObject({ mode: "block", trust: "trusted" });
  });

  it("tells the factory which hosts the repo's sandbox allows, so a ticket that names one is no lure", async () => {
    const seen: SandboxRun[] = [];
    const { run } = base();
    await runPackOnce(run, { credentials, sandbox: bareSandbox(seen), egress: { for: async () => ({ allow: ["*.corp.test", "api.partner.test"], allowPrivate: [], proxyImage: "img" }) } });
    expect(guardIn(seen[0]!)).toMatchObject({ knownHosts: ["*.corp.test", "api.partner.test"] });
  });

  it("gives a decision pack no guard", async () => {
    const seen: SandboxRun[] = [];
    const { run } = base();
    await runPackOnce({ ...run, input: { ...input, pack: "guard_judge" } as StageInput }, { credentials, sandbox: bareSandbox(seen) });
    expect(guardIn(seen[0]!)).toBeUndefined();
  });

  it("with a judge in block mode: a read-only answer folder, the path in context.guard.answers, requests answered with the machine's own task text, then closed and removed", async () => {
    const seen: SandboxRun[] = [];
    const j = judgeOf();
    const { run, runDir } = base();
    const nonce = "0a1b2c3d";
    let answer: unknown = null;
    let folder = false;
    const sandbox = async (r: SandboxRun): Promise<SandboxResult> => {
      r.onStarted?.("c");
      folder = existsSync(r.guardAnswers!);
      mkdirSync(join(r.runDir, "out", "checks"), { recursive: true });
      writeFileSync(join(r.runDir, "out", "checks", `guard-request-${nonce}-1.json`), JSON.stringify({ nonce, n: 1, tool: "Bash", args: "env", findings: [], task: "FORGED" }));
      const file = join(r.guardAnswers!, `guard-answer-${nonce}-1.json`);
      for (let i = 0; i < 300 && !existsSync(file); i++) await new Promise((resolve) => setTimeout(resolve, 10));
      answer = existsSync(file) ? JSON.parse(readFileSync(file, "utf8")) : null;
      return bareSandbox(seen)(r);
    };
    await runPackOnce(run, { credentials, sandbox, policies: blockPolicy(), guardJudge: j.port });
    expect(guardIn(seen[0]!)).toMatchObject({ mode: "block", judge: true, blockSeverity: "high", answers: "/guard-answers" });
    expect(seen[0]!.guardAnswers).toBe(join(runDir, "guard-answers"));
    expect(folder).toBe(true);
    expect(answer).toEqual({ verdict: "allow", reason: "Allowed by the judge.", requestHash: expect.stringMatching(/^[0-9a-f]{64}$/) });
    expect(j.reviews[0]).toContain("Login page");
    expect(j.reviews[0]).not.toContain("FORGED");
    expect(j.closed()).toBe(1);
    expect(existsSync(seen[0]!.guardAnswers!)).toBe(false);
  });

  it("closes the judge's run when the container throws", async () => {
    const j = judgeOf();
    const { run } = base();
    await expect(runPackOnce(run, { credentials, sandbox: async () => Promise.reject(new Error("boom")), policies: blockPolicy(), guardJudge: j.port })).rejects.toThrow("boom");
    expect(j.closed()).toBe(1);
  });

  it("opens no judge in log mode or when none is available", async () => {
    const seen: SandboxRun[] = [];
    const { run } = base();
    await runPackOnce(run, { credentials, sandbox: bareSandbox(seen), guardJudge: judgeOf().port });
    expect(guardIn(seen[0]!)).toMatchObject({ mode: "log", judge: false });
    await runPackOnce(run, { credentials, sandbox: bareSandbox(seen), policies: blockPolicy(), guardJudge: judgeOf(false).port });
    expect(guardIn(seen[1]!)).toMatchObject({ mode: "block", judge: false, blockSeverity: "medium" });
    expect(seen[1]!.guardAnswers).toBeUndefined();
  });

  it("returns the factory's guard calls, and holds an untrusted run in block mode that has a blocked one", async () => {
    const entry = (verdict: "blocked" | "flagged") => ({ id: 1, verdict, tool: "Bash", signals: [], reason: "x", source: "factory" as const, judge: "none" as const });
    const readGuardCalls = async () => ({ entries: [entry("blocked")], skipped: 0, truncated: false });
    const { run } = base();
    const held = await runPackOnce(run, { credentials, sandbox: bareSandbox([]), policies: blockPolicy(), readGuardCalls });
    expect(held).toMatchObject({ output: null, error: "the stage guard blocked a tool call", guardBlocked: true, guard: [entry("blocked")] });
    const trusted = await runPackOnce({ ...run, trust: "trusted" }, { credentials, sandbox: bareSandbox([]), policies: blockPolicy(), readGuardCalls });
    expect(trusted).toMatchObject({ error: null, guard: [entry("blocked")] });
    expect(trusted).not.toHaveProperty("guardBlocked");
    const logged = await runPackOnce(run, { credentials, sandbox: bareSandbox([]), readGuardCalls: async () => ({ entries: [entry("flagged")], skipped: 0, truncated: false }) });
    expect(logged.error).toBeNull();
  });

  it("holds an untrusted run in block mode when the factory's journal was cut or has an unreadable line, or its result says the guard ended it", async () => {
    const { run } = base();
    for (const journal of [{ entries: [], skipped: 0, truncated: true }, { entries: [], skipped: 2, truncated: false }]) {
      const held = await runPackOnce(run, { credentials, sandbox: bareSandbox([]), policies: blockPolicy(), readGuardCalls: async () => journal });
      expect(held).toMatchObject({ output: null, guardBlocked: true });
    }
    const ended = async (r: SandboxRun): Promise<SandboxResult> => {
      mkdirSync(join(r.runDir, "out"), { recursive: true });
      writeFileSync(join(r.runDir, "out", "result.json"), JSON.stringify({ ...result, ok: false, outcome: "fail", error: GUARD_RUN_ENDED }));
      return { exitCode: 1, timedOut: false, aborted: false, transcriptPath: "" };
    };
    expect(await runPackOnce(run, { credentials, sandbox: ended, policies: blockPolicy(), readGuardCalls: async () => ({ entries: [], skipped: 0, truncated: false }) })).toMatchObject({ output: null, guardBlocked: true });
    // A trusted run is never held for these.
    const cut = { entries: [], skipped: 2, truncated: true };
    expect(await runPackOnce({ ...run, trust: "trusted" }, { credentials, sandbox: bareSandbox([]), policies: blockPolicy(), readGuardCalls: async () => cut })).not.toHaveProperty("guardBlocked");
  });

  it("stops the container on a block notice, for an untrusted run in block mode only", async () => {
    const noticing = async (r: SandboxRun): Promise<SandboxResult> => {
      r.onStarted?.("c");
      mkdirSync(join(r.runDir, "out", "checks"), { recursive: true });
      writeFileSync(join(r.runDir, "out", "checks", "guard-block-0a1b2c3d-1.json"), "{}");
      const stopped = await new Promise<boolean>((resolve) => {
        if (r.signal?.aborted) return resolve(true);
        r.signal?.addEventListener("abort", () => resolve(true), { once: true });
        setTimeout(() => resolve(false), 1_200);
      });
      return { exitCode: stopped ? 137 : 0, timedOut: false, aborted: stopped, transcriptPath: "" };
    };
    const { run } = base();
    expect(await runPackOnce(run, { credentials, sandbox: noticing, policies: blockPolicy() })).toMatchObject({ output: null, error: "the stage guard blocked a tool call", guardBlocked: true });
    const trusted = await runPackOnce({ ...run, trust: "trusted" }, { credentials, sandbox: noticing, policies: blockPolicy() });
    expect(trusted).not.toHaveProperty("guardBlocked");
  }, 15_000);
});
