// A repository's settings (RFC 0015, B9): what its luna.yaml held, kept in the machine's database by the repository's address and set from Luna.
// This module is the port, an in-memory store and the service that imports a repository's file once; `PolicyStore` (policy.ts) reads the policy through it.
import { realpath } from "node:fs/promises";
import { join, resolve } from "node:path";

import { parse as parseYaml } from "yaml";

import type { BlobAt, GitPort } from "@application/shared/ports/git.ts";

import { CONFIG_FILE, policyOf, validateLunaConfig } from "@hardness/domain/projects";
import { PolicyParseError, settingsOfPolicyFile } from "@hardness/domain/projects";

export const SETTINGS_SOURCES = ["imported", "setup", "person", "pipeline_md"] as const;
/** Where a row's values came from: the repository's luna.yaml, read once (`imported`), the setup gate (`setup`), a person through the API, or the deprecated PIPELINE.md
 *  (`pipeline_md`: the values fill the policy, but the repository still has no config of its own, so it goes through setup, as it did). */
export type SettingsSource = (typeof SETTINGS_SOURCES)[number];

/** A row's source as the wire names it: a PIPELINE.md import is `imported` there. */
export const wireSource = (source: SettingsSource): "imported" | "setup" | "person" => (source === "pipeline_md" ? "imported" : source);

export interface ProjectSettingsRow {
  /** The repository's address, lowercased: `github.com/owner/name`. A checkout with no GitHub origin is kept as `local:<real path>`, never on the wire. */
  repo: string;
  /** In LunaConfig's shape (snake_case, as luna.yaml), validated when written. */
  values: Record<string, unknown>;
  rev: number;
  source: SettingsSource;
  importedAt: string | null;
}

export type ProjectSettingsWrite = Pick<ProjectSettingsRow, "values" | "source" | "importedAt">;

export interface ProjectSettingsStore {
  get(repo: string): Promise<ProjectSettingsRow | null>;
  list(): Promise<ProjectSettingsRow[]>;
  /** Makes the row at rev 1 unless the repository has one; answers the row there now, and whether this call made it. */
  create(repo: string, next: ProjectSettingsWrite): Promise<{ row: ProjectSettingsRow; made: boolean }>;
  /** Taken only while the row is at `rev`, and answered at the next one; null when it moved or is not there. */
  write(repo: string, rev: number, next: ProjectSettingsWrite): Promise<ProjectSettingsRow | null>;
}

/** The key a repository is kept under: its address lowercased; a `local:` path as it is. */
export const settingsKey = (repo: string): string => (repo.startsWith("local:") ? repo : repo.toLowerCase());

/** A store in memory: the default of a `PolicyStore` built without a database (tests, tools). */
export function memoryProjectSettings(): ProjectSettingsStore {
  const rows = new Map<string, ProjectSettingsRow>();
  const copy = (row: ProjectSettingsRow): ProjectSettingsRow => structuredClone(row);
  return {
    get: async (repo) => {
      const row = rows.get(settingsKey(repo));
      return row ? copy(row) : null;
    },
    list: async () => [...rows.values()].sort((a, b) => a.repo.localeCompare(b.repo)).map(copy),
    create: async (repo, next) => {
      const key = settingsKey(repo);
      const there = rows.get(key);
      if (there) return { row: copy(there), made: false };
      const row: ProjectSettingsRow = { repo: key, rev: 1, ...structuredClone(next) };
      rows.set(key, row);
      return { row: copy(row), made: true };
    },
    write: async (repo, rev, next) => {
      const key = settingsKey(repo);
      const there = rows.get(key);
      if (!there || there.rev !== rev) return null;
      const row: ProjectSettingsRow = { repo: key, rev: rev + 1, ...structuredClone(next) };
      rows.set(key, row);
      return copy(row);
    },
  };
}

/** A write named a rev the row is no longer at: `current` is the row as it is now (null when there is none). */
export class StaleSettingsError extends Error {
  constructor(readonly current: ProjectSettingsRow | null) {
    super(`the repository's settings changed since you read them; they are at rev ${current?.rev ?? 0} now`);
  }
}

/** `POST /projects/{id}/settings/import` on a repository whose checkout has no luna.yaml, or no checkout. */
export class NoConfigFileError extends Error {
  constructor(readonly repo: string) {
    super(`${repo} has no ${CONFIG_FILE} to import`);
  }
}

export interface ProjectSettingsOptions {
  /** Where the rows are kept; in memory when absent. */
  store?: ProjectSettingsStore;
  /** A checkout's address (`github.com/owner/name`); null when git says it has none (the checkout is kept under its real path); throws when git could not say. */
  addressOf?: (repoPath: string) => Promise<string | null>;
  /** The machine's own checkout of an address: the only folder a first import reads, so a card's work folder is never imported. */
  checkoutOf?: (repo: string) => Promise<string | null>;
  /** The git reads a luna.yaml is imported with: always at the default branch's commit (`origin/HEAD`, else main, else master) of the checkout,
   *  never its working tree, so a `git checkout` of an unmerged branch imports nothing. Without it, nothing is imported. */
  git?: Pick<GitPort, "defaultBranchCommit" | "blobAt">;
  /** Whether a path is under the machine's work folders (card workspaces): never imported from, whatever asks. */
  workFolder?: (path: string) => boolean;
  warn?: (message: string) => void;
  now?: () => Date;
}

type Listener = (key: string, row: ProjectSettingsRow) => void;

/**
 * Every repository's settings, by address. The first time a repository is seen (no row, and not looked at since the machine started) its
 * checkout's luna.yaml is imported once (`source: imported`); a repository with no file runs on the defaults until settings are written for
 * it. After that the file is never read again: a change comes through `write`, `save` or `importFile` (a person asked), each of which tells
 * the listeners (the policy cache, `project.changed`).
 */
export class ProjectSettings {
  private readonly store: ProjectSettingsStore;
  private readonly addressOf: (repoPath: string) => Promise<string | null>;
  private readonly checkoutOf: (repo: string) => Promise<string | null>;
  private readonly git: Pick<GitPort, "defaultBranchCommit" | "blobAt">;
  private readonly workFolder: (path: string) => boolean;
  private readonly warn: (message: string) => void;
  private readonly now: () => Date;
  /** Told when a repository's luna.yaml was imported at first sight, before that first read is answered. */
  private imported: ((key: string) => Promise<void>) | null = null;
  /** The address each checkout had when git last said it: git failing for a moment never moves a checkout to a `local:` key. */
  private readonly lastAddress = new Map<string, string>();
  /** A repository found to have no config, or a bad one, a moment ago: the folder looked in and the default branch's commit then. Looked at again when they change, or after a few seconds. */
  private readonly looked = new Map<string, { at: number; checkout: string; stamp: string }>();
  /** The version of a config file that did not load, per repository, so a warning is said once per version and the file is not read again until it changes. */
  private readonly badVersion = new Map<string, string>();
  /** Each repository looked at since the machine started, and its row then (null: none). Kept up to date by this service's own writes. */
  private readonly rows = new Map<string, Promise<ProjectSettingsRow | null>>();
  private readonly listeners = new Set<Listener>();
  /** Each repository whose luna.yaml did not load when it was first seen, and why: it counts as having settings (as the file did), on the defaults. */
  private readonly unreadable = new Map<string, string>();
  /** Each repository whose only config file is a PIPELINE.md that did not load (one that did is a `pipeline_md` row). */
  private readonly legacyBad = new Set<string>();

  constructor(options: ProjectSettingsOptions = {}) {
    this.store = options.store ?? memoryProjectSettings();
    this.addressOf = options.addressOf ?? (async () => null);
    this.checkoutOf = options.checkoutOf ?? (async () => null);
    this.git = options.git ?? { defaultBranchCommit: async () => null, blobAt: async () => ({ kind: "absent" }) };
    this.workFolder = options.workFolder ?? (() => false);
    this.warn = options.warn ?? ((message) => console.warn(message));
    this.now = options.now ?? (() => new Date());
  }

  /** The key of a checkout: its address, else `local:` and its real path. */
  async keyOf(repoPath: string): Promise<string> {
    let address: string | null;
    try {
      address = await this.addressOf(repoPath);
      // git said it: an origin that is gone or is not on GitHub any more is the answer, and the old address is forgotten.
      if (address) this.lastAddress.set(repoPath, address);
      else this.lastAddress.delete(repoPath);
    } catch {
      // git could not say: the last address it did say stands.
      address = this.lastAddress.get(repoPath) ?? null;
    }
    if (address) return settingsKey(address);
    return `local:${await realpath(repoPath).catch(() => resolve(repoPath))}`;
  }

  /** A checkout's row, imported from its luna.yaml the first time the repository is seen. */
  async forCheckout(repoPath: string): Promise<{ key: string; row: ProjectSettingsRow | null }> {
    const key = await this.keyOf(repoPath);
    let row = this.rows.get(key);
    if (!row) {
      row = this.firstSight(key, repoPath);
      this.rows.set(key, row);
      // Only a row is kept: a repository with no config file is looked at again, so a luna.yaml that appears later is seen.
      void row.then((found) => found === null && this.rows.get(key) === row && this.rows.delete(key), () => this.rows.delete(key));
    }
    return { key, row: await row };
  }

  /** Said once by the wiring: what to do with a repository whose luna.yaml was just imported (the Jira mapping that waited for it moves in). */
  onImported(listener: (key: string) => Promise<void>): void {
    this.imported = listener;
  }

  /** Whether the repository has a config of its own, as it had a luna.yaml: settings from a luna.yaml, the setup gate or a person, or a luna.yaml that did not
   *  load. A PIPELINE.md alone is not one. */
  async hasSettings(repoPath: string): Promise<boolean> {
    const { key, row } = await this.forCheckout(repoPath);
    return (row !== null && row.source !== "pipeline_md") || this.unreadable.has(key);
  }

  /** Whether the repository's only policy file is a PIPELINE.md (a new config would override it, so a proposal over it is refused). */
  async legacyOnly(repoPath: string): Promise<boolean> {
    const { key, row } = await this.forCheckout(repoPath);
    return row?.source === "pipeline_md" || this.legacyBad.has(key);
  }

  /** Why the repository's luna.yaml was not imported when it was first seen; null when it was, or there was none. */
  async importProblem(repoPath: string): Promise<string | null> {
    const { key } = await this.forCheckout(repoPath);
    return this.unreadable.get(key) ?? null;
  }

  /** The row under `key` as it is now; no file is read. */
  get(key: string): Promise<ProjectSettingsRow | null> {
    return this.store.get(settingsKey(key));
  }

  list(): Promise<ProjectSettingsRow[]> {
    return this.store.list();
  }

  /** Writes `values` (validated) at `rev`; rev 0 makes the row. Throws `StaleSettingsError` when the row moved, `PolicyParseError` for a bad value. */
  async write(key: string, rev: number, values: unknown, source: SettingsSource = "person"): Promise<ProjectSettingsRow> {
    const valid = checkedValues(values);
    const k = settingsKey(key);
    const before = await this.store.get(k);
    if ((before?.rev ?? 0) !== rev) throw new StaleSettingsError(before);
    const next = { values: valid, source, importedAt: before?.importedAt ?? null };
    const written = before ? await this.store.write(k, rev, next) : await this.store.create(k, next).then(({ row, made }) => (made ? row : null));
    if (!written) throw new StaleSettingsError(await this.store.get(k));
    return this.changed(k, written);
  }

  /** Makes or replaces the row with `values`, whatever its rev (the setup gate's approval, an import a person asked for). */
  async save(key: string, values: unknown, source: SettingsSource, importedAt: string | null = null): Promise<ProjectSettingsRow> {
    const valid = checkedValues(values);
    const k = settingsKey(key);
    for (let tries = 0; tries < 5; tries++) {
      const before = await this.store.get(k);
      const next = { values: valid, source, importedAt: importedAt ?? before?.importedAt ?? null };
      const written = before ? await this.store.write(k, before.rev, next) : await this.store.create(k, next).then(({ row, made }) => (made ? row : null));
      if (written) return this.changed(k, written);
    }
    throw new StaleSettingsError(await this.store.get(k));
  }

  /** Reads the repository's luna.yaml again at its default branch, on a person's request, and saves it (`source: imported`). */
  async importFile(key: string, repoPath: string | null): Promise<ProjectSettingsRow> {
    const commit = repoPath ? await this.git.defaultBranchCommit(repoPath).catch(() => null) : null;
    const read = repoPath && commit ? configOf(await this.git.blobAt(repoPath, commit.commit, CONFIG_FILE, CONFIG_CAP)) : null;
    if (!read) throw new NoConfigFileError(key);
    if ("problem" in read) throw new PolicyParseError(read.problem);
    return this.save(key, valuesOfText(read.text), "imported", this.now().toISOString());
  }

  onChange(listener: Listener): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  private changed(key: string, row: ProjectSettingsRow): ProjectSettingsRow {
    this.rows.set(key, Promise.resolve(row));
    this.unreadable.delete(key);
    this.legacyBad.delete(key);
    for (const listener of this.listeners) {
      try {
        listener(key, row);
      } catch (error) {
        console.error(`project settings: a listener of ${key} failed`, error);
      }
    }
    return row;
  }

  private async firstSight(key: string, repoPath: string): Promise<ProjectSettingsRow | null> {
    const there = await this.store.get(key);
    if (there) return there;
    // Nothing changed in the folder looked in a moment ago: no checkout is resolved and no file read again, at every stage and poll.
    const memo = this.looked.get(key);
    if (memo && this.now().getTime() - memo.at < LOOKED_MS && (await this.stampOf(memo.checkout)) === memo.stamp) return null;
    // The machine's own checkout of the address, never the folder that asked (a card's work folder carries a file its agent may have written).
    let checkout = repoPath;
    if (!key.startsWith("local:")) {
      const own = await this.checkoutOf(key).catch(() => null);
      if (own) checkout = own;
      else if (this.workFolder(repoPath)) return null;
    }
    const remember = async (): Promise<null> => {
      this.looked.set(key, { at: this.now().getTime(), checkout, stamp: await this.stampOf(checkout) });
      return null;
    };
    // Both files are read at the default branch's commit, never from the working tree: a branch that is not merged is not the repository's.
    const def = await this.git.defaultBranchCommit(checkout).catch(() => null);
    if (!def) return remember();
    const version = def.commit;
    // luna.yaml, else the deprecated PIPELINE.md, as the machine read them before.
    let file = join(checkout, CONFIG_FILE);
    let legacy = false;
    let read: { text: string } | { problem: string } | null;
    try {
      read = configOf(await this.git.blobAt(checkout, def.commit, CONFIG_FILE, CONFIG_CAP));
      if (read === null) {
        legacy = true;
        file = join(checkout, LEGACY_POLICY_FILE);
        read = configOf(await this.git.blobAt(checkout, def.commit, LEGACY_POLICY_FILE, CONFIG_CAP));
      }
    } catch {
      return null;
    }
    if (read === null) {
      this.badVersion.delete(key);
      return remember();
    }
    // A version that did not load is not read again until it changes.
    if (this.badVersion.get(key) === `${file}\n${version}`) return remember();
    let values: Record<string, unknown> | null = null;
    let why: string | null = "problem" in read ? read.problem : null;
    if ("text" in read) {
      try {
        values = legacy ? checkedValues(settingsOfPolicyFile(read.text)) : valuesOfText(read.text, (message) => this.warn(`${file}: ${message}`));
      } catch (error) {
        why = error instanceof Error ? error.message : String(error);
      }
    }
    if (values === null) {
      if (legacy) this.legacyBad.add(key);
      else this.unreadable.set(key, why ?? "the file cannot be read");
      this.badVersion.set(key, `${file}\n${version}`);
      this.warn(`${file}: ${why}; not imported, the repository runs on the defaults until its settings are set in Luna or the file is fixed`);
      return remember();
    }
    this.badVersion.delete(key);
    this.unreadable.delete(key);
    this.legacyBad.delete(key);
    this.looked.delete(key);
    if (legacy) this.warn(`${file}: PIPELINE.md is deprecated; its keys are imported once into this repository's settings, which are set in Luna from now on`);
    const { row, made } = await this.store.create(key, { values, source: legacy ? "pipeline_md" : "imported", importedAt: this.now().toISOString() });
    if (made) console.log(`project settings: imported ${file} for ${key}; the file is not read again`);
    if (made && !legacy && this.imported) await this.imported(key).catch((error: unknown) => console.warn(`project settings: what waited for ${key}'s import did not move`, error));
    return (await this.store.get(key)) ?? row;
  }

  /** What a folder looked in is known by: the default branch's commit (a different one is read again). */
  private async stampOf(checkout: string): Promise<string> {
    return (await this.git.defaultBranchCommit(checkout).catch(() => null))?.commit ?? "none";
  }
}

/** How long a repository found to have no config, or a bad one, is not looked at again while its files stay as they were. */
const LOOKED_MS = 5_000;

/** The most a config file may hold, as a proof always read it. */
const CONFIG_CAP = 256 * 1024;

/** A config file read at a commit as text, or the problem with one that is there and cannot be read (a link, too big, a folder); null when it is absent. */
function configOf(blob: BlobAt): { text: string } | { problem: string } | null {
  if (blob.kind === "absent") return null;
  if (blob.kind === "file") return { text: blob.text };
  return { problem: "the file is too big (over 256 KB) or not a regular file the machine can read" };
}

/** The deprecated per-repo file: imported once when a repository has no luna.yaml. */
const LEGACY_POLICY_FILE = "PIPELINE.md";

/** A luna.yaml's text as settings values: validated, in LunaConfig's shape; an empty file is `{}`. Throws `PolicyParseError`. */
export function valuesOfText(text: string, warn?: (message: string) => void): Record<string, unknown> {
  let raw: unknown;
  try {
    raw = parseYaml(text);
  } catch (error) {
    throw new PolicyParseError(`not valid YAML: ${error instanceof Error ? error.message : String(error)}`);
  }
  if (raw === null || raw === undefined) return {};
  if (typeof raw !== "object" || Array.isArray(raw)) throw new PolicyParseError("the file must be a YAML mapping");
  return checkedValues(raw, warn);
}

/** Values as they are kept: LunaConfig's schema, then the rules past it (engines, durations, jira patterns) as the policy reads them. Throws `PolicyParseError` naming the path. */
export function checkedValues(raw: unknown, warn?: (message: string) => void): Record<string, unknown> {
  if (raw === null || typeof raw !== "object" || Array.isArray(raw)) throw new PolicyParseError("settings must be an object");
  const config = validateLunaConfig(raw, warn);
  policyOf(config, warn);
  return config as Record<string, unknown>;
}
