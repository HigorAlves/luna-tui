import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { FACTORY_DEFAULTS, PACKS, StageInput } from "@hardness/contracts";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { fixedCredentials } from "@hardness/testing/adapters/credentials";
import { type Credentials } from "@application/shared/ports/credentials.ts";
import { machineGitDir } from "@hardness/testing/adapters/git";
import { DEFAULT_POLICY } from "@hardness/domain/projects";
import { PolicyStore } from "@application/projects/policy.ts";
import type { TaskRow } from "@hardness/domain/tasks";
import type { SandboxRun } from "@application/shared/ports/sandbox.ts";
import { noEconomy } from "@application/economy/economy.ts";
import { type AgentDeps, agentRunners, runAgent } from "../pack-runner.ts";
import type { StageContext } from "@application/shared/ports.ts";
import type { Graph, GraphStamp } from "@application/graph/graph.ts";
import { agent, git, output, seen, root, repo, stateDir, fakeSandbox, deps, extraMounts, runners, context, setup } from "./pack-runner-fixture.ts";
import { ProjectSettings } from "@application/projects/project-settings.ts";
import { diskGit } from "@hardness/testing/disk-git";

beforeEach(setup);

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
    const run = agentRunners({ ...deps(fakeSandbox(output())), policies: new PolicyStore({ settings: new ProjectSettings({ git: diskGit }) }) });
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
});
