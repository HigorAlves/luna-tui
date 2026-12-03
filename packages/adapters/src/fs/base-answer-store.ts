// What a check answered on a base commit, kept on the machine's own disk: `<stateDir>/base-answers/<repo-slug>/<sha256 of the key>.json`.
// The folder is the machine's and no container is ever given it (the stage mounts are the run's folders, the task's session and a code graph,
// each by name); the files are written by the machine after it ran the check in its own clone of the base commit, never by a stage. Build's
// comparison and Verify's read and write the same files, so an answer one asked is not asked again by the other, or after a restart.
import { createHash } from "node:crypto";
import { mkdir, readdir, rename, rm, stat, writeFile } from "node:fs/promises";
import { join } from "node:path";

import type { BaseAnswer, BaseAnswerCache } from "@hardness/domain/verify";
import { repoSlug } from "@adapters/graph/slug.ts";
import { readRegularFile } from "./bounded.ts";

const FILE_CAP_BYTES = 1_000_000;
/** Answers kept per repository; the oldest are removed past it. */
const DEFAULT_CAP = 200;

const isAnswer = (value: unknown): value is BaseAnswer => {
  if (value === null || typeof value !== "object") return false;
  const a = value as Record<string, unknown>;
  return typeof a.red === "boolean" && typeof a.at === "number" && (a.output === undefined || typeof a.output === "string") && (a.steady === undefined || typeof a.steady === "boolean");
};

export interface BaseAnswerStore {
  /** The answers for one repository (by its checkout's path). Reads never throw; a write that cannot be made is dropped. */
  forRepo(repoPath: string): BaseAnswerCache;
}

export function baseAnswerStore(stateDir: string, options: { cap?: number } = {}): BaseAnswerStore {
  const cap = options.cap ?? DEFAULT_CAP;
  return {
    forRepo(repoPath) {
      const dir = join(stateDir, "base-answers", repoSlug(repoPath));
      const fileOf = (key: string) => join(dir, `${createHash("sha256").update(key).digest("hex")}.json`);
      return {
        async get(key) {
          try {
            const parsed = JSON.parse(await readRegularFile(fileOf(key), FILE_CAP_BYTES)) as { key?: unknown; answer?: unknown };
            return parsed.key === key && isAnswer(parsed.answer) ? parsed.answer : undefined;
          } catch {
            return undefined;
          }
        },
        async set(key, answer) {
          try {
            await mkdir(dir, { recursive: true });
            const path = fileOf(key);
            const tmp = `${path}.${process.pid}.tmp`;
            await writeFile(tmp, JSON.stringify({ key, answer }), { mode: 0o600 });
            await rename(tmp, path);
            await prune(dir, cap);
          } catch {
            // The answer is dropped: the question is asked again next time.
          }
        },
      };
    },
  };
}

/** Removes the oldest answers of a repository's folder beyond `cap`. */
async function prune(dir: string, cap: number): Promise<void> {
  const names = (await readdir(dir)).filter((n) => n.endsWith(".json"));
  if (names.length <= cap) return;
  const dated = await Promise.all(names.map(async (n) => ({ n, at: (await stat(join(dir, n)).catch(() => null))?.mtimeMs ?? 0 })));
  dated.sort((a, b) => a.at - b.at);
  for (const { n } of dated.slice(0, names.length - cap)) await rm(join(dir, n), { force: true });
}
