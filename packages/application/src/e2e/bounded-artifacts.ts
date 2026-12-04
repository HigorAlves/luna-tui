// The artifact check of a browser run: looks at files a container wrote (a name only, a regular file, never a link, never opened).
import { lstat } from "node:fs/promises";
import { join } from "node:path";

import { ARTIFACT_BYTES_MAX, ARTIFACT_NAME } from "@hardness/domain/e2e";

/** The names that are plain file names of regular files in `dir` (not a link, not a directory, within the size cap); the rest are dropped. */
export async function boundedArtifacts(names: readonly string[], dir: string | null): Promise<string[]> {
  if (!dir) return [];
  const kept: string[] = [];
  for (const name of names) {
    if (!ARTIFACT_NAME.test(name)) continue;
    const info = await lstat(join(dir, name)).catch(() => null);
    if (info?.isFile() && info.size <= ARTIFACT_BYTES_MAX) kept.push(name);
  }
  return kept;
}
