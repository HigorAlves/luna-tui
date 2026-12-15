// The inbox and the ops areas over the machine's parts: they read every other one, so they are built last.
import { DockerSettings, InboxSettings, isTerminal } from "@hardness/contracts";
import { verifyCacheVolume } from "@hardness/adapters/docker";
import { DOCKER_HOST } from "@hardness/application/ops";
import { Container } from "../container.ts";
import { originSlugOf } from "@hardness/adapters/git";
import { createMcpApi } from "@hardness/adapters/http";
import { invalidations } from "@hardness/application/tasks";
import { SlaClocks } from "@hardness/application/inbox";
import { boardFactsOf } from "@hardness/domain/tasks";
import { actionsOf } from "@hardness/domain/tasks";
import { inboxArea } from "./areas/inbox.ts";
import { opsArea } from "./areas/ops.ts";
import type { Machine } from "./machine.ts";
import { economyOf, repoHealth } from "./repo-health.ts";

export function inboxOf(m: Machine) {
  const { config, mcpClients } = m;
  const mcp = createMcpApi({ mcp: mcpClients.mcpFor(), store: mcpClients.store, redirectUrl: mcpClients.redirect });
  return inboxArea({
    db: m.db,
    bus: m.bus,
    pipeline: m.pipeline,
    // Its own: the board's remember what they showed, and a reading here would hide a flip from it.
    sla: new SlaClocks({
      pipeline: m.pipeline,
      // Read at each use: settings/machine may change them.
      defaults: {
        get gate() {
          return config.sla.gateSecs;
        },
        get cycle() {
          return config.sla.cycleSecs;
        },
      },
    }),
    ticketActions: (row, gate) => actionsOf(boardFactsOf(row, gate)),
    pulls: m.pulls,
    slack: m.slack.hub,
    tickets: m.ticketMachine,
    compliance: m.compliance.drafts,
    repoHealth: repoHealth(m),
    repoOf: (path) => originSlugOf(path),
    mcp: { servers: () => mcp.mcp.servers(), loggedIn: (server) => mcp.loggedIn(server) },
    news: invalidations(m.bus),
    settings: async () => InboxSettings.parse(m.settings.get("inbox").values),
  });
}

export function opsOf(m: Machine) {
  const economy = economyOf(m);
  return opsArea({
    db: m.db,
    bus: m.bus,
    pipeline: m.pipeline,
    credentials: m.credentials,
    engineBudgets: m.engineBudgets,
    repoHealth: repoHealth(m),
    ...(economy ? { economy } : {}),
    compliance: m.compliance,
    slack: m.slack.hub,
    // As `POST /design/*` has them.
    design: { ...(m.packRuns ? { runs: m.packRuns } : {}), chatRepos: () => m.repoMap.checkouts(), policies: m.policies, qaImage: m.qaImageReady, resolveRepo: (given) => m.repoRefs.pathOf(given) },
    refs: m.repoRefs,
    news: invalidations(m.bus),
    keys: m.idempotency,
    docker: {
      host: Container.get(DOCKER_HOST),
      settings: async () => DockerSettings.parse(m.settings.get("docker").values),
      // A card's Verify caches are named after its workspace; an open card keeps them.
      openCacheVolumes: async () =>
        (await m.pipeline.list()).flatMap((row) => (!isTerminal(row.state) && row.worktreePath ? [verifyCacheVolume(row.worktreePath, "change"), verifyCacheVolume(row.worktreePath, "base")] : [])),
    },
  });
}
