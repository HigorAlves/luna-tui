// A project's secrets in the machine's credential store: write-only from the API, read by the stages, the owner's old files imported once.
import { chmodSync, mkdirSync, mkdtempSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import { repoSlug } from "@adapters/graph/slug.ts";
import { everyRepoSecret } from "../repo-secrets.ts";
import { projectSecretFiles, projectSecretStore } from "../project-secrets.ts";

// Values are built at runtime, never written as literals.
const value = (tag: string) => ["val", tag, "x".repeat(12)].join("_");
const dirs: string[] = [];
const temp = (name: string) => {
  const dir = mkdtempSync(join(tmpdir(), `${name}-`));
  dirs.push(dir);
  return dir;
};
afterEach(() => {
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

describe("projectSecretFiles", () => {
  it("keeps each secret mode 600 in a 700 folder of the repository, answers names only, and takes one away", async () => {
    const root = temp("creds");
    const files = projectSecretFiles(join(root, "credentials"));
    await files.put("github.com/Acme/App", "QA_PASSWORD", value("a"));
    await files.put("github.com/acme/app", "API_KEY", value("b"));
    expect(await files.names("github.com/acme/app")).toEqual(["API_KEY", "QA_PASSWORD"]);
    const folder = join(root, "credentials", "projects");
    const [only] = readdirSync(folder);
    expect(statSync(join(folder, only!)).mode & 0o777).toBe(0o700);
    expect(statSync(join(folder, only!, "API_KEY")).mode & 0o777).toBe(0o600);
    expect(await files.load("github.com/acme/app", ["QA_PASSWORD", "NOPE"])).toEqual({ values: { QA_PASSWORD: value("a") }, missing: [{ name: "NOPE", reason: "it is not set for this project (Luna: Machine → Projects → the project → Checks)" }] });
    await files.remove("github.com/acme/app", "QA_PASSWORD");
    await files.remove("github.com/acme/app", "QA_PASSWORD");
    expect(await files.names("github.com/acme/app")).toEqual(["API_KEY"]);
    await expect(files.put("github.com/acme/app", "../x", value("c"))).rejects.toThrow();
  });
});

describe("projectSecretStore", () => {
  it("imports the owner's old files of a repository once, then reads only the store", async () => {
    const home = temp("home");
    const repo = temp("repo");
    const legacy = join(home, ".config", "hardness", "secrets", repoSlug(repo));
    mkdirSync(legacy, { recursive: true, mode: 0o700 });
    writeFileSync(join(legacy, "QA_PASSWORD"), `${value("old")}\n`, { mode: 0o600 });
    writeFileSync(join(legacy, "LOOSE"), value("loose"), { mode: 0o644 });
    chmodSync(join(legacy, "LOOSE"), 0o644);
    const files = projectSecretFiles(join(temp("creds"), "credentials"));
    const store = projectSecretStore({ files, keyOf: async () => "github.com/acme/app", home });
    expect(await store.load(repo, ["QA_PASSWORD"])).toEqual({ values: { QA_PASSWORD: value("old") }, missing: [] });
    // A file readable by others was refused before, and is not imported.
    expect(await files.names("github.com/acme/app")).toEqual(["QA_PASSWORD"]);
    // The old folder is not read again: a new file there is not a secret of the project.
    writeFileSync(join(legacy, "LATER"), value("later"), { mode: 0o600 });
    expect((await store.load(repo, ["LATER"])).missing).toHaveLength(1);
    expect(await everyRepoSecret(store, repo)).toEqual({ QA_PASSWORD: value("old") });
    expect(store.folder(repo)).not.toContain(home);
  });
});
