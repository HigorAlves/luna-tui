// The inbox and the ops areas over the machine's parts: they read every other one, so they are built last.
import { InboxSettings } from "@hardness/contracts";
import { originSlugOf } from "../../../../packages/adapters/src/git/worktree.ts";
import { createMcpApi } from "../../../../packages/adapters/src/http/mcp.ts";
import { invalidations } from "../../../../packages/application/src/tasks/invalidations.ts";
import { SlaClocks } from "../../../../packages/application/src/inbox/sla.ts";
import { boardFactsOf } from "../../../../packages/domain/src/tasks/board-facts.ts";
import { actionsOf } from "../../../../packages/domain/src/tasks/board-moves.ts";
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
  });
}
