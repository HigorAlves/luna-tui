// Projects (RFC 0015, B9): a project is one GitHub repository, its id the planner `project` entity's (one per repository, made the first time the machine
// lists the repository). Its settings are what its luna.yaml held, kept in the database (`ProjectSettings`) and changed here: a JSON merge patch at their
// rev, a check that saves nothing, an import of the file on request, a reset. Its secrets are write-only. No host path ever leaves through here.
import { randomUUID } from "node:crypto";

import { FACTORY_DEFAULTS, LunaConfig, type MachinePolicy, type PlannerItem, type Project, type ProjectEditInput, type ProjectSettingsView, type SettingsCheckResult, type SettingsIssue, secretNameProblem } from "@hardness/contracts";

import { parseRepo } from "../domain/github-routing.ts";
import { mergePatch } from "../domain/json-merge-patch.ts";
import { policyOf, unknownKeysOf, validateLunaConfig } from "../domain/luna-config.ts";
import { PolicyParseError } from "../domain/policy.ts";
import { boundSandbox } from "../domain/sandbox-bounds.ts";
import type { Planner } from "./planner.ts";
import { type ProjectSettings, type ProjectSettingsRow, StaleSettingsError, checkedValues, settingsKey, wireSource } from "./project-settings.ts";
import { OutsideReposError } from "./pr-desk.ts";
import { AlreadyCloningError, CloneError } from "./pulls.ts";
import { Refusal, notFound } from "./refusal.ts";

const GITHUB = "github.com/";

/** A refusal before anything was done: an Idempotency-Key may be used again. */
class RefusedFirst extends Refusal {
  readonly refused = true;
}

/** 409 `clone_refused`: the clone did not start. The message names no path. */
class CloneRefused extends RefusedFirst {
  constructor(message: string) {
    super(409, "clone_refused", message);
  }
}

/** 422 `invalid`: what is wrong with the values, every issue with its path. */
export class SettingsInvalidError extends Error {
  constructor(readonly issues: SettingsIssue[]) {
    super(`the settings do not validate: ${issues.map((issue) => `${issue.path.join(".") || "values"}: ${issue.message}`).join("; ")}`);
  }
}

export interface ProjectSecretsPort {
  /** The names stored for the project; `repoPath` is its checkout, whose owner's old files are imported the first time. */
  names(key: string, repoPath: string | null): Promise<string[]>;
  put(key: string, name: string, value: string): Promise<void>;
  remove(key: string, name: string): Promise<void>;
}

export interface ProjectsDeps {
  planner: Pick<Planner, "list" | "create" | "edit" | "current">;
  settings: ProjectSettings;
  /** The owner's sandbox policy: `effective.sandbox` is held within it. */
  machinePolicy: MachinePolicy | null;
  /** The checkouts the machine knows that have an address (the repo map, the links and clones made through the API). */
  checkouts: () => Promise<Array<{ repo: string; path: string }>>;
  /** The checkout of `github.com/owner/name`; null when the machine has none. */
  checkoutOf: (repo: string) => Promise<string | null>;
  /** The checkouts linked or cloned through the API. */
  remembered: () => Promise<string[]>;
  /** Starts a clone of `github.com/owner/name` into the repositories folder; absent, `clone: true` is refused. */
  clone?: (repo: string) => Promise<void>;
  secrets: ProjectSecretsPort;
  /** Moves the `settings/jira` entry that waits for this repository into its settings, before a person's edit of its `jira` block is laid on them. */
  absorbJira?: (key: string) => Promise<void>;
  /** Tells the stream a project changed. */
  tell: (message: { type: "project.changed"; id: string }) => void;
}

const isObject = (value: unknown): value is Record<string, unknown> => typeof value === "object" && value !== null && !Array.isArray(value);

/** What a repository's settings are when they say nothing, beside the factory's sections (`FACTORY_DEFAULTS`). */
const OTHER_DEFAULTS: Record<string, unknown> = { policy: { qa: "web", graph: "on", holdout_cases: false }, checks: [], services: {}, toolchains: {}, qa_targets: [], engines: {}, effort: {}, limits: {}, compliance: [], budget: { engines: {} }, freeze: [] };

/** `theirs` over `mine`, object by object; anything else takes the place of what was there. */
const deepOver = (mine: unknown, theirs: unknown): unknown => {
  if (!isObject(mine) || !isObject(theirs)) return theirs === undefined ? mine : theirs;
  const out: Record<string, unknown> = { ...mine };
  for (const [key, value] of Object.entries(theirs)) out[key] = deepOver(mine[key], value);
  return out;
};

/** The defaults with `values` over them, `sandbox` held within the machine's policy: what the machine runs the repository on. */
export function effectiveSettings(values: Record<string, unknown>, machinePolicy: MachinePolicy | null): Record<string, unknown> {
  let factory: Record<string, unknown> = structuredClone(FACTORY_DEFAULTS) as unknown as Record<string, unknown>;
  try {
    factory = policyOf(validateLunaConfig(values)).factory as unknown as Record<string, unknown>;
  } catch {
    // Values that do not read any more run on the defaults, as the policy store runs them.
  }
  if (machinePolicy) factory = { ...factory, sandbox: boundSandbox(factory.sandbox as never, machinePolicy).sandbox };
  const other = Object.fromEntries(Object.entries(values).filter(([key]) => !(key in factory)));
  const out = deepOver(OTHER_DEFAULTS, other) as Record<string, unknown>;
  for (const [key, section] of Object.entries(factory)) out[key] = section;
  // `evidence` is a factory section that also carries the repository's own retention.
  if (isObject(values.evidence) && values.evidence.retention_days !== undefined) out.evidence = { ...(out.evidence as object), retention_days: values.evidence.retention_days };
  return out;
}

/** Every issue of `values` as settings: the schema's, the keys it does not know, then the rules past it. */
export function settingsIssues(values: unknown): SettingsIssue[] {
  if (!isObject(values)) return [{ path: [], message: "settings must be an object" }];
  const parsed = LunaConfig.safeParse(values);
  const unknownOf = (keys: string[]) => keys.map((at) => ({ path: at.split(".").filter(Boolean), message: "not a settings key" }));
  if (!parsed.success) return [...parsed.error.issues.slice(0, 50).map((issue) => ({ path: issue.path.map(String), message: issue.message })), ...unknownOf(unknownKeysOf(values, null))];
  const unknown = unknownOf(unknownKeysOf(values, parsed.data));
  try {
    checkedValues(values);
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    const at = error instanceof PolicyParseError ? /^([\w.[\]-]+): (.*)$/s.exec(message) : null;
    return [...unknown, at ? { path: at[1]!.split("."), message: at[2]! } : { path: [], message }];
  }
  return unknown;
}

/** The secret names the settings declare (`secrets:` of a check, a service, a deploy…), each once. */
const declaredSecrets = (values: unknown, out = new Set<string>()): Set<string> => {
  if (Array.isArray(values)) for (const item of values) declaredSecrets(item, out);
  else if (isObject(values))
    for (const [key, value] of Object.entries(values)) {
      if (key === "secrets" && Array.isArray(value)) for (const name of value) if (typeof name === "string") out.add(name);
      declaredSecrets(value, out);
    }
  return out;
};

/** A prefix from a repository's name: its letters and digits, a letter first, at most 10. */
const prefixOf = (name: string): string => {
  const plain = name.toUpperCase().replace(/[^A-Z0-9]/g, "").replace(/^[0-9]+/, "");
  return (plain || "P").slice(0, 10);
};

export class Projects {
  /** One project is made at a time: two lists, or a list and an add, never make two for one repository nor refuse each other's prefix. */
  private making: Promise<unknown> = Promise.resolve();
  private serial<T>(work: () => Promise<T>): Promise<T> {
    const run = this.making.then(work, work);
    this.making = run.catch(() => undefined);
    return run;
  }

  constructor(private readonly deps: ProjectsDeps) {
    // A change of a project's settings from anywhere (this API, the setup gate, a config proposal) is told once.
    deps.settings.onChange((key) => {
      if (!key.startsWith(GITHUB)) return;
      void this.projectRows().then(
        (rows) => {
          const project = rows.find((row) => settingsKey(String(row.repo ?? "")) === key);
          if (project) deps.tell({ type: "project.changed", id: project.id });
        },
        (error: unknown) => console.warn("projects: could not say a project changed", error),
      );
    });
  }

  /** Every repository the machine knows: its checkouts with an address, the repositories with settings, and the planner's projects of one. */
  async list(): Promise<Project[]> {
    return this.serial(() => this.listNow());
  }

  private async listNow(): Promise<Project[]> {
    const checkouts = await this.deps.checkouts();
    const paths = new Map<string, string>();
    for (const { repo, path } of checkouts) if (!paths.has(repo.toLowerCase())) paths.set(repo.toLowerCase(), path);
    const repos = new Set<string>([...paths.keys()].filter((repo) => repo.startsWith(GITHUB)));
    for (const row of await this.deps.settings.list()) if (row.repo.startsWith(GITHUB)) repos.add(row.repo);
    let rows = await this.projectRows();
    for (const row of rows) if (typeof row.repo === "string") repos.add(row.repo.toLowerCase());
    for (const repo of [...repos].sort()) {
      if (rows.some((row) => typeof row.repo === "string" && row.repo.toLowerCase() === repo)) continue;
      await this.make(repo, rows);
      rows = await this.projectRows();
    }
    const remembered = new Set(await this.deps.remembered());
    const out: Project[] = [];
    for (const repo of [...repos].sort()) {
      const item = rows.find((row) => typeof row.repo === "string" && row.repo.toLowerCase() === repo)!;
      out.push(await this.view(item, paths.get(repo) ?? null, remembered));
    }
    return out;
  }

  async get(id: string): Promise<Project> {
    const { item, repo } = await this.project(id);
    return this.view(item, await this.deps.checkoutOf(repo), new Set(await this.deps.remembered()));
  }

  /** Links `owner/name`, or clones it when asked and the machine has no checkout; the same project to a second call. */
  async add(input: { repo: string; clone?: boolean | undefined }): Promise<Project> {
    const named = parseRepo(`${GITHUB}${input.repo}`);
    if (!named) throw new RefusedFirst(400, "invalid_request", "repo must be owner/name on github.com");
    const repo = `${GITHUB}${named.slug.toLowerCase()}`;
    const item = await this.serial(async () => {
      const rows = await this.projectRows();
      return rows.find((row) => typeof row.repo === "string" && row.repo.toLowerCase() === repo) ?? this.make(repo, rows);
    });
    if (input.clone && !(await this.deps.checkoutOf(repo))) {
      if (!this.deps.clone) throw new RefusedFirst(400, "invalid_request", "this machine has no folder to clone into");
      await this.deps.clone(repo).catch((error: unknown) => {
        // A clone under way is the one that was asked for. Anything the machine's folders say is not told: no path leaves through here.
        if (error instanceof AlreadyCloningError) return;
        if (error instanceof OutsideReposError) throw new CloneRefused("the clone could not start: the machine's repositories folder cannot take it");
        if (error instanceof CloneError) throw new CloneRefused("the clone could not start: the machine has no place to put it, or one is there already that is not this repository");
        throw error;
      });
    }
    this.deps.tell({ type: "project.changed", id: item.id });
    return this.get(item.id);
  }

  async edit(id: string, change: ProjectEditInput, rev: number): Promise<Project> {
    await this.project(id);
    await this.deps.planner.edit("project", id, change, rev);
    this.deps.tell({ type: "project.changed", id });
    return this.get(id);
  }

  async settingsOf(id: string): Promise<ProjectSettingsView> {
    const { key, path } = await this.where(id);
    const row = path ? (await this.deps.settings.forCheckout(path)).row : await this.deps.settings.get(key);
    return this.settingsView(key, path, row);
  }

  async patchSettings(id: string, patch: unknown, rev: number): Promise<ProjectSettingsView> {
    const { key, path } = await this.where(id);
    let row = path ? (await this.deps.settings.forCheckout(path)).row : await this.deps.settings.get(key);
    // The rev is the person's, checked before anything moves.
    if ((row?.rev ?? 0) !== rev) throw new StaleSettingsError(row);
    let at = rev;
    // An edit of the Jira block lands on what the waiting entry says, never under it: the entry moves in first.
    if (this.deps.absorbJira && isObject(patch) && "jira" in patch) {
      await this.deps.absorbJira(key);
      row = path ? (await this.deps.settings.forCheckout(path)).row : await this.deps.settings.get(key);
      at = row?.rev ?? 0;
    }
    const merged = mergePatch(row?.values ?? {}, patch);
    const issues = settingsIssues(merged);
    if (issues.length > 0) throw new SettingsInvalidError(issues);
    const written = await this.deps.settings.write(key, at, merged, "person");
    return this.settingsView(key, path, written);
  }

  async check(id: string, values: unknown): Promise<SettingsCheckResult> {
    await this.where(id);
    const issues = settingsIssues(values);
    return { ok: issues.length === 0, issues };
  }

  async importFile(id: string): Promise<ProjectSettingsView> {
    const { key, path } = await this.where(id);
    return this.settingsView(key, path, await this.deps.settings.importFile(key, path));
  }

  async reset(id: string): Promise<ProjectSettingsView> {
    const { key, path } = await this.where(id);
    if (path) await this.deps.settings.forCheckout(path);
    return this.settingsView(key, path, await this.deps.settings.save(key, {}, "person"));
  }

  async putSecret(id: string, name: string, value: string): Promise<void> {
    const problem = secretNameProblem(name);
    if (problem) throw new Refusal(400, "invalid_request", `not a secret name: ${problem}`);
    const { key } = await this.where(id);
    await this.deps.secrets.put(key, name, value);
    this.deps.tell({ type: "project.changed", id });
  }

  async removeSecret(id: string, name: string): Promise<void> {
    const problem = secretNameProblem(name);
    if (problem) throw new Refusal(400, "invalid_request", `not a secret name: ${problem}`);
    const { key } = await this.where(id);
    await this.deps.secrets.remove(key, name);
    this.deps.tell({ type: "project.changed", id });
  }

  private async projectRows(): Promise<PlannerItem[]> {
    return (await this.deps.planner.list("project")).items;
  }

  /** A planner project for `repo`, named after it, with a prefix no live project has. A project made meanwhile by another call is answered. */
  private async make(repo: string, rows: PlannerItem[]): Promise<PlannerItem> {
    const name = repo.split("/").at(-1)!;
    const taken = new Set(rows.filter((row) => row.archived !== true).map((row) => String(row.prefix)));
    const base = prefixOf(name);
    let prefix = base;
    for (let n = 2; taken.has(prefix); n++) prefix = `${base.slice(0, 10 - String(n).length)}${n}`;
    try {
      return await this.deps.planner.create("project", { name, prefix, repo }, { key: `project-of:${randomUUID()}`, sent: { repo } });
    } catch (error) {
      const there = (await this.projectRows()).find((row) => typeof row.repo === "string" && row.repo.toLowerCase() === repo);
      if (there) return there;
      throw error;
    }
  }

  private async project(id: string): Promise<{ item: PlannerItem; repo: string }> {
    const item = await this.deps.planner.current("project", id);
    if (!item || typeof item.repo !== "string" || !item.repo.toLowerCase().startsWith(GITHUB)) throw notFound(`project ${id}`);
    return { item, repo: item.repo.toLowerCase() };
  }

  private async where(id: string): Promise<{ key: string; path: string | null }> {
    const { repo } = await this.project(id);
    return { key: settingsKey(repo), path: await this.deps.checkoutOf(repo) };
  }

  private async view(item: PlannerItem, path: string | null, remembered: Set<string>): Promise<Project> {
    const repo = String(item.repo).toLowerCase();
    const row = path ? (await this.deps.settings.forCheckout(path)).row : await this.deps.settings.get(repo);
    const problems: Project["problems"] = [];
    if (!path) problems.push({ code: "no_checkout", message: "the machine has no checkout of this repository: clone it to run its tickets" });
    if (row && settingsIssues(row.values).length > 0) problems.push({ code: "settings_invalid", message: "the saved settings do not validate any more; the repository runs on the defaults until they are fixed" });
    return {
      id: item.id,
      repo,
      slug: repo.slice(GITHUB.length),
      name: String(item.name),
      prefix: typeof item.prefix === "string" ? item.prefix : null,
      hue: typeof item.hue === "number" ? item.hue : null,
      recipeId: typeof item.recipeId === "string" ? item.recipeId : null,
      rev: item.seq,
      checkout: { linked: path !== null, cloned: path !== null && remembered.has(path) },
      settings: { rev: row?.rev ?? 0, source: row ? wireSource(row.source) : "none", importedAt: row?.importedAt ?? null },
      problems,
      client: isObject(item.client) ? item.client : null,
    };
  }

  private async settingsView(key: string, path: string | null, row: ProjectSettingsRow | null): Promise<ProjectSettingsView> {
    const values = row?.values ?? {};
    const stored = new Set(await this.deps.secrets.names(key, path));
    const names = [...new Set([...declaredSecrets(values), ...stored])].sort();
    return { rev: row?.rev ?? 0, source: row ? wireSource(row.source) : "none", importedAt: row?.importedAt ?? null, values, effective: effectiveSettings(values, this.deps.machinePolicy), secrets: names.map((name) => ({ name, set: stored.has(name) })) };
  }
}
