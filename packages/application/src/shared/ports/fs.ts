// The port to the machine's disk: reads that follow no link and stay inside a root, copies and hashes bounded in size. The adapter is `adapters/fs`.
import type { FileHandle } from "node:fs/promises";

import type { BaseAnswerCache } from "@hardness/domain/verify";

export type InsideRepo = { ok: true; abs: string; rel: string } | { ok: false; reason: string };

export interface OpenedFile {
  handle: FileHandle;
  size: number;
}

export interface BaseAnswerStore {
  /** The answers for one repository (by its checkout's path). Reads never throw; a write that cannot be made is dropped. */
  forRepo(repoPath: string): BaseAnswerCache;
}

export interface FsPort {
  /** What a check answered on a base commit, kept on the machine's own disk (`<stateDir>/base-answers/...`). */
  baseAnswerStore(stateDir: string, options?: { cap?: number }): BaseAnswerStore;
  /** Copies a regular file (no link followed, the size cap kept). */
  copyRegularFile(from: string, to: string): Promise<void>;
  /** The sha256 of a regular file, or null when it is not one or is over `maxBytes`. */
  hashRegularFile(path: string, maxBytes: number): Promise<string | null>;
  /** `rel` inside the repository at `repoPath`, resolved with no link followed out of it. */
  insideRepo(repoPath: string, rel: string): Promise<InsideRepo>;
  /** Opens `path` only when it is a regular file inside `base` (or one of `roots`). */
  openInside(path: string, base: string, roots: readonly string[], opening?: () => Promise<void>): Promise<OpenedFile | null>;
  /** Opens a regular file, no link followed. */
  openRegular(path: string): Promise<{ handle: FileHandle; size: number }>;
  readRegularBytes(path: string, maxBytes: number): Promise<Buffer>;
  readRegularFile(path: string, maxBytes: number): Promise<string>;
  /** Redacts every text file under `dir`, answering the files it changed. */
  redactFiles(dir: string, redact: (text: string) => string): Promise<string[]>;
}
