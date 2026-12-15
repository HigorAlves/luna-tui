// The Docker cleanup as a job: what it removes through the port, what a dry run says, what the usage route shows, and when the schedule starts one.
import type { CleanupItem, DockerKindUsage, DockerSettings, Job } from "@hardness/contracts";
import type { DockerInventory } from "@hardness/domain/ops";
import { describe, expect, it } from "vitest";

import { DockerCleanup, DockerCleanupSchedule, cleanupRuns, dockerUsage, dockerValues } from "../docker-cleanup.ts";
import type { DockerHostPort } from "../ports.ts";

const GB = 1_000_000_000;
const settings: DockerSettings = { schedule: "daily", diskLimitGb: 80, keepBuildCacheGb: 20, includeOther: false };
const kind = (totalBytes: number, machineBytes: number | null = null): DockerKindUsage => ({ totalBytes, reclaimableBytes: 0, machineBytes });
const repo = "hardness-runner-discover-2159c7b7";
const inventory: DockerInventory = {
  images: ["a", "b", "c"].map((tag, i) => ({ id: `sha256:${tag}`, repository: repo, tag, createdAt: `2026-12-1${5 - i}T00:00:00Z`, bytes: 5 * GB })),
  containers: [{ id: "c1", name: "hardness-left", image: "img", running: false, machine: true }],
  volumes: [],
  networks: [],
};

function host(over: Partial<DockerHostPort> = {}) {
  const removed: string[] = [];
  const pruned: Array<{ keepGb: number; olderThanHours: number; dryRun: boolean }> = [];
  const port: DockerHostPort = {
    inventory: async () => inventory,
    usage: async () => ({ images: kind(30 * GB, 25 * GB), buildCache: kind(20 * GB), volumes: kind(20 * GB, 2 * GB), containers: kind(0, 0) }),
    remove: async (item) => (removed.push(`${item.kind} ${item.name}`), true),
    pruneBuildCache: async (options) => (pruned.push(options), 3 * GB),
    ...over,
  };
  return { port, removed, pruned };
}
const cleanup = (port: DockerHostPort, over: Partial<DockerSettings> = {}) => new DockerCleanup({ host: port, settings: async () => ({ ...settings, ...over }), openCacheVolumes: async () => [] });

describe("DockerCleanup", () => {
  it("removes what the plan names, in order, then trims the build cache to what the settings keep", async () => {
    const { port, removed, pruned } = host();
    const result = await cleanup(port).run({ dryRun: false, trigger: "person" });
    expect(removed).toEqual(["container hardness-left", `image ${repo}:c`]);
    expect(pruned).toEqual([{ keepGb: 20, olderThanHours: 168, dryRun: false }]);
    expect(result).toEqual({
      dryRun: false,
      trigger: "person",
      items: [
        { kind: "container", name: "hardness-left", bytes: 0 },
        { kind: "image", name: `${repo}:c`, bytes: 5 * GB },
        { kind: "build_cache", name: "older than 7 days, over 20 GB kept", bytes: 3 * GB },
      ],
      freedBytes: 8 * GB,
      failed: [],
    });
  });

  it("removes nothing on a dry run, and says what a real run would free", async () => {
    const { port, removed, pruned } = host();
    const result = await cleanup(port).run({ dryRun: true, trigger: "person" });
    expect(removed).toEqual([]);
    expect(pruned).toEqual([{ keepGb: 20, olderThanHours: 168, dryRun: true }]);
    expect(result.freedBytes).toBe(8 * GB);
    expect(result.dryRun).toBe(true);
  });

  it("lists what Docker refused apart, and does not count it as freed", async () => {
    const { port } = host({ remove: async (item: CleanupItem) => item.kind !== "image", pruneBuildCache: async () => 0 });
    const result = await cleanup(port).run({ dryRun: false, trigger: "schedule" });
    expect(result.failed).toEqual([{ kind: "image", name: `${repo}:c`, bytes: 5 * GB }]);
    expect(result.items).toEqual([{ kind: "container", name: "hardness-left", bytes: 0 }]);
    expect(result.freedBytes).toBe(0);
  });

  it("stops between removals when the job is told to stop", async () => {
    const controller = new AbortController();
    const { port, removed } = host({ remove: async (item) => (removed.push(item.name), controller.abort(), true) });
    await expect(cleanup(port).run({ dryRun: false, trigger: "person" }, controller.signal)).rejects.toThrow(/stopped/);
    expect(removed).toEqual(["hardness-left"]);
  });

  it("is the docker_cleanup job's runner, which refuses an input that does not fit", async () => {
    const runner = cleanup(host().port).jobRunner();
    await expect(runner.check({ dryRun: "yes" })).rejects.toThrow();
    await expect(runner.check({ dryRun: true })).resolves.toBeUndefined();
  });
});

const job = (over: Partial<Job>): Job => ({ id: "j", kind: "docker_cleanup", state: "done", createdAt: "2026-12-15T00:00:00.000Z", startedAt: null, finishedAt: "2026-12-15T00:01:00.000Z", error: null, result: null, ...over });
const result = (dryRun: boolean) => ({ dryRun, trigger: "person", items: [], freedBytes: GB, failed: [] });

describe("cleanupRuns", () => {
  it("finds the newest cleanup that ended and was not a dry run, and whether one runs now", () => {
    const jobs = [
      job({ id: "dry", createdAt: "2026-12-15T05:00:00.000Z", result: result(true) }),
      job({ id: "real", createdAt: "2026-12-15T04:00:00.000Z", result: result(false) }),
      job({ id: "other", kind: "release_notes", createdAt: "2026-12-15T06:00:00.000Z" }),
      job({ id: "old", createdAt: "2026-12-14T04:00:00.000Z", result: result(false) }),
    ];
    expect(cleanupRuns(jobs).last?.jobId).toBe("real");
    expect(cleanupRuns(jobs).running).toBe(false);
    expect(cleanupRuns([...jobs, job({ id: "now", state: "running", finishedAt: null })]).running).toBe(true);
  });
});

describe("dockerUsage", () => {
  it("adds the kinds up and names the last cleanup", async () => {
    const usage = await dockerUsage({ host: host().port, jobs: async () => [job({ id: "real", result: result(false) })] });
    expect(usage.totalBytes).toBe(70 * GB);
    expect(usage.kinds.images).toEqual(kind(30 * GB, 25 * GB));
    expect(usage.lastRun).toMatchObject({ jobId: "real", state: "done", result: result(false) });
    expect(usage.running).toBe(false);
  });
});

describe("DockerCleanupSchedule", () => {
  const now = new Date("2026-12-16T03:00:00Z");
  function schedule(over: { settings?: Partial<DockerSettings>; jobs?: Job[]; busy?: boolean; total?: number } = {}) {
    const started: string[] = [];
    const busyInventory: DockerInventory = { ...inventory, containers: [{ id: "r", name: "hardness-run", image: "img", running: true, machine: true }] };
    const port = host({
      inventory: async () => (over.busy ? busyInventory : inventory),
      usage: async () => ({ images: kind(over.total ?? 0), buildCache: kind(0), volumes: kind(0), containers: kind(0) }),
    }).port;
    const s = new DockerCleanupSchedule({ settings: async () => ({ ...settings, ...over.settings }), host: port, jobs: async () => over.jobs ?? [], start: async (trigger) => void started.push(trigger), now: () => now });
    return { s, started };
  }

  it("starts a cleanup when the schedule says so", async () => {
    const { s, started } = schedule();
    await s.tick();
    expect(started).toEqual(["schedule"]);
  });

  it("waits while a run of the machine is going, and while a cleanup already runs", async () => {
    const busy = schedule({ busy: true });
    await busy.s.tick();
    expect(busy.started).toEqual([]);
    const running = schedule({ jobs: [job({ state: "running", finishedAt: null })] });
    await running.s.tick();
    expect(running.started).toEqual([]);
  });

  it("starts early when Docker holds more than the limit", async () => {
    const { s, started } = schedule({ total: 90 * GB, jobs: [job({ finishedAt: "2026-12-16T01:00:00.000Z", createdAt: "2026-12-16T01:00:00.000Z", result: result(false) })] });
    await s.tick();
    expect(started).toEqual(["disk"]);
  });

  it("starts nothing when the schedule is off", async () => {
    const { s, started } = schedule({ settings: { schedule: "off" }, total: 900 * GB });
    await s.tick();
    expect(started).toEqual([]);
  });
});

describe("dockerValues", () => {
  it("reads the defaults for what is not stored, and lays a part of a PATCH over what is", () => {
    expect(dockerValues.read({})).toEqual(settings);
    expect(dockerValues.patch({ schedule: "weekly" }, { diskLimitGb: 120 })).toEqual({ ...settings, schedule: "weekly", diskLimitGb: 120 });
  });

  it("refuses a value that does not fit, and a field it does not know", () => {
    expect(() => dockerValues.patch({}, { schedule: "hourly" })).toThrow();
    expect(() => dockerValues.patch({}, { keepBuildCacheGb: -1 })).toThrow();
    expect(() => dockerValues.patch({}, { prune: true })).toThrow();
  });
});
