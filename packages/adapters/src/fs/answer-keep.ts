// What a model answered, kept on the machine's own disk: `<stateDir>/answer-keep/<name>/<sha256 of the key>.json`.
// The folder is the machine's and no container is given it. The same shape as the base answers: atomic write, oldest removed past the cap.
import { createHash } from "node:crypto";
import { mkdir, readdir, rename, rm, stat, writeFile } from "node:fs/promises";
import { join } from "node:path";

import type { AnswerKeep } from "@hardness/application/shared";
import { readRegularFile } from "./bounded.ts";

const FILE_CAP_BYTES = 200_000;
const DEFAULT_CAP = 5000;

export function answerKeep(stateDir: string, name: string, options: { cap?: number } = {}): AnswerKeep {
  const cap = options.cap ?? DEFAULT_CAP;
  const dir = join(stateDir, "answer-keep", name);
  const fileOf = (key: string) => join(dir, `${createHash("sha256").update(key).digest("hex")}.json`);
  return {
    async get(key) {
      try {
        const parsed = JSON.parse(await readRegularFile(fileOf(key), FILE_CAP_BYTES)) as { key?: unknown; value?: unknown };
        return parsed.key === key ? parsed.value : undefined;
      } catch {
        return undefined;
      }
    },
    async set(key, value) {
      try {
        await mkdir(dir, { recursive: true });
        const path = fileOf(key);
        const tmp = `${path}.${process.pid}.tmp`;
        await writeFile(tmp, JSON.stringify({ key, value }), { mode: 0o600 });
        await rename(tmp, path);
        await prune(dir, cap);
      } catch {
        // Dropped: the question is asked again next time.
      }
    },
  };
}

async function prune(dir: string, cap: number): Promise<void> {
  const names = (await readdir(dir)).filter((n) => n.endsWith(".json"));
  if (names.length <= cap) return;
  const dated = await Promise.all(names.map(async (n) => ({ n, at: (await stat(join(dir, n)).catch(() => null))?.mtimeMs ?? 0 })));
  dated.sort((a, b) => a.at - b.at);
  for (const { n } of dated.slice(0, names.length - cap)) await rm(join(dir, n), { force: true });
}
