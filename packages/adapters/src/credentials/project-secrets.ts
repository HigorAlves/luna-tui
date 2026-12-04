// A project's secrets (RFC 0015, B9) in the machine's credential store: one file per secret, mode 0600, in a 0700 folder per repository under
// `<credentialsDir>/projects/`, written to a temporary file and renamed over. They come in through `PUT /projects/{id}/secrets/{NAME}` and are never
// answered, logged or put in an event. The owner's old files (`~/.config/hardness/secrets/<repoSlug>/<NAME>`) are imported once per repository, the
// first time its secrets are read, and the old folder is not read again.
import { createHash, randomBytes } from "node:crypto";
import { chmod, mkdir, open, readFile, readdir, rename, rm, writeFile } from "node:fs/promises";
import { join } from "node:path";

import { secretNameProblem } from "@hardness/contracts";

import type { MissingSecret, SecretStore } from "@hardness/application/projects";
import { repoSecrets } from "./repo-secrets.ts";

const MARKER = ".imported";
const NOT_SET = "it is not set for this project (Luna: Machine → Projects → the project → Checks)";

export interface ProjectSecretFiles {
  names(repo: string): Promise<string[]>;
  put(repo: string, name: string, value: string): Promise<void>;
  remove(repo: string, name: string): Promise<void>;
  load(repo: string, names: readonly string[]): Promise<{ values: Record<string, string>; missing: MissingSecret[] }>;
  /** Whether the owner's old files were imported for the repository; `markImported` says they were. */
  imported(repo: string): Promise<boolean>;
  markImported(repo: string): Promise<void>;
}

/** A folder name for a repository's key: its address with `/` as `__`, or a hash for anything else. */
const folderOf = (repo: string): string => {
  const key = repo.toLowerCase();
  return /^[a-z0-9.-]+\/[\w.-]+\/[\w.-]+$/.test(key) && !key.split("/").some((part) => part === "." || part === "..") ? key.replaceAll("/", "__") : `key-${createHash("sha256").update(repo).digest("hex").slice(0, 24)}`;
};

const checkedName = (name: string): string => {
  const problem = secretNameProblem(name);
  if (problem) throw new Error(`not a secret name: ${problem}`);
  return name;
};

export function projectSecretFiles(credentialsDir: string): ProjectSecretFiles {
  // Joined at each use: the OpenAPI document builds the areas over a machine whose config is never read.
  const root = () => join(credentialsDir, "projects");
  const dirOf = (repo: string) => join(root(), folderOf(repo));
  const ready = async (repo: string): Promise<string> => {
    await mkdir(root(), { recursive: true, mode: 0o700 });
    const dir = dirOf(repo);
    await mkdir(dir, { recursive: true, mode: 0o700 });
    await chmod(dir, 0o700);
    return dir;
  };
  const writeAtomic = async (target: string, text: string): Promise<void> => {
    const tmp = `${target}.${randomBytes(6).toString("hex")}.tmp`;
    try {
      const handle = await open(tmp, "wx", 0o600);
      try {
        await handle.writeFile(text);
        await handle.sync();
      } finally {
        await handle.close();
      }
      await chmod(tmp, 0o600);
      await rename(tmp, target);
    } catch (error) {
      await rm(tmp, { force: true });
      throw error;
    }
  };
  const names = async (repo: string): Promise<string[]> => (await readdir(dirOf(repo)).catch(() => [] as string[])).filter((name) => secretNameProblem(name) === null).sort();
  return {
    names,
    put: async (repo, name, value) => writeAtomic(join(await ready(repo), checkedName(name)), value),
    remove: async (repo, name) => rm(join(dirOf(repo), checkedName(name)), { force: true }),
    load: async (repo, wanted) => {
      const values: Record<string, string> = {};
      const missing: MissingSecret[] = [];
      for (const name of wanted) {
        const problem = secretNameProblem(name);
        if (problem) {
          missing.push({ name, reason: problem });
          continue;
        }
        const text = await readFile(join(dirOf(repo), name), "utf8").catch(() => null);
        if (text === null) missing.push({ name, reason: NOT_SET });
        else values[name] = text;
      }
      return { values, missing };
    },
    imported: async (repo) => (await readFile(join(dirOf(repo), MARKER), "utf8").catch(() => null)) !== null,
    markImported: async (repo) => writeFile(join(await ready(repo), MARKER), new Date().toISOString(), { mode: 0o600 }),
  };
}

export interface ProjectSecretStoreDeps {
  files: ProjectSecretFiles;
  /** The project key of a checkout (its address). */
  keyOf: (repoPath: string) => Promise<string>;
  /** Where the owner's old files are (`~/.config/hardness/secrets/<repoSlug>`). */
  home: string;
}

/** The machine's store of project secrets over its credentials folder, the projects keyed as the policy store keys them. */
export const machineProjectSecrets = (credentialsDir: string, keyOf: (repoPath: string) => Promise<string>, home: string) => projectSecretStore({ files: projectSecretFiles(credentialsDir), keyOf, home });

/** The port the stages read a repository's secrets through, over the store; the owner's old files of the checkout are imported the first time. */
export function projectSecretStore(deps: ProjectSecretStoreDeps): SecretStore & { names(repoPath: string): Promise<string[]> } {
  const legacy = repoSecrets({ home: deps.home });
  const importing = new Map<string, Promise<void>>();
  const importOnce = (key: string, repoPath: string): Promise<void> => {
    let running = importing.get(key);
    if (!running) {
      running = (async () => {
        if (await deps.files.imported(key)) return;
        const found = (await readdir(legacy.folder(repoPath)).catch(() => [] as string[])).filter((name) => secretNameProblem(name) === null);
        // The old loader's own rules: a file that is a link, readable by others or too short is not taken.
        const { values } = await legacy.load(repoPath, found);
        const have = new Set(await deps.files.names(key));
        for (const [name, value] of Object.entries(values)) if (!have.has(name)) await deps.files.put(key, name, value);
        await deps.files.markImported(key);
        if (Object.keys(values).length > 0) console.log(`project secrets: imported ${Object.keys(values).length} secret file(s) of ${key} into the machine's store; the old folder is not read again`);
      })();
      importing.set(key, running);
      running.catch(() => importing.delete(key));
    }
    return running;
  };
  const ready = async (repoPath: string): Promise<string> => {
    const key = await deps.keyOf(repoPath);
    await importOnce(key, repoPath);
    return key;
  };
  return {
    folder: () => "the project's secrets in Luna (Machine → Projects → the project → Checks)",
    load: async (repoPath, names) => deps.files.load(await ready(repoPath), names),
    names: async (repoPath) => deps.files.names(await ready(repoPath)),
  };
}
