import { existsSync, mkdirSync, readFileSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, sep } from "node:path";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { PACKS, StageInput } from "@hardness/contracts";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { type Credentials } from "@application/shared/ports/credentials.ts";
import { headCommit } from "@hardness/testing/adapters/git";
import { ensureClone } from "@hardness/testing/adapters/git";
import { helperWorkspace } from "@hardness/testing/adapters/git";
import { DEFAULT_POLICY } from "@hardness/domain/projects";
import { PolicyStore } from "@application/projects/policy.ts";
import type { SandboxResult, SandboxRun } from "@application/shared/ports/sandbox.ts";
import { EgressUnsupportedError } from "@application/shared/ports/sandbox.ts";
import type { SecretStore } from "@application/projects/secrets.ts";
import { type AgentDeps, runAgent } from "../pack-runner.ts";
import type { StageContext } from "@application/shared/ports.ts";
import { noTokenMcp, type Mcp } from "@application/agents/mcp.ts";
import { createMcp } from "@hardness/testing/adapters/mcp";
import { agent, git, output, seen, setSeen, root, repo, stateDir, fakeSandbox, deps, extraMounts, context, setup } from "./pack-runner-fixture.ts";
import { ProjectSettings } from "@application/projects/project-settings.ts";
import { diskGit } from "@hardness/testing/disk-git";

beforeEach(setup);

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
    setSeen(run);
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
    setSeen(run);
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
      await runAgent({ ...deps(box()), policies: new PolicyStore({ settings: new ProjectSettings({ git: diskGit }) }) }, { ...context("reviewing"), suggested }, "review_security", { workspace: ws, review });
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
