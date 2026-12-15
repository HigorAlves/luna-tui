// The Docker cleanup: a `docker_cleanup` job a person starts (`POST /docker/cleanup`) or the schedule starts. Each run is a job row, so the last one and
// its result are read back from the jobs; a dry run removes nothing and says what a real run would free.
import { type CleanupItem, type CleanupResult, type CleanupTrigger, DockerCleanupInput, type DockerCleanupRun, DockerSettings, type DockerUsage, type Job } from "@hardness/contracts";
import { cleanupDue, machineBusy, planCleanup } from "@hardness/domain/ops";

import type { JobRunner } from "./jobs.ts";
import type { DockerHostPort } from "./ports.ts";

/** The build cache a cleanup leaves alone by age: a week's builds stay fast. */
const BUILD_CACHE_HOURS = 7 * 24;

export interface DockerCleanupDeps {
  host: DockerHostPort;
  settings(): Promise<DockerSettings>;
  /** The Verify cache volumes of the cards still open. */
  openCacheVolumes(): Promise<string[]>;
}

export class DockerCleanup {
  constructor(private readonly deps: DockerCleanupDeps) {}

  async run(input: DockerCleanupInput, signal?: AbortSignal): Promise<CleanupResult> {
    const settings = await this.deps.settings();
    const plan = planCleanup(await this.deps.host.inventory(), { includeOther: settings.includeOther, openCacheVolumes: new Set(await this.deps.openCacheVolumes()) });
    const items: CleanupItem[] = [];
    const failed: CleanupItem[] = [];
    for (const item of plan) {
      if (signal?.aborted) throw new Error("the cleanup was stopped");
      if (input.dryRun || (await this.deps.host.remove(item))) items.push(item);
      else failed.push(item);
    }
    if (signal?.aborted) throw new Error("the cleanup was stopped");
    const cache = await this.deps.host.pruneBuildCache({ keepGb: settings.keepBuildCacheGb, olderThanHours: BUILD_CACHE_HOURS, dryRun: input.dryRun });
    if (cache > 0) items.push({ kind: "build_cache", name: `older than ${BUILD_CACHE_HOURS / 24} days, over ${settings.keepBuildCacheGb} GB kept`, bytes: cache });
    return { dryRun: input.dryRun, trigger: input.trigger, items, freedBytes: items.reduce((sum, item) => sum + item.bytes, 0), failed };
  }

  jobRunner(): JobRunner {
    return {
      check: async (input) => void DockerCleanupInput.parse(input),
      run: (input, signal) => this.run(DockerCleanupInput.parse(input), signal),
    };
  }
}

const ENDED: ReadonlySet<Job["state"]> = new Set(["done", "failed", "cancelled"]);
const isDry = (job: Job): boolean => (job.result as { dryRun?: unknown } | null)?.dryRun === true;

/** The newest cleanup that ended and was no dry run (what the schedule counts from), and whether one is queued or running. */
export function cleanupRuns(jobs: Job[]): { last: DockerCleanupRun | null; running: boolean } {
  const cleanups = jobs.filter((job) => job.kind === "docker_cleanup").sort((a, b) => Date.parse(b.createdAt) - Date.parse(a.createdAt));
  const last = cleanups.find((job) => ENDED.has(job.state) && !isDry(job));
  return {
    last: last ? { jobId: last.id, state: last.state, createdAt: last.createdAt, finishedAt: last.finishedAt, result: (last.result as CleanupResult | null) ?? null, error: last.error } : null,
    running: cleanups.some((job) => !ENDED.has(job.state)),
  };
}

/** `GET /docker/usage`. */
export async function dockerUsage(deps: { host: Pick<DockerHostPort, "usage">; jobs(): Promise<Job[]> }): Promise<DockerUsage> {
  const [kinds, jobs] = await Promise.all([deps.host.usage(), deps.jobs()]);
  const { last, running } = cleanupRuns(jobs);
  return { kinds, totalBytes: kinds.images.totalBytes + kinds.buildCache.totalBytes + kinds.volumes.totalBytes + kinds.containers.totalBytes, lastRun: last, running };
}

export interface DockerCleanupScheduleDeps {
  settings(): Promise<DockerSettings>;
  host: Pick<DockerHostPort, "inventory" | "usage">;
  /** The cleanup jobs kept (a month of them). */
  jobs(): Promise<Job[]>;
  /** Starts a `docker_cleanup` job. */
  start(trigger: Exclude<CleanupTrigger, "person">): Promise<void>;
  now?: () => Date;
  everyMs?: number;
  warn?: (line: string) => void;
}

/** Every half hour: a cleanup is due by the schedule or the disk limit, no cleanup runs, and no container of the machine runs. A busy machine is asked
 *  again at the next tick. */
export class DockerCleanupSchedule {
  private timer: NodeJS.Timeout | undefined;

  constructor(private readonly deps: DockerCleanupScheduleDeps) {}

  async tick(): Promise<void> {
    const settings = await this.deps.settings();
    if (settings.schedule === "off") return;
    const { last, running } = cleanupRuns(await this.deps.jobs());
    if (running) return;
    const usage = await this.deps.host.usage();
    const totalBytes = usage.images.totalBytes + usage.buildCache.totalBytes + usage.volumes.totalBytes + usage.containers.totalBytes;
    const lastRunAt = last ? new Date(last.finishedAt ?? last.createdAt) : null;
    const due = cleanupDue(settings, { lastRunAt, now: (this.deps.now ?? (() => new Date()))(), totalBytes });
    if (!due || machineBusy(await this.deps.host.inventory())) return;
    await this.deps.start(due);
  }

  start(): void {
    if (this.timer) return;
    const tick = () => void this.tick().catch((error: unknown) => (this.deps.warn ?? console.warn)(`docker cleanup: ${error instanceof Error ? error.message : String(error)}`));
    this.timer = setInterval(tick, this.deps.everyMs ?? 30 * 60_000);
    this.timer.unref();
    tick();
  }

  stop(): void {
    if (this.timer) clearInterval(this.timer);
    this.timer = undefined;
  }
}

const settingsPart = DockerSettings.partial().strict();
const storedSettings = (values: Record<string, unknown>): DockerSettings => DockerSettings.safeParse(values).data ?? DockerSettings.parse({});

/** What `settings/docker` holds, as the settings areas take it: a stored value that does not fit is the default. */
export const dockerValues = {
  read: (values: Record<string, unknown>): Record<string, unknown> => storedSettings(values),
  patch(current: Record<string, unknown>, given: unknown): Record<string, unknown> {
    const named = new Set(Object.keys((given ?? {}) as object));
    const change = Object.fromEntries(Object.entries(settingsPart.parse(given)).filter(([field]) => named.has(field)));
    return DockerSettings.parse({ ...storedSettings(current), ...change });
  },
};
