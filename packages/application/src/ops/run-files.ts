// The bytes a task's runs left (RFC 0015): an artifact by its row, an evidence file by its place in the
// machine's own pack. No path comes from a client: the row names the file, and it must be inside a folder
// of the task's own runs, or of its evidence, once every link is resolved.
import { basename, isAbsolute, join } from "node:path";

import type { EvidencePack } from "@hardness/contracts";

import { type FsPort, type OpenedFile } from "@application/shared/ports/fs.ts";
import type { ArtifactRow, StageRunRow } from "@hardness/domain/tasks";

export interface RunFilesDeps {
  stateDir: string;
  fs: Pick<FsPort, "openInside">;
  artifactsOf(taskId: string): Promise<ArtifactRow[]>;
  runsOf(taskId: string): Promise<Pick<StageRunRow, "id">[]>;
  /** The commit of the task's evidence pack; null with none. */
  evidenceShaOf(taskId: string): Promise<string | null>;
  /** The pack the machine keeps for that commit, with its files' places here. */
  packOf(taskId: string, sha: string): Promise<EvidencePack | null>;
  /** The names in `<stateDir>/runs`. */
  runFolders(): Promise<string[]>;
}

export interface ServedFile extends OpenedFile {
  name: string;
}

export interface EvidenceFile {
  index: number;
  kind: string;
  name: string;
  label: string;
  /** Where its bytes are read. */
  href: string;
}

export class RunFiles {
  constructor(private readonly deps: RunFilesDeps) {}

  /** The artifact's open file; null when the task has none by that id, or its file is gone or not where it may be. */
  async artifact(taskId: string, artifactId: string): Promise<ServedFile | null> {
    const row = (await this.deps.artifactsOf(taskId)).find((a) => a.id === artifactId);
    if (!row) return null;
    // A path from before artifacts were kept whole is relative to its run's files.
    const path = isAbsolute(row.path) ? row.path : join(this.deps.stateDir, "runs", row.stageRunId, "files", row.path.replace(/^files\//, ""));
    return this.open(taskId, path);
  }

  /** The files of the task's evidence pack; null when it has no pack. */
  async evidence(taskId: string): Promise<{ sha: string; files: EvidenceFile[] } | null> {
    const pack = await this.pack(taskId);
    if (!pack) return null;
    const { sha, media } = pack;
    return { sha, files: media.flatMap((m, index) => (isAbsolute(m.path) ? [m] : []).map(() => ({ index, kind: m.kind, name: basename(m.path), label: m.label, href: `/tasks/${taskId}/evidence/${sha}/${index}` }))) };
  }

  /** One evidence file's open file. The commit must be the pack's: a place in another pack is another file. */
  async evidenceFile(taskId: string, sha: string, index: number): Promise<ServedFile | null> {
    const pack = await this.pack(taskId);
    const media = pack && pack.sha === sha ? pack.media[index] : undefined;
    return media ? this.open(taskId, media.path) : null;
  }

  private async pack(taskId: string): Promise<{ sha: string; media: Array<{ kind: string; label: string; path: string }> } | null> {
    const sha = await this.deps.evidenceShaOf(taskId);
    const pack = sha === null ? null : await this.deps.packOf(taskId, sha).catch(() => null);
    if (sha === null || !pack) return null;
    return { sha, media: pack.media.map((m) => ({ kind: m.kind, label: m.label, path: m.localPath ?? m.url })) };
  }

  private async open(taskId: string, path: string): Promise<ServedFile | null> {
    const opened = await this.deps.fs.openInside(path, this.deps.stateDir, await this.roots(taskId));
    return opened ? { ...opened, name: basename(path) } : null;
  }

  /** The `files` of the task's runs and of their sub-runs (what the machine copied out of them), never what else a run's folder holds: its input, its secrets, its login, the container's own output. */
  private async roots(taskId: string): Promise<string[]> {
    const [runs, names] = await Promise.all([this.deps.runsOf(taskId), this.deps.runFolders()]);
    return [
      join("evidence", taskId),
      ...runs.flatMap(({ id }) => [id, ...names.filter((name) => name.startsWith(`${id}-`))].map((name) => join("runs", name, "files"))),
    ];
  }
}
