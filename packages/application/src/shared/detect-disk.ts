// Detects a worktree's own checks by reading the disk: the I/O half of the domain's `detectChecks`.
import { readFile as read } from "node:fs/promises";
import { join } from "node:path";

import { type DetectedChecks, type DetectFs, detectChecks } from "@hardness/domain/build";

export const diskFs = (root: string): DetectFs => ({
  readFile: (name) => read(join(root, name), "utf8").catch(() => null),
  exists: (name) =>
    read(join(root, name)).then(
      () => true,
      () => false,
    ),
});

export const detectChecksOnDisk = (worktreePath: string): Promise<DetectedChecks> => detectChecks(worktreePath, diskFs(worktreePath));
