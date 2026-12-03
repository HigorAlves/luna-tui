// The local copy of an Evidence Pack and its media: `<stateDir>/evidence/<task>/<sha>/`. It is
// the media store when the machine has no GitHub token, and what Ship publishes from when it has
// one. The task id and sha come from the machine; file names come from a container, so they are
// reduced to `[A-Za-z0-9._-]` and nothing but a regular file under the size cap is copied.
import { lstat, mkdir, readdir, rm, stat, writeFile } from "node:fs/promises";
import { join } from "node:path";

import { EvidencePack } from "@hardness/contracts";

import type { FsPort } from "@application/shared/ports/fs.ts";

const MEGABYTE = 1024 * 1024;
export const MAX_MEDIA_BYTES = 512 * MEGABYTE;
const DAY_MS = 86_400_000;
/** Evidence is kept 180 days unless the repository says otherwise; `MACHINE_RETENTION_DAYS` does not apply to it. */
export const DEFAULT_EVIDENCE_RETENTION_DAYS = 180;

/** The days a pack's local copies are kept: the repository's `evidence.retention_days` (0 keeps them), else 180 for a card whose repository is gone. */
export function evidenceRetentionDays(policy: { factory: { evidence: { retention_days: number } } } | null): number {
  return policy ? policy.factory.evidence.retention_days : DEFAULT_EVIDENCE_RETENTION_DAYS;
}
const SAFE_SEGMENT = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;

/** A file name a container chose, made safe: separators and anything odd become `_`, no leading dot. */
export function safeName(label: string): string {
  const flat = label.replace(/[^A-Za-z0-9._-]/g, "_").replace(/^[._]+/, "");
  if (flat.length <= 120) return flat === "" ? "file" : flat;
  // A cut keeps the extension: `.har` is how a HAR is told apart by name, and a content type comes from the extension.
  const ext = /\.[A-Za-z0-9]{1,8}$/.exec(flat)?.[0] ?? "";
  return flat.slice(0, 120 - ext.length) + ext;
}

export interface EvidenceStoreOptions {
  maxFileBytes?: number;
}

export class EvidenceStore {
  private readonly maxFileBytes: number;

  constructor(
    private readonly stateDir: string,
    private readonly fs: Pick<FsPort, "copyRegularFile" | "readRegularFile">,
    options: EvidenceStoreOptions = {},
  ) {
    this.maxFileBytes = options.maxFileBytes ?? MAX_MEDIA_BYTES;
  }

  /** Where a task's evidence at one commit lives; throws on an id that is not one path segment. */
  dirFor(taskId: string, sha: string): string {
    for (const part of [taskId, sha]) if (!SAFE_SEGMENT.test(part)) throw new Error(`not a safe evidence path segment: ${part}`);
    return join(this.stateDir, "evidence", taskId, sha);
  }

  /** Copies each regular file (no symlink, no directory, under the cap) into the task's dir and says where each went. */
  async keep(taskId: string, sha: string, files: { path: string; label: string }[]): Promise<{ label: string; path: string; index: number }[]> {
    const dir = this.dirFor(taskId, sha);
    await mkdir(dir, { recursive: true });
    const taken = new Set<string>(["pack.json"]);
    const kept: { label: string; path: string; index: number }[] = [];
    for (const [index, file] of files.entries()) {
      const info = await lstat(file.path).catch(() => null);
      if (!info?.isFile() || info.size > this.maxFileBytes) continue;
      let name = safeName(file.label);
      for (let n = 2; taken.has(name); n++) name = `${n}-${safeName(file.label)}`;
      taken.add(name);
      const dest = join(dir, name);
      // Through the open file, never following a link: a file swapped in after the check is refused here.
      if (!(await this.fs.copyRegularFile(file.path, dest).then(() => true, () => false))) continue;
      kept.push({ label: file.label, path: dest, index });
    }
    return kept;
  }

  /** Writes a text file (the terminal capture, the checks' excerpt) beside the media and says where it went. The name is made safe like any other. */
  async keepText(taskId: string, sha: string, name: string, text: string): Promise<{ label: string; path: string }> {
    const dir = this.dirFor(taskId, sha);
    await mkdir(dir, { recursive: true });
    const file = safeName(name);
    const path = join(dir, file === "pack.json" ? "pack-text.json" : file);
    await writeFile(path, text);
    return { label: name === file ? name : file, path };
  }

  /** The pack the machine itself kept for a commit (local paths in its media), or null when there is none or it is not one. Never the published pack on the task row. */
  async readPack(taskId: string, sha: string): Promise<EvidencePack | null> {
    try {
      const parsed = EvidencePack.safeParse(JSON.parse(await this.fs.readRegularFile(join(this.dirFor(taskId, sha), "pack.json"), 2 * MEGABYTE)));
      return parsed.success ? parsed.data : null;
    } catch {
      return null;
    }
  }

  /** `pack.json` beside the media: what the sweep dates a store entry by. */
  async writePack(taskId: string, sha: string, pack: unknown): Promise<void> {
    const dir = this.dirFor(taskId, sha);
    await mkdir(dir, { recursive: true });
    await writeFile(join(dir, "pack.json"), JSON.stringify(pack, null, 2));
  }
}

/** Removes `<task>/<sha>` dirs whose `pack.json` (else the dir) is older than the retention. 0 keeps everything.
 *  `retention` may be a function of the task id, so a repo's own `evidence.retention_days` wins over the machine's. Returns how many were removed. */
export async function sweepEvidenceStore(stateDir: string, retention: number | ((taskId: string) => Promise<number>), now: Date): Promise<number> {
  const root = join(stateDir, "evidence");
  const tasks = await readdir(root).catch(() => [] as string[]);
  let removed = 0;
  for (const task of tasks) {
    const days = typeof retention === "number" ? retention : await retention(task).catch(() => 0);
    if (days <= 0) continue;
    const taskDir = join(root, task);
    for (const sha of await readdir(taskDir).catch(() => [] as string[])) {
      const dir = join(taskDir, sha);
      const info = (await stat(join(dir, "pack.json")).catch(() => null)) ?? (await stat(dir).catch(() => null));
      if (!info || now.getTime() - info.mtimeMs <= days * DAY_MS) continue;
      await rm(dir, { recursive: true, force: true });
      removed++;
    }
    if ((await readdir(taskDir).catch(() => ["x"])).length === 0) await rm(taskDir, { recursive: true, force: true });
  }
  return removed;
}
