// The HTTP API over everything built.
import { serve } from "@hono/node-server";
import { fileStore as economyStore } from "../adapters/economy/store.ts";
import { taskDiff } from "../adapters/git/diff.ts";
import { gitIdentity } from "../adapters/git/worktree.ts";
import { createApp } from "../adapters/http/app.ts";
import { createMcpApi } from "../adapters/http/mcp.ts";
import { instanceIdOf } from "../adapters/persistence/settings-store.ts";
import { pgRepoSignals } from "../adapters/persistence/repo-signals.ts";
import { exec } from "../adapters/process/exec.ts";
import { approveRepoBase } from "../application/approve-base.ts";
import { ConfigProofs } from "../application/config-proofs.ts";
import { readinessNotes, readinessProblems } from "../application/readiness.ts";
import { repoHealthOf } from "../application/repo-health.ts";
import { loadCursor } from "../application/ship-cursor.ts";
import { shipViewOf } from "../application/ship-view.ts";
import { tracingOf } from "../application/telemetry.ts";
import type { Machine } from "./machine.ts";

export function buildApp(m: Machine): ReturnType<typeof createApp> {
  const { config, db, policies, telemetry, bus, stubs, watcher, economy, graph, engineBudgets, credentials, repoMap, stubReason, checksExec, proofRig, agentDeps, pulls, prDesk, prTasks, slackInbox, packRuns, qaImageReady, mcpClients, jiraTasks, backlog, ticketMachine, knownRepos, compliance } = m;
  /** A person approves the exact base the repository's luna.yaml (on the user's checkout) names now, or the exact key of the Dockerfile its devcontainer builds now; any other is refused. */
  const approveBase = async (repo: string, base: string): Promise<{ ok: true } | { ok: false; reason: string }> => {
    if (!agentDeps) return { ok: false, reason: "repository images are off on this machine" };
    const deps = agentDeps;
    return approveRepoBase({ knownRepos, policyOf: (r) => policies.for(r), sourceOf: (r) => deps.imageSource.for(r), approvals: deps.approvals, approved: (r) => deps.repoImages.approved(r) }, repo, base);
  };
  /** The MCP servers (RFC 0013): tokens in the state dir, the OAuth redirect at the board's address (`MACHINE_PUBLIC_URL`, else this machine's own port). */
  const { store: mcpStore, redirect: mcpRedirect, mcpFor } = mcpClients;
  return createApp({
    areas: m.areas,
    idempotency: m.idempotency,
    // A database that cannot be read says so everywhere else: `/health` goes on without its identity.
    about: async () => {
      const instanceId = await instanceIdOf(db).catch(() => null);
      return { ...(instanceId ? { instanceId } : {}), version: config.version };
    },
    prDesk,
    reposDir: config.reposDir,
    policies,
    qaImage: qaImageReady,
    mcp: createMcpApi({ mcp: mcpFor(), store: mcpStore, redirectUrl: mcpRedirect }),
    knownRepos,
    // The ticket chat's planner reads only the repo map and the remembered repos: a task's repoPath is a client's word.
    chatRepos: () => repoMap.checkouts(),
    // The identity is read on each call, so a machine fixed in place turns healthy without a restart; the stub reason is fixed at boot.
    sandboxPolicy: config.sandboxPolicy,
    tracing: () => tracingOf(telemetry),
    problems: async () => readinessProblems({ gitToken: config.githubToken, github: m.serviceCredentials.primary("github")?.source ?? null, githubUndecided: m.settings.undecided().includes("github"), identity: await gitIdentity(process.cwd()), stubReason }),
    notes: () => readinessNotes({ gitToken: config.githubToken, apiToken: m.serviceCredentials.primary("github")?.secrets.token ?? null }),
    approveBase,
    ...(config.economy ? { economy: { port: economy, knownRepos, configOf: async (repo: string) => (await policies.for(repo)).factory.economy } } : {}),
    repoHealth: () =>
      repoHealthOf({
        repos: [],
        knownRepos,
        policy: (repoPath) => policies.for(repoPath),
        ...(agentDeps?.egress?.bounds ? { egressBounds: (repoPath: string) => agentDeps.egress!.bounds!(repoPath) } : {}),
        ...(agentDeps ? { source: agentDeps.imageSource } : {}),
        machineImage: config.runnerImage,
        images: { warnings: (repoPath) => agentDeps?.repoImages.warnings(repoPath) ?? [], status: (repoPath) => agentDeps?.repoImages.status(repoPath) ?? null, pending: async (repoPath) => (await agentDeps?.repoImages.pending(repoPath)) ?? null, pendingDockerfile: async (repoPath) => (await agentDeps?.repoImages.pendingDockerfile(repoPath)) ?? null },
        graph,
        watch: { health: (repoPath) => m.graphWatch?.health(repoPath) ?? { building: false, lastFailure: null } },
      }),
    db,
    pipeline: m.pipeline,
    bus,
    backlog,
    tickets: ticketMachine,
    compliance,
    watcher,
    stubs,
    pulls,
    prTasks,
    slack: slackInbox,
    jira: jiraTasks,
    ...(packRuns ? { runs: packRuns } : {}),
    ...(checksExec && proofRig ? { configProofs: new ConfigProofs({ exec: checksExec, rig: proofRig, gitIdentity, machinePolicy: config.sandboxPolicy }) } : {}),
    // A repo's own runs and cost: its stage runs, the guard's stops and the ledger. Read-only, so it has its own view of the economy's files.
    repoSignals: pgRepoSignals(db, economyStore(config.stateDir)),
    sla: (task) => m.slaClocks.for(task),
    slaAll: (tasks) => m.slaClocks.forAll(tasks),
    shipView: async (taskId) => shipViewOf(await loadCursor(config.stateDir, taskId)),
    taskDiff: (worktreePath, repoPath, file) => taskDiff(exec, worktreePath, repoPath, file),
    credentials,
    engineBudgets,
    access: { host: config.host, port: config.port, publicPort: config.publicPort, token: config.apiToken },
  });
}

export function serveApi(m: Machine): ReturnType<typeof serve> {
  const { config, real } = m;
  const app = buildApp(m);
  const server = serve({ fetch: app.fetch, port: config.port, hostname: config.host }, (info) => {
    const agents = [...new Set([...Object.keys(real), "verifying", "delivering", "shipping"])];
    console.log(
      `machine listening on http://${config.host}:${info.port} · real stages: ${agents.join(", ")} · up to ${config.maxConcurrentTasks} task(s) at once${config.apiToken ? " · API token required" : ""}`,
    );
  });
  return server;
}
