// The host's Docker as the cleanup reads it: `docker system df` parsed into the inventory and the usage, and each removal as one plain docker call.
import { describe, expect, it } from "vitest";

import { DockerHost, dockerSize, inventoryOf, usageOf } from "../docker-host.ts";

const GB = 1_000_000_000;
const df = {
  Images: [
    { ID: "sha256:aaa", Repository: "hardness-runner-discover-2159c7b7", Tag: "ac8f02ddd3ceecbb", CreatedAt: "2026-12-15 15:37:22 -0300 -03", Size: "4.72GB", UniqueSize: "3.075GB", Containers: "1" },
    { ID: "sha256:bbb", Repository: "postgres", Tag: "16", CreatedAt: "2026-11-01 10:00:00 +0000 UTC", Size: "450MB", UniqueSize: "450MB", Containers: "1" },
  ],
  Containers: [
    { ID: "c1", Names: "hardness-x-verifying-9", Image: "hardness-runner-discover-2159c7b7:ac8f02ddd3ceecbb", State: "running", Labels: "desktop.docker.io/binds/0/Target=/in,dev.hardness.stage=1", Size: "41kB" },
    { ID: "c2", Names: "hardness-dev-postgres-1", Image: "postgres:16", State: "running", Labels: "com.docker.compose.project=hardness-dev", Size: "0B" },
  ],
  Volumes: [
    { Name: "210c26", Labels: "com.docker.volume.anonymous=", Links: "0", Size: "116.1MB" },
    { Name: "hardness-dev_pgdata", Labels: "com.docker.compose.project=hardness-dev", Links: "1", Size: "1.5GB" },
  ],
  BuildCache: [
    { ID: "old", InUse: "false", Shared: "false", LastUsedAt: "2026-12-01 14:29:03.347563962 +0000 UTC", Size: "2GB" },
    { ID: "new", InUse: "false", Shared: "false", LastUsedAt: "2026-12-15 14:29:03.347563962 +0000 UTC", Size: "3GB" },
    { ID: "shared", InUse: "false", Shared: "true", LastUsedAt: "2026-12-01 14:29:03.347563962 +0000 UTC", Size: "9GB" },
  ],
};
const lines = [
  { Type: "Images", Size: "30.86GB", Reclaimable: "9.125GB (29%)" },
  { Type: "Containers", Size: "438.3kB", Reclaimable: "0B (0%)" },
  { Type: "Local Volumes", Size: "20.04GB", Reclaimable: "18.18GB (90%)" },
  { Type: "Build Cache", Size: "48.55GB", Reclaimable: "19.76GB" },
];

describe("dockerSize", () => {
  it("reads Docker's decimal sizes", () => {
    expect(dockerSize("0B")).toBe(0);
    expect(dockerSize("438.3kB")).toBe(438_300);
    expect(dockerSize("116.1MB")).toBe(116_100_000);
    expect(dockerSize("4.72GB")).toBe(4_720_000_000);
    expect(dockerSize("9.125GB (29%)")).toBe(9_125_000_000);
    expect(dockerSize("1.2TB")).toBe(1_200_000_000_000);
    expect(dockerSize("N/A")).toBe(0);
  });
});

describe("inventoryOf", () => {
  it("turns `docker system df -v` and the run networks into the cleanup's inventory", () => {
    expect(inventoryOf(df, [{ name: "hardness-net-r1", containers: 0 }])).toEqual({
      images: [
        { id: "sha256:aaa", repository: "hardness-runner-discover-2159c7b7", tag: "ac8f02ddd3ceecbb", createdAt: "2026-12-15T18:37:22.000Z", bytes: 3_075_000_000 },
        { id: "sha256:bbb", repository: "postgres", tag: "16", createdAt: "2026-11-01T10:00:00.000Z", bytes: 450_000_000 },
      ],
      containers: [
        { id: "c1", name: "hardness-x-verifying-9", image: "hardness-runner-discover-2159c7b7:ac8f02ddd3ceecbb", running: true, machine: true },
        { id: "c2", name: "hardness-dev-postgres-1", image: "postgres:16", running: true, machine: false },
      ],
      volumes: [
        { name: "210c26", anonymous: true, inUse: false, bytes: 116_100_000 },
        { name: "hardness-dev_pgdata", anonymous: false, inUse: true, bytes: 1_500_000_000 },
      ],
      networks: [{ name: "hardness-net-r1", containers: 0 }],
    });
  });
});

describe("usageOf", () => {
  it("never says the machine's part is more than the kind holds", () => {
    const small = [{ Type: "Images", Size: "1GB", Reclaimable: "0B (0%)" }];
    expect(usageOf(small, df).images.machineBytes).toBe(1_000_000_000);
  });

  it("reads each kind's size and unused part, and what of it the machine made", () => {
    expect(usageOf(lines, df)).toEqual({
      images: { totalBytes: 30_860_000_000, reclaimableBytes: 9_125_000_000, machineBytes: 3_075_000_000 },
      containers: { totalBytes: 438_300, reclaimableBytes: 0, machineBytes: 41_000 },
      volumes: { totalBytes: 20_040_000_000, reclaimableBytes: 18_180_000_000, machineBytes: 1_500_000_000 },
      buildCache: { totalBytes: 48_550_000_000, reclaimableBytes: 19_760_000_000, machineBytes: null },
    });
  });
});

describe("DockerHost", () => {
  function fake(answers: Record<string, { code?: number; stdout?: string }> = {}) {
    const calls: string[][] = [];
    const host = new DockerHost({
      exec: async (_command, args) => {
        calls.push(args);
        const answer = answers[args.slice(0, 2).join(" ")] ?? {};
        return { code: answer.code ?? 0, stdout: answer.stdout ?? "", stderr: "" };
      },
      now: () => new Date("2026-12-16T00:00:00Z"),
    });
    return { host, calls };
  }

  it("removes each kind with its own plain call, never forced, and says when Docker refused", async () => {
    const { host, calls } = fake({ "rmi hardness-runner-x-1:a": { code: 1 } });
    expect(await host.remove({ kind: "container", name: "hardness-a", bytes: 0 })).toBe(true);
    expect(await host.remove({ kind: "image", name: "hardness-runner-x-1:a", bytes: 0 })).toBe(false);
    await host.remove({ kind: "volume", name: "hardness-vcache-a", bytes: 0 });
    await host.remove({ kind: "network", name: "hardness-net-r1", bytes: 0 });
    expect(calls).toEqual([["rm", "-v", "hardness-a"], ["rmi", "hardness-runner-x-1:a"], ["volume", "rm", "hardness-vcache-a"], ["network", "rm", "hardness-net-r1"]]);
  });

  it("prunes the build cache by age down to what is kept, and reads what it freed", async () => {
    const { host, calls } = fake({ "builder prune": { stdout: "ID\tRECLAIMABLE\tSIZE\nabc\ttrue\t1GB\nTotal:\t20.38GB\n" } });
    expect(await host.pruneBuildCache({ keepGb: 20, olderThanHours: 168, dryRun: false })).toBe(20_380_000_000);
    expect(calls).toEqual([["builder", "prune", "-f", "--filter", "until=168h", "--reserved-space", "20GB"]]);
  });

  it("on a dry run prunes nothing and counts the private entries older than the age, above what is kept", async () => {
    const { host, calls } = fake({ "system df": { stdout: JSON.stringify(df) } });
    expect(await host.pruneBuildCache({ keepGb: 0, olderThanHours: 168, dryRun: true })).toBe(2 * GB);
    expect(await host.pruneBuildCache({ keepGb: 4, olderThanHours: 168, dryRun: true })).toBe(1 * GB);
    expect(calls.every((c) => c[0] === "system")).toBe(true);
  });
});
