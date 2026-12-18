import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { afterEach, describe, expect, it } from "vitest";

import type { BlobAt } from "@application/shared/ports/git.ts";
import { NoConfigFileError, ProjectSettings, memoryProjectSettings } from "../project-settings.ts";

const dirs: string[] = [];
afterEach(() => {
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});
/** A checkout whose working tree holds `onDisk` (the branch a person checked out). */
const checkout = (onDisk: string | null) => {
  const dir = mkdtempSync(join(tmpdir(), "settings-default-"));
  dirs.push(dir);
  if (onDisk !== null) writeFileSync(join(dir, "luna.yaml"), onDisk);
  return dir;
};
/** A git whose default branch holds `files` at one commit; the log says which commit and path were read. */
const gitWith = (files: Record<string, string>, commit: string | null = "c1") => {
  const reads: string[] = [];
  return {
    reads,
    git: {
      defaultBranchCommit: async () => (commit ? { ref: "refs/remotes/origin/main", commit } : null),
      blobAt: async (_repo: string, at: string, path: string): Promise<BlobAt> => {
        reads.push(`${at}:${path}`);
        return path in files ? { kind: "file", text: files[path]! } : { kind: "absent" };
      },
    },
  };
};
const make = (git: ReturnType<typeof gitWith>["git"]) => new ProjectSettings({ store: memoryProjectSettings(), git, warn: () => {} });

describe("a luna.yaml is imported from the default branch", () => {
  it("reads the default branch, not the working tree", async () => {
    const dir = checkout("policy: { qa: none }\n");
    const { git, reads } = gitWith({ "luna.yaml": "policy: { max_concurrent: 3 }\n" });
    const { row } = await make(git).forCheckout(dir);
    expect(row).toMatchObject({ source: "imported", values: { policy: { max_concurrent: 3 } } });
    expect(reads).toEqual(["c1:luna.yaml"]);
  });

  it("imports nothing from a file that only the checked-out branch has", async () => {
    const dir = checkout("policy: { qa: none }\n");
    expect((await make(gitWith({}).git).forCheckout(dir)).row).toBeNull();
    expect((await make(gitWith({ "luna.yaml": "policy: { max_concurrent: 3 }\n" }, null).git).forCheckout(dir)).row).toBeNull();
  });

  it("reads PIPELINE.md at the default branch when it has no luna.yaml", async () => {
    const { git } = gitWith({ "PIPELINE.md": "---\nmax_concurrent: 2\n---\n" });
    const { row } = await make(git).forCheckout(checkout(null));
    expect(row).toMatchObject({ source: "pipeline_md" });
  });

  it("imports nothing when no git reads are given", async () => {
    const dir = checkout("policy: { qa: none }\n");
    const settings = new ProjectSettings({ store: memoryProjectSettings(), warn: () => {} });
    expect((await settings.forCheckout(dir)).row).toBeNull();
  });

  it("imports the file again on request from the default branch, and keeps its error when that branch has none", async () => {
    const dir = checkout("policy: { qa: none }\n");
    const settings = make(gitWith({ "luna.yaml": "policy: { max_concurrent: 3 }\n" }).git);
    expect(await settings.importFile("github.com/acme/app", dir)).toMatchObject({ source: "imported", values: { policy: { max_concurrent: 3 } } });
    await expect(make(gitWith({}).git).importFile("github.com/acme/app", dir)).rejects.toBeInstanceOf(NoConfigFileError);
    await expect(make(gitWith({ "luna.yaml": "policy: { max_concurrent: 3 }\n" }, null).git).importFile("github.com/acme/app", dir)).rejects.toBeInstanceOf(NoConfigFileError);
  });
});
