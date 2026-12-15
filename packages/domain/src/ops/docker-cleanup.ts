// What a Docker cleanup removes, and when one is due. Pure: the adapter lists what Docker holds, this says what goes.
// Only the machine's own data goes by default: its stopped containers, its old repository images, the Verify caches of cards that ended and the
// networks of runs that ended. Unused data another tool made goes only when a person opted in (`includeOther`), since nothing tells it apart.
import type { CleanupItem, DockerSettings } from "@hardness/contracts";

export interface DockerInventory {
  /** `repository` and `tag` are `<none>` for a dangling image. `createdAt` is an ISO time. */
  images: Array<{ id: string; repository: string; tag: string; createdAt: string; bytes: number }>;
  /** `image` is the reference or the id the container was made from; `machine` is true for one with the machine's label. */
  containers: Array<{ id: string; name: string; image: string; running: boolean; machine: boolean }>;
  volumes: Array<{ name: string; anonymous: boolean; inUse: boolean; bytes: number }>;
  networks: Array<{ name: string; containers: number }>;
}

export interface CleanupPlanOptions {
  includeOther: boolean;
  /** The Verify cache volumes of the cards still open. */
  openCacheVolumes: ReadonlySet<string>;
}

/** A repository's own runner or dev container image: `hardness-runner-<repo>-<id>`. The base images (`hardness-runner`, `-qa`, `-video`, `-guard`) have a sweep of their own. */
const REPO_IMAGE = /^hardness-(?:runner|devcontainer)-.+-[0-9a-f]{8}$/;
const CACHE_VOLUME = "hardness-vcache-";
/** The networks of one run; `hardness-egress` and the compose network are shared and stay. */
const RUN_NETWORK = /^hardness-(?:net|card)-/;
const DANGLING = "<none>";

const refOf = (image: DockerInventory["images"][number]): string => (image.repository === DANGLING ? image.id : `${image.repository}:${image.tag}`);

export function planCleanup(inventory: DockerInventory, options: CleanupPlanOptions): CleanupItem[] {
  const containers = inventory.containers.filter((c) => c.machine && !c.running);
  const gone = new Set(containers.map((c) => c.id));
  // An image a container keeps using is never removed; a container this cleanup removes uses nothing.
  const used = new Set(inventory.containers.filter((c) => !gone.has(c.id)).map((c) => c.image));
  const inUse = (image: DockerInventory["images"][number]): boolean => used.has(refOf(image)) || used.has(image.id) || used.has(`${image.repository}:${image.tag}`);

  const images: CleanupItem[] = [];
  const byRepo = new Map<string, DockerInventory["images"]>();
  for (const image of inventory.images) {
    if (REPO_IMAGE.test(image.repository)) byRepo.set(image.repository, [...(byRepo.get(image.repository) ?? []), image]);
    else if (options.includeOther && image.repository === DANGLING && !inUse(image)) images.push({ kind: "image", name: image.id, bytes: image.bytes });
  }
  for (const list of byRepo.values()) {
    const newest = [...list].sort((a, b) => Date.parse(b.createdAt) - Date.parse(a.createdAt));
    // The two newest (the build about to be used and the one before), every image in use, and the one before the newest in use: a run sent back goes on.
    const keep = new Set(newest.slice(0, 2));
    const firstUsed = newest.findIndex(inUse);
    if (firstUsed >= 0 && newest[firstUsed + 1]) keep.add(newest[firstUsed + 1]!);
    for (const image of newest) if (!keep.has(image) && !inUse(image)) images.push({ kind: "image", name: refOf(image), bytes: image.bytes });
  }

  const volumes: CleanupItem[] = inventory.volumes
    .filter((v) => !v.inUse && ((v.name.startsWith(CACHE_VOLUME) && !options.openCacheVolumes.has(v.name)) || (options.includeOther && v.anonymous)))
    .map((v) => ({ kind: "volume", name: v.name, bytes: v.bytes }));
  const networks: CleanupItem[] = inventory.networks.filter((n) => n.containers === 0 && RUN_NETWORK.test(n.name)).map((n) => ({ kind: "network", name: n.name, bytes: 0 }));

  return [...containers.map((c): CleanupItem => ({ kind: "container", name: c.name, bytes: 0 })), ...images, ...volumes, ...networks];
}

const HOUR_MS = 3_600_000;
const SCHEDULE_HOURS = { daily: 24, weekly: 24 * 7 } as const;
/** An early cleanup for the disk limit waits this long after the last one, so a limit it cannot meet does not run it all day. */
const DISK_PAUSE_HOURS = 1;
export const GB = 1_000_000_000;

/** Why a cleanup runs now by itself, or null. */
export function cleanupDue(settings: DockerSettings, at: { lastRunAt: Date | null; now: Date; totalBytes: number }): "schedule" | "disk" | null {
  if (settings.schedule === "off") return null;
  const hours = at.lastRunAt ? (at.now.getTime() - at.lastRunAt.getTime()) / HOUR_MS : Number.POSITIVE_INFINITY;
  if (hours >= SCHEDULE_HOURS[settings.schedule]) return "schedule";
  if (at.totalBytes > settings.diskLimitGb * GB && hours >= DISK_PAUSE_HOURS) return "disk";
  return null;
}

/** True while a container of the machine runs: a cleanup then waits, so it never takes what a run is about to use. */
export const machineBusy = (inventory: DockerInventory): boolean => inventory.containers.some((c) => c.machine && c.running);
