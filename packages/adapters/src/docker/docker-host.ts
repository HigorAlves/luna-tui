// The host's Docker for the cleanup (`DockerHostPort`): `docker system df` read into the inventory and the usage, and each removal as one plain
// docker call. Nothing is forced: an image a container took meanwhile, or a network still joined, is refused by Docker and reported.
import type { CleanupItem, DockerKindUsage } from "@hardness/contracts";
import type { DockerHostPort } from "@hardness/application/ops";
import type { ExecResult } from "@hardness/application/shared";
import type { DockerInventory } from "@hardness/domain/ops";
import { exec as hostExec } from "@adapters/process/exec.ts";

import { CONTAINER_LABEL } from "./docker.ts";

type Exec = (command: string, args: string[]) => Promise<ExecResult>;
type Row = Record<string, string>;
interface SystemDf {
  Images?: Row[];
  Containers?: Row[];
  Volumes?: Row[];
  BuildCache?: Row[];
}

const UNITS: Record<string, number> = { b: 1, kb: 1e3, mb: 1e6, gb: 1e9, tb: 1e12 };

/** Docker's sizes are decimal: `4.72GB`, `438.3kB`, `9.125GB (29%)`. Anything else is 0. */
export function dockerSize(text: string | undefined): number {
  const found = /^\s*([\d.]+)\s*([kmgt]?b)/i.exec(text ?? "");
  return found ? Math.round(Number(found[1]) * (UNITS[found[2]!.toLowerCase()] ?? 0)) : 0;
}

/** `2026-12-15 15:37:22 -0300 -03` or `2026-12-01 14:29:03.347 +0000 UTC` as an ISO time. */
function dockerTime(text: string | undefined): string {
  const found = /^(\d{4}-\d{2}-\d{2}) (\d{2}:\d{2}:\d{2})(?:\.\d+)? ([+-]\d{2})(\d{2})/.exec(text ?? "");
  return found ? new Date(`${found[1]}T${found[2]}${found[3]}:${found[4]}`).toISOString() : new Date(0).toISOString();
}

const machineContainer = (row: Row): boolean => (row.Labels ?? "").split(",").includes(`${CONTAINER_LABEL}=1`);

export function inventoryOf(df: SystemDf, networks: DockerInventory["networks"]): DockerInventory {
  return {
    images: (df.Images ?? []).map((row) => ({ id: row.ID ?? "", repository: row.Repository ?? "<none>", tag: row.Tag ?? "<none>", createdAt: dockerTime(row.CreatedAt), bytes: dockerSize(row.UniqueSize ?? row.Size) })),
    containers: (df.Containers ?? []).map((row) => ({ id: row.ID ?? "", name: row.Names ?? "", image: row.Image ?? "", running: row.State === "running", machine: machineContainer(row) })),
    volumes: (df.Volumes ?? []).map((row) => ({ name: row.Name ?? "", anonymous: (row.Labels ?? "").includes("com.docker.volume.anonymous"), inUse: (row.Links ?? "0") !== "0", bytes: dockerSize(row.Size) })),
    networks,
  };
}

const KIND_OF: Record<string, "images" | "containers" | "volumes" | "buildCache"> = { Images: "images", Containers: "containers", "Local Volumes": "volumes", "Build Cache": "buildCache" };
const machineName = (name: string | undefined): boolean => (name ?? "").startsWith("hardness-");

/** `docker system df`'s lines, with the machine's part from `-v`: its images and volumes by name, its containers by label. The build cache cannot tell. */
export function usageOf(lines: Row[], df: SystemDf): Record<"images" | "containers" | "volumes" | "buildCache", DockerKindUsage> {
  const sum = (rows: Row[] | undefined, mine: (row: Row) => boolean, size: (row: Row) => string | undefined = (row) => row.Size) => (rows ?? []).filter(mine).reduce((total, row) => total + dockerSize(size(row)), 0);
  const machine = {
    // An image's own layers: the ones it shares are counted once in the total, so its full size would count them again.
    images: sum(df.Images, (row) => machineName(row.Repository), (row) => row.UniqueSize ?? row.Size),
    containers: sum(df.Containers, machineContainer),
    volumes: sum(df.Volumes, (row) => machineName(row.Name)),
    buildCache: null,
  };
  const usage = { images: { totalBytes: 0, reclaimableBytes: 0, machineBytes: machine.images }, containers: { totalBytes: 0, reclaimableBytes: 0, machineBytes: machine.containers }, volumes: { totalBytes: 0, reclaimableBytes: 0, machineBytes: machine.volumes }, buildCache: { totalBytes: 0, reclaimableBytes: 0, machineBytes: null } } as Record<"images" | "containers" | "volumes" | "buildCache", DockerKindUsage>;
  for (const line of lines) {
    const kind = KIND_OF[line.Type ?? ""];
    if (!kind) continue;
    const totalBytes = dockerSize(line.Size);
    const mine = machine[kind];
    usage[kind] = { totalBytes, reclaimableBytes: dockerSize(line.Reclaimable), machineBytes: mine === null ? null : Math.min(mine, totalBytes) };
  }
  return usage;
}

const HOUR_MS = 3_600_000;
/** Networks the cleanup may remove; the rest of the machine's are shared and never listed. */
const RUN_NETWORKS = ["hardness-net-", "hardness-card-"];

export class DockerHost implements DockerHostPort {
  private readonly exec: Exec;
  private readonly now: () => Date;

  constructor(deps: { exec?: Exec; now?: () => Date } = {}) {
    this.exec = deps.exec ?? hostExec;
    this.now = deps.now ?? (() => new Date());
  }

  private async systemDf(): Promise<SystemDf> {
    const answer = await this.exec("docker", ["system", "df", "-v", "--format", "{{json .}}"]);
    if (answer.code !== 0) throw new Error(`docker system df failed: ${answer.stderr.trim()}`);
    return JSON.parse(answer.stdout) as SystemDf;
  }

  private async runNetworks(): Promise<DockerInventory["networks"]> {
    const listed = await this.exec("docker", ["network", "ls", "--format", "{{.Name}}"]);
    const names = listed.stdout.split("\n").map((line) => line.trim()).filter((name) => RUN_NETWORKS.some((prefix) => name.startsWith(prefix)));
    if (names.length === 0) return [];
    const inspected = await this.exec("docker", ["network", "inspect", "-f", "{{.Name}} {{len .Containers}}", ...names]);
    return inspected.stdout
      .split("\n")
      .map((line) => line.trim().split(" "))
      .filter((parts): parts is [string, string] => parts.length === 2)
      .map(([name, count]) => ({ name, containers: Number(count) }));
  }

  async inventory(): Promise<DockerInventory> {
    const [df, networks] = await Promise.all([this.systemDf(), this.runNetworks()]);
    return inventoryOf(df, networks);
  }

  async usage(): Promise<Record<"images" | "containers" | "volumes" | "buildCache", DockerKindUsage>> {
    const answer = await this.exec("docker", ["system", "df", "--format", "{{json .}}"]);
    if (answer.code !== 0) throw new Error(`docker system df failed: ${answer.stderr.trim()}`);
    const lines = answer.stdout.split("\n").filter((line) => line.trim().startsWith("{")).map((line) => JSON.parse(line) as Row);
    return usageOf(lines, await this.systemDf());
  }

  async remove(item: CleanupItem): Promise<boolean> {
    const args = { container: ["rm", "-v", item.name], image: ["rmi", item.name], volume: ["volume", "rm", item.name], network: ["network", "rm", item.name], build_cache: null }[item.kind];
    return args ? (await this.exec("docker", args)).code === 0 : false;
  }

  async pruneBuildCache({ keepGb, olderThanHours, dryRun }: { keepGb: number; olderThanHours: number; dryRun: boolean }): Promise<number> {
    if (dryRun) {
      // No prune has a dry run: the private entries older than the age, as far as they are above what is kept.
      const entries = ((await this.systemDf()).BuildCache ?? []).filter((row) => row.Shared !== "true" && row.InUse !== "true");
      const cutoff = this.now().getTime() - olderThanHours * HOUR_MS;
      const old = entries.filter((row) => Date.parse(dockerTime(row.LastUsedAt)) < cutoff).reduce((sum, row) => sum + dockerSize(row.Size), 0);
      const total = entries.reduce((sum, row) => sum + dockerSize(row.Size), 0);
      return Math.max(0, Math.min(old, total - keepGb * 1e9));
    }
    const answer = await this.exec("docker", ["builder", "prune", "-f", "--filter", `until=${olderThanHours}h`, "--reserved-space", `${keepGb}GB`]);
    if (answer.code !== 0) throw new Error(`docker builder prune failed: ${answer.stderr.trim()}`);
    return dockerSize(/Total:\s*(\S+)/.exec(answer.stdout)?.[1]);
  }
}
