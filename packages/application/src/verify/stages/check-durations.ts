// How long each of a repository's checks took on its last successful runs, kept in the machine's state folder, one file per repository.
// Verify reads it to give each check the time it needs (packages/domain/src/verify/check-budget.ts) and writes it after each run.
import { createHash } from "node:crypto";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";

import { type DurationBook, rememberDuration } from "@hardness/domain/verify";

export interface CheckDurations {
  read(repoPath: string): Promise<DurationBook>;
  record(repoPath: string, runs: ReadonlyArray<{ name: string; ms: number }>): Promise<void>;
}

const fileOf = (stateDir: string, repoPath: string) => join(stateDir, "check-durations", `${createHash("sha256").update(repoPath).digest("hex").slice(0, 16)}.json`);

/** The file-backed book. A missing or damaged file reads as no history. */
export function fileCheckDurations(stateDir: string): CheckDurations {
  const read = async (repoPath: string): Promise<DurationBook> => {
    try {
      const parsed: unknown = JSON.parse(await readFile(fileOf(stateDir, repoPath), "utf8"));
      if (typeof parsed !== "object" || parsed === null) return {};
      return Object.fromEntries(Object.entries(parsed).filter(([, v]) => Array.isArray(v)).map(([k, v]) => [k, (v as unknown[]).filter((n): n is number => typeof n === "number" && Number.isFinite(n) && n > 0)]));
    } catch {
      return {};
    }
  };
  return {
    read,
    async record(repoPath, runs) {
      if (runs.length === 0) return;
      let book: DurationBook = await read(repoPath);
      for (const run of runs) book = rememberDuration(book, run.name, run.ms);
      const file = fileOf(stateDir, repoPath);
      await mkdir(join(file, ".."), { recursive: true });
      await writeFile(file, JSON.stringify(book, null, 2));
    },
  };
}
