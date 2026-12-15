// What a Docker cleanup removes, and when one is due. The machine's own data goes; what a person or another tool made stays unless they opted in.
import { describe, expect, it } from "vitest";

import { type DockerInventory, cleanupDue, machineBusy, planCleanup } from "../docker-cleanup.ts";

const GB = 1_000_000_000;
const image = (repository: string, tag: string, createdAt: string, over: Partial<DockerInventory["images"][number]> = {}) => ({ id: `sha256:${repository}-${tag}`, repository, tag, createdAt, bytes: 5 * GB, ...over });
const container = (name: string, image: string, over: Partial<DockerInventory["containers"][number]> = {}) => ({ id: name, name, image, running: false, machine: true, ...over });
const empty: DockerInventory = { images: [], containers: [], volumes: [], networks: [] };
const plan = (inventory: Partial<DockerInventory>, over: { includeOther?: boolean; openCacheVolumes?: string[] } = {}) =>
  planCleanup({ ...empty, ...inventory }, { includeOther: over.includeOther ?? false, openCacheVolumes: new Set(over.openCacheVolumes ?? []) });
const names = (items: Array<{ kind: string; name: string }>) => items.map((i) => `${i.kind} ${i.name}`);

describe("planCleanup: runner images", () => {
  const repo = "hardness-runner-discover-2159c7b7";
  const images = [
    image(repo, "a1", "2026-12-15T18:37:00Z"),
    image(repo, "b2", "2026-12-15T16:49:00Z"),
    image(repo, "c3", "2026-12-15T15:37:00Z"),
    image(repo, "d4", "2026-12-14T23:25:00Z"),
  ];

  it("keeps the image a container uses and the newest one before it; a newer one not yet used stays too; older ones go", () => {
    const items = plan({ images, containers: [container("hardness-x-verifying-1", `${repo}:b2`, { running: true })] });
    expect(names(items)).toEqual([`image ${repo}:d4`]);
  });

  it("keeps the newest two of a repository no container uses", () => {
    expect(names(plan({ images }))).toEqual([`image ${repo}:c3`, `image ${repo}:d4`]);
  });

  it("never removes an image a stopped container still uses", () => {
    const items = plan({ images, containers: [container("someone-else", `${repo}:d4`, { machine: false })] });
    expect(names(items).filter((n) => n.startsWith("image"))).toEqual([`image ${repo}:c3`]);
  });

  it("knows a used image by its id too", () => {
    const items = plan({ images, containers: [container("hardness-y", "sha256:hardness-runner-discover-2159c7b7-d4", { running: true, machine: false })] });
    expect(names(items)).toEqual([`image ${repo}:c3`]);
  });

  it("leaves the base runner images, other tools' images and dangling ones alone unless asked", () => {
    const others = [image("hardness-runner", "old", "2026-01-01T00:00:00Z"), image("hardness-runner-qa", "old", "2026-01-01T00:00:00Z"), image("postgres", "16", "2026-01-01T00:00:00Z"), image("<none>", "<none>", "2026-01-01T00:00:00Z")];
    expect(plan({ images: others })).toEqual([]);
    expect(names(plan({ images: others }, { includeOther: true }))).toEqual(["image sha256:<none>-<none>"]);
  });
});

describe("planCleanup: containers, volumes and networks", () => {
  it("removes the machine's stopped containers, never a running one or another tool's", () => {
    const items = plan({ containers: [container("hardness-a", "img"), container("hardness-b", "img", { running: true }), container("mine", "img", { machine: false })] });
    expect(names(items)).toEqual(["container hardness-a"]);
  });

  it("removes the Verify cache volume of a card that is not open, and never the machine's own database volume", () => {
    const volumes = [
      { name: "hardness-vcache-gone-11111111-change", anonymous: false, inUse: false, bytes: GB },
      { name: "hardness-vcache-open-22222222-base", anonymous: false, inUse: false, bytes: GB },
      { name: "hardness-vcache-busy-33333333-base", anonymous: false, inUse: true, bytes: GB },
      { name: "hardness-dev_pgdata", anonymous: false, inUse: false, bytes: GB },
      { name: "4f0c", anonymous: true, inUse: false, bytes: GB },
    ];
    expect(names(plan({ volumes }, { openCacheVolumes: ["hardness-vcache-open-22222222-base"] }))).toEqual(["volume hardness-vcache-gone-11111111-change"]);
    expect(names(plan({ volumes }, { includeOther: true, openCacheVolumes: ["hardness-vcache-open-22222222-base"] }))).toEqual(["volume hardness-vcache-gone-11111111-change", "volume 4f0c"]);
  });

  it("removes the machine's run networks with no container left, never its shared ones", () => {
    const networks = [
      { name: "hardness-net-r1", containers: 0 },
      { name: "hardness-card-hardness-x-plan-1", containers: 0 },
      { name: "hardness-card-hardness-y-plan-1", containers: 2 },
      { name: "hardness-dev_default", containers: 0 },
      { name: "hardness-egress", containers: 0 },
    ];
    expect(names(plan({ networks }))).toEqual(["network hardness-net-r1", "network hardness-card-hardness-x-plan-1"]);
  });

  it("does not count an image as used by a container the same cleanup removes", () => {
    const repo = "hardness-runner-gatherapi-27956b10";
    const images = [image(repo, "new", "2026-12-15T18:00:00Z"), image(repo, "mid", "2026-12-15T12:00:00Z"), image(repo, "old", "2026-12-14T12:00:00Z")];
    const items = plan({ images, containers: [container("hardness-left", `${repo}:old`)] });
    expect(names(items)).toEqual(["container hardness-left", `image ${repo}:old`]);
  });
});

describe("cleanupDue", () => {
  const settings = { schedule: "daily" as const, diskLimitGb: 80, keepBuildCacheGb: 20, includeOther: false };
  const now = new Date("2026-12-16T03:00:00Z");
  const hoursAgo = (h: number) => new Date(now.getTime() - h * 3_600_000);

  it("is due by the schedule once a day or a week has passed since the last run, and at once with no run yet", () => {
    expect(cleanupDue(settings, { lastRunAt: null, now, totalBytes: 0 })).toBe("schedule");
    expect(cleanupDue(settings, { lastRunAt: hoursAgo(23), now, totalBytes: 0 })).toBeNull();
    expect(cleanupDue(settings, { lastRunAt: hoursAgo(24), now, totalBytes: 0 })).toBe("schedule");
    expect(cleanupDue({ ...settings, schedule: "weekly" }, { lastRunAt: hoursAgo(24 * 6), now, totalBytes: 0 })).toBeNull();
    expect(cleanupDue({ ...settings, schedule: "weekly" }, { lastRunAt: hoursAgo(24 * 7), now, totalBytes: 0 })).toBe("schedule");
  });

  it("is due early when Docker holds more than the limit, but not again within the hour", () => {
    expect(cleanupDue(settings, { lastRunAt: hoursAgo(2), now, totalBytes: 81 * GB })).toBe("disk");
    expect(cleanupDue(settings, { lastRunAt: hoursAgo(0.5), now, totalBytes: 81 * GB })).toBeNull();
  });

  it("is never due by itself when the schedule is off", () => {
    expect(cleanupDue({ ...settings, schedule: "off" }, { lastRunAt: null, now, totalBytes: 500 * GB })).toBeNull();
  });
});

describe("machineBusy", () => {
  it("is true while a container of the machine runs", () => {
    expect(machineBusy({ ...empty, containers: [container("hardness-a", "img")] })).toBe(false);
    expect(machineBusy({ ...empty, containers: [container("hardness-a", "img", { running: true })] })).toBe(true);
    expect(machineBusy({ ...empty, containers: [container("mine", "img", { running: true, machine: false })] })).toBe(false);
  });
});
