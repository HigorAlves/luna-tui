import { existsSync, mkdirSync, readFileSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { z } from "zod";
import { FACTORY_DEFAULTS, GUARD_RUN_ENDED, StageInput } from "@hardness/contracts";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { gitPort, headCommit } from "@hardness/testing/adapters/git";
import { sandboxPort } from "@hardness/testing/adapters/docker";
import { DEFAULT_POLICY } from "@hardness/domain/projects";
import type { TaskRow } from "@hardness/domain/tasks";
import type { SandboxResult, SandboxRun } from "@application/shared/ports/sandbox.ts";
import { RuntimeUnavailableError } from "@application/shared/ports/sandbox.ts";
import { SeccompUnavailableError } from "@application/shared/ports/sandbox.ts";
import type { SecretStore } from "@application/projects/secrets.ts";
import { runSlots } from "../../run-slots.ts";
import { type AgentDeps, runAgent } from "../pack-runner.ts";
import type { StageContext } from "@application/shared/ports.ts";
import { agent, git, output, seen, setSeen, root, repo, stateDir, fakeSandbox, deps, context, setup } from "./pack-runner-fixture.ts";

beforeEach(setup);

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
      setSeen(run);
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
      setSeen(run);
      run.onStarted?.("c1");
      mkdirSync(join(run.runDir, "out", "checks"), { recursive: true });
      writeFileSync(join(run.runDir, "out", "checks", name), "{}");
      const stopped = await new Promise<boolean>((resolve) => {
        if (run.signal?.aborted) return resolve(true);
        run.signal?.addEventListener("abort", () => resolve(true), { once: true });
        // The watch reads a notice within `watchEvery` (10 ms): 300 ms is thirty looks.
        setTimeout(() => resolve(false), 300);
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
        setSeen(run);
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
        // The notice is in the folder when the watch starts, so the watch takes it as an earlier container's.
        writeFileSync(join(run.runDir, "out", "checks", notice()), "{}");
        run.onStarted?.("c1");
        // The watch looks every 10 ms: this is thirty looks at a notice it must not read.
        await new Promise((resolve) => setTimeout(resolve, 300));
        return fakeSandbox(output())(run);
      };
      const result = await runAgent({ ...withPolicy(bounds("log", "block", "high"), old), watchEvery: 10 }, stranger(context("triage")), "triage");
      expect(result.detail).not.toMatchObject({ escalation: "guard_blocked" });
    });
  });
});
