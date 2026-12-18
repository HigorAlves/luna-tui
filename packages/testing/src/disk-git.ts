// A git for tests that keep a repository's files in a plain folder: the folder stands for the default branch, and its "commit" changes when a config file does.
import { lstatSync, readFileSync } from "node:fs";
import { join } from "node:path";

import type { BlobAt } from "@hardness/application/shared";

const WATCHED = ["luna.yaml", "PIPELINE.md"];

export const diskGit = {
  defaultBranchCommit: async (repoPath: string) => ({
    ref: "refs/heads/main",
    commit: WATCHED.map((name) => { try { const info = lstatSync(join(repoPath, name)); return `${info.mtimeMs}:${info.size}`; } catch { return "none"; } }).join("|"),
  }),
  blobAt: async (repoPath: string, _commit: string, path: string, maxBytes: number): Promise<BlobAt> => {
    let info;
    try {
      info = lstatSync(join(repoPath, path));
    } catch {
      return { kind: "absent" };
    }
    if (info.isDirectory()) return { kind: "tree" };
    if (!info.isFile() || info.size > maxBytes) return { kind: "other" };
    return { kind: "file", text: readFileSync(join(repoPath, path), "utf8") };
  },
};
