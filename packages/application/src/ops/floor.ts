// The floor: the slots, what runs and waits, the metrics, the engines, the repositories, the economy and Slack in one answer, each as its own route gives it.
// It carries no host path: a checkout is `github.com/owner/name`, or its folder's name.
import { type EconomyMetrics, type EngineInfo, type EngineMetrics, type Floor, type FloorMetrics, type FloorPart, type FloorRepoName, type FloorTicket, type Metrics, type RepoHealth, type SlackMetrics, type Slots } from "@hardness/contracts";

import type { TaskRow } from "@hardness/domain/tasks";

export type Window = "7d" | "30d";

export interface FloorDeps {
  slots(): Slots;
  /** The open tickets, whether a stage of each runs now, and the column it is in. */
  tickets(): Promise<Array<{ row: TaskRow; running: boolean; column: string }>>;
  /** With a row for each repository. `repo` is a checkout; null for every one. */
  metrics(window: Window, repo: string | null): Promise<Metrics>;
  /** Over 7 days. */
  byEngine(repo: string | null): Promise<EngineMetrics[]>;
  engines(): Promise<EngineInfo[]>;
  repos(): Promise<RepoHealth[]>;
  economy(repo: string | null): Promise<EconomyMetrics | null>;
  slack(): Promise<Floor["slack"]>;
  pathOf(given: string): Promise<string | null>;
  nameOf(path: string): Promise<string | null>;
  now?: () => Date;
}

const basename = (path: string): string => path.replace(/\/+$/, "").split("/").at(-1) ?? path;

const numbersOf = ({ repo: _repo, byRepo: _byRepo, byEngine: _byEngine, byFingerprint: _byFingerprint, economy: _economy, ...numbers }: Metrics): FloorMetrics => numbers;

/** Null when `given` names a repository the machine does not know. */
export async function floorOf(deps: FloorDeps, given: string | null): Promise<Floor | null> {
  const path = given === null ? null : await deps.pathOf(given);
  if (given !== null && path === null) return null;
  const errors: Floor["errors"] = [];
  const part = async <T, E>(name: FloorPart, read: () => Promise<T>, otherwise: E): Promise<T | E> => {
    try {
      return await read();
    } catch (error) {
      errors.push({ part: name, message: error instanceof Error ? error.message : String(error) });
      return otherwise;
    }
  };
  const names = new Map<string, Promise<string | null>>();
  const named = async (checkout: string | null): Promise<FloorRepoName> => {
    if (checkout === null) return { repo: null, name: null };
    if (!names.has(checkout)) names.set(checkout, deps.nameOf(checkout).catch(() => null));
    return { repo: (await names.get(checkout)) ?? null, name: basename(checkout) };
  };
  const ticket = async ({ row, column }: { row: TaskRow; column: string }): Promise<FloorTicket> => ({ taskId: row.id, title: row.title, state: row.state, column, repo: (await named(row.repoPath)).repo, since: row.stateSince?.toISOString() ?? null });

  const [tickets, metrics, byEngine, engines, repos, economy, slack] = await Promise.all([
    part("tickets", () => deps.tickets(), []),
    part(
      "metrics",
      async () => {
        const [d7, d30] = await Promise.all([deps.metrics("7d", path), deps.metrics("30d", path)]);
        return { d7, d30, rows: (path === null ? d7 : await deps.metrics("7d", null)).byRepo ?? [] };
      },
      null,
    ),
    part("metrics", () => deps.byEngine(path), []),
    part("engines", () => deps.engines(), []),
    part("repos", () => deps.repos(), []),
    part("economy", () => deps.economy(path), null),
    part("slack", () => deps.slack(), null),
  ]);
  const of = tickets.filter(({ row }) => path === null || row.repoPath === path);
  // `in_session` is the tickets area's state: a session works the ticket.
  const held = (row: TaskRow) => (row.state as string) === "in_session";
  return {
    at: (deps.now?.() ?? new Date()).toISOString(),
    repo: path === null ? null : (await named(path)).repo,
    slots: deps.slots(),
    running: await Promise.all(of.filter(({ row, running }) => running && !held(row)).map(ticket)),
    queued: await Promise.all(of.filter(({ row }) => row.queued).map(ticket)),
    sessions: await Promise.all(of.filter(({ row }) => held(row)).map(ticket)),
    metrics: metrics && { d7: numbersOf(metrics.d7), d30: numbersOf(metrics.d30) },
    byRepo: await Promise.all((metrics?.rows ?? []).map(async ({ repo, ...row }) => ({ ...(await named(repo)), ...row }))),
    byEngine,
    engines,
    repos: await Promise.all(repos.map(async ({ repo, ...row }) => ({ ...(await named(repo)), ...row }))),
    economy,
    slack: slack as { d7: SlackMetrics; d30: SlackMetrics } | null,
    errors: errors.sort((a, b) => ORDER.indexOf(a.part) - ORDER.indexOf(b.part)),
  };
}

const ORDER: readonly FloorPart[] = ["tickets", "metrics", "engines", "repos", "economy", "slack"];
