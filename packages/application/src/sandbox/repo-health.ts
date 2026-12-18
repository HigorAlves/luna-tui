// Each repository's image and graph in one row, for `GET /repos` and the board: what runs its stages, when that was built, the graph's commit,
// how far behind it is, which Graphify built it, whether a build is running, and the last failure of either.
import type { RepoActivity, RepoHealth } from "@hardness/contracts";

import { lostInstallOf, repoStatus } from "@hardness/domain/sandbox";
import { safe } from "@hardness/domain/shared";
import type { GraphStamp } from "@application/graph/graph.ts";
import type { RepoImageSource } from "./repo-image-source.ts";

/** What a repository's runs say, read from the database; the status is decided here. */
export type RepoRuns = Omit<RepoActivity, "status"> & { lastRunAt: Date | null };

export interface RepoHealthDeps {
  repos: string[];
  /** The repositories the machine knows now; read on each call, added to `repos`. */
  knownRepos?: () => Promise<string[]>;
  policy: (repoPath: string) => Promise<{ graph?: boolean; factory?: { sandbox?: { image?: { base?: string | null }; prepare?: string[] } }; bounds?: { egress: string[]; image: string[] } }>;
  /** What the machine's policy dropped from the hosts a repo's lockfiles, QA targets and preview named (`EgressPolicy.bounds`). */
  egressBounds?: (repoPath: string) => Promise<string[]>;
  /** Where the base comes from (luna.yaml, else the devcontainer) and what the devcontainer asked that is not applied. */
  source?: Pick<RepoImageSource, "for">;
  machineImage: string;
  images: { warnings?(repoPath: string): string[]; pendingDockerfile?(repoPath: string): Promise<{ path: string; key: string; changed: boolean } | null>; pending(repoPath: string): Promise<string | null>; status(repoPath: string): { image: string; builtAt: string | null; lastFailure: string | null } | null };
  graph: { stampOf(repoPath: string): Promise<GraphStamp | null>; health?(repoPath: string): { building: boolean; lastFailure: string | null }; behind?(repoPath: string, commit: string): Promise<number | null> };
  watch: { health(repoPath: string): { building: boolean; lastFailure: string | null } };
  /** The repository's runs; without it, or when it throws, `activity` is left out. */
  activity?: (repoPath: string) => Promise<RepoRuns>;
  now?: () => Date;
}

export async function repoHealthOf(deps: RepoHealthDeps): Promise<RepoHealth[]> {
  const repos = [...new Set([...deps.repos, ...((await deps.knownRepos?.()) ?? [])])];
  return Promise.all(
    repos.map(async (repo): Promise<RepoHealth> => {
      const policy = await deps.policy(repo);
      const base = policy.factory?.sandbox?.image?.base ?? null;
      const own = deps.images.status(repo);
      const pending = await deps.images.pending(repo).catch(() => null);
      const stamp = policy.graph === false ? null : await deps.graph.stampOf(repo).catch(() => null);
      const behind = stamp ? ((await deps.graph.behind?.(repo, stamp.commit).catch(() => null)) ?? null) : null;
      // The graph's own health covers every caller of a build (the watch, a card's readiness wait, a rebuild on merge); the watch adds what is queued and not yet running.
      const watch = deps.watch.health(repo);
      const built = deps.graph.health?.(repo);
      const health = built ? { building: built.building || watch.building, lastFailure: built.lastFailure } : watch;
      const source = await deps.source?.for(repo).catch(() => null);
      const hostBounds = (await deps.egressBounds?.(repo).catch(() => [])) ?? [];
      const bounds = [...(policy.bounds?.image ?? []), ...(source?.bounds ?? []), ...(policy.bounds?.egress ?? []), ...hostBounds].map((line) => safe(line).slice(0, 400));
      const dockerfile = await deps.images.pendingDockerfile?.(repo).catch(() => null);
      const dockerfileNote = dockerfile ? [`Dockerfile ${dockerfile.path} ${dockerfile.changed ? "changed since approval" : "awaits approval"}`] : [];
      const prepareNotes = (policy.factory?.sandbox?.prepare ?? []).flatMap((command) => lostInstallOf(command) ?? []);
      const notes = [...(source?.notes ?? []), ...dockerfileNote, ...prepareNotes, ...(deps.images.warnings?.(repo) ?? [])].map((line) => safe(line).slice(0, 400));
      const runs = await deps.activity?.(repo).catch(() => null);
      const lastFailure = own?.lastFailure ?? null;
      return {
        repo,
        image: {
          inUse: own?.image ?? deps.machineImage,
          base: source ? source.base : base,
          builtAt: own?.builtAt ?? null,
          lastFailure,
          pendingBase: pending === null ? null : safe(pending).slice(0, 255),
          ...(dockerfile ? { pendingDockerfile: { path: safe(dockerfile.path).slice(0, 255), key: dockerfile.key, changed: dockerfile.changed } } : {}),
        },
        ...(bounds.length > 0 ? { bounds } : {}),
        ...(notes.length > 0 ? { notes } : {}),
        graph: { on: policy.graph !== false, commit: stamp?.commit ?? null, behind, graphify: stamp?.graphify ?? null, builtAt: stamp?.builtAt ?? null, building: health.building, lastFailure: health.lastFailure },
        ...(runs
          ? {
              activity: {
                status: repoStatus({ approvalPending: pending !== null || !!dockerfile, buildFailed: lastFailure !== null || health.lastFailure !== null, recent: runs.recent, lastRunAt: runs.lastRunAt, now: deps.now?.() ?? new Date() }),
                queued: runs.queued,
                recent: runs.recent,
                week: runs.week,
              },
            }
          : {}),
      };
    }),
  );
}
