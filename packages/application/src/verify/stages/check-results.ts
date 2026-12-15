// What each of a card's checks last answered on Verify, kept in the machine's state folder, one file per card: a later Verify keeps a pass the
// fix could not change (packages/domain/src/verify/check-reuse.ts). A check that fails is forgotten, so it always runs again.
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";

import type { KeptCheck } from "@hardness/domain/verify";

export interface CheckResults {
  read(taskId: string): Promise<Record<string, KeptCheck>>;
  record(taskId: string, ran: { passed: ReadonlyArray<{ name: string; commit: string; base: string | null }>; failed: readonly string[] }): Promise<void>;
}

const fileOf = (stateDir: string, taskId: string) => join(stateDir, "check-results", `${taskId.replace(/[^A-Za-z0-9-]/g, "_")}.json`);

/** The file-backed book. A missing or damaged file reads as nothing kept. */
export function fileCheckResults(stateDir: string): CheckResults {
  const read = async (taskId: string): Promise<Record<string, KeptCheck>> => {
    try {
      const parsed: unknown = JSON.parse(await readFile(fileOf(stateDir, taskId), "utf8"));
      if (typeof parsed !== "object" || parsed === null) return {};
      return Object.fromEntries(
        Object.entries(parsed).filter((entry): entry is [string, KeptCheck] => {
          const v = entry[1] as Partial<KeptCheck> | null;
          return typeof v === "object" && v !== null && typeof v.commit === "string" && (typeof v.base === "string" || v.base === null);
        }),
      );
    } catch {
      return {};
    }
  };
  return {
    read,
    async record(taskId, ran) {
      if (ran.passed.length === 0 && ran.failed.length === 0) return;
      const book = await read(taskId);
      for (const name of ran.failed) delete book[name];
      for (const p of ran.passed) book[p.name] = { commit: p.commit, base: p.base };
      const file = fileOf(stateDir, taskId);
      await mkdir(join(file, ".."), { recursive: true });
      await writeFile(file, JSON.stringify(book, null, 2));
    },
  };
}
