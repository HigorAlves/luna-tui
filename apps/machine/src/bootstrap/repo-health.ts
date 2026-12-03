// Each repository's image and graph health, as `GET /repos`, the floor and the inbox read it.
import type { RepoHealth } from "@hardness/contracts";

import { repoHealthOf } from "../../../../packages/application/src/sandbox/repo-health.ts";
import type { Machine } from "./machine.ts";

export function repoHealth(m: Machine): () => Promise<RepoHealth[]> {
  const { config, policies, graph, agentDeps } = m;
  return () =>
    repoHealthOf({
      repos: [],
      knownRepos: m.knownRepos,
      policy: (repoPath) => policies.for(repoPath),
      ...(agentDeps?.egress?.bounds ? { egressBounds: (repoPath: string) => agentDeps.egress!.bounds!(repoPath) } : {}),
      ...(agentDeps ? { source: agentDeps.imageSource } : {}),
      machineImage: config.runnerImage,
      images: { warnings: (repoPath) => agentDeps?.repoImages.warnings(repoPath) ?? [], status: (repoPath) => agentDeps?.repoImages.status(repoPath) ?? null, pending: async (repoPath) => (await agentDeps?.repoImages.pending(repoPath)) ?? null, pendingDockerfile: async (repoPath) => (await agentDeps?.repoImages.pendingDockerfile(repoPath)) ?? null },
      graph,
      watch: { health: (repoPath) => m.graphWatch?.health(repoPath) ?? { building: false, lastFailure: null } },
    });
}

/** The token economy as the routes and the jobs read it; absent with `MACHINE_ECONOMY=off`. */
export const economyOf = (m: Machine) =>
  m.config.economy ? { port: m.economy, knownRepos: m.knownRepos, configOf: async (repo: string) => (await m.policies.for(repo)).factory.economy } : undefined;
