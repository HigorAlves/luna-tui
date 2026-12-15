// The ops feature's own port: the host's Docker, as the cleanup reads and trims it.
import type { CleanupItem, DockerKindUsage } from "@hardness/contracts";
import type { DockerInventory } from "@hardness/domain/ops";
import { Token } from "typedi";

export interface DockerHostPort {
  /** What Docker holds, for the cleanup's plan. */
  inventory(): Promise<DockerInventory>;
  /** How much each kind holds, and how much of it is unused. */
  usage(): Promise<{ images: DockerKindUsage; buildCache: DockerKindUsage; volumes: DockerKindUsage; containers: DockerKindUsage }>;
  /** Removes one item; false when Docker refused (a container took the image meanwhile). Never forces. */
  remove(item: CleanupItem): Promise<boolean>;
  /** Trims the build cache to `keepGb`, only of entries older than `olderThanHours`; the bytes freed, or on a dry run the bytes it would free at most. */
  pruneBuildCache(options: { keepGb: number; olderThanHours: number; dryRun: boolean }): Promise<number>;
}

/** The composition root binds the adapter's host on it. */
export const DOCKER_HOST = new Token<DockerHostPort>("docker-host");
