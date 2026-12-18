// Projects (RFC 0015, B9): every repository the machine knows, one planner project each, and their settings through the API.
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { MachinePolicySchema } from "@hardness/contracts";
import { afterEach, describe, expect, it } from "vitest";

import { FakePlannerStore } from "@hardness/testing/planner-fakes";
import { Planner } from "@application/tickets/planner.ts";
import { ProjectSettings, memoryProjectSettings } from "../project-settings.ts";
import { ProjectDirectory } from "../project-directory.ts";
import { Projects, SettingsInvalidError } from "../projects.ts";
import { StaleSettingsError, NoConfigFileError } from "../project-settings.ts";
import { OutsideReposError } from "@application/github/pr-desk.ts";
import { AlreadyCloningError, CloneError } from "@application/github/pulls.ts";
import { diskGit } from "@hardness/testing/disk-git";

const dirs: string[] = [];
afterEach(() => {
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});
const checkout = (yaml: string | null) => {
  const dir = mkdtempSync(join(tmpdir(), "projects-"));
  dirs.push(dir);
  if (yaml !== null) writeFileSync(join(dir, "luna.yaml"), yaml);
  return dir;
};

function world(paths: Record<string, string> = {}, over: { machinePolicy?: ReturnType<typeof MachinePolicySchema.parse>; remembered?: string[]; found?: Record<string, string>; clone?: (repo: string) => Promise<void>; noClone?: boolean } = {}) {
  const store = new FakePlannerStore();
  const planner = new Planner(store);
  const addressOf = Object.fromEntries(Object.entries(paths).map(([repo, path]) => [path, repo]));
  const rows = memoryProjectSettings();
  const settings = new ProjectSettings({ git: diskGit, store: rows, addressOf: async (path) => addressOf[path] ?? null, checkoutOf: async (repo) => paths[repo] ?? null, warn: () => {} });
  const secretValues = new Map<string, Map<string, string>>();
  const sent: unknown[] = [];
  const cloned: string[] = [];
  const projects = new Projects({
    planner,
    directory: new ProjectDirectory(planner),
    settings,
    machinePolicy: over.machinePolicy ?? null,
    checkouts: async () => Object.entries(paths).map(([repo, path]) => ({ repo, path })),
    checkoutOf: async (repo) => paths[repo.toLowerCase()] ?? over.found?.[repo.toLowerCase()] ?? null,
    remembered: async () => over.remembered ?? [],
    ...(over.noClone ? {} : { clone: over.clone ?? (async (repo: string) => void cloned.push(repo)) }),
    secrets: {
      names: async (key) => [...(secretValues.get(key)?.keys() ?? [])].sort(),
      put: async (key, name, value) => void (secretValues.get(key) ?? secretValues.set(key, new Map()).get(key)!).set(name, value),
      remove: async (key, name) => void secretValues.get(key)?.delete(name),
    },
    tell: (message) => void sent.push(message),
  });
  return { projects, planner, store, rows, settings, sent, cloned, secretValues };
}

describe("Projects", () => {
  it("lists every repository the machine knows with one planner project each, made once, and its settings imported from its luna.yaml", async () => {
    const app = checkout("policy: { qa: none }\n");
    const w = world({ "github.com/acme/luna": app, "github.com/acme/ops": checkout(null) }, { remembered: [app] });
    const first = await w.projects.list();
    expect(first.map((p) => p.repo)).toEqual(["github.com/acme/luna", "github.com/acme/ops"]);
    expect(first[0]).toMatchObject({ slug: "acme/luna", name: "luna", prefix: "LUNA", hue: 0, recipeId: null, checkout: { linked: true, cloned: true }, settings: { rev: 1, source: "imported", importedAt: expect.any(String) }, problems: [], client: null });
    expect(first[1]).toMatchObject({ prefix: "OPS", checkout: { linked: true, cloned: false }, settings: { rev: 0, source: "none", importedAt: null } });
    const again = await w.projects.list();
    expect(again.map((p) => p.id)).toEqual(first.map((p) => p.id));
    expect((await w.store.list("project")).rows).toHaveLength(2);
  });

  it("links a project to a checkout the scan finds, though no link or map entry names it", async () => {
    const found = checkout(null);
    const w = world({}, { found: { "github.com/acme/scanned": found } });
    await w.projects.add({ repo: "acme/scanned" });
    const [project] = await w.projects.list();
    expect(project).toMatchObject({ repo: "github.com/acme/scanned", checkout: { linked: true, cloned: false }, problems: [] });
  });

  it("takes the planner project already named for a repository, and gives a new one a prefix nobody has", async () => {
    const w = world({ "github.com/acme/ops": checkout(null), "github.com/other/ops": checkout(null) });
    const made = await w.planner.create("project", { name: "Operations", prefix: "OPS", repo: "github.com/Acme/Ops", hue: 7 }, { key: "k", sent: {} });
    const listed = await w.projects.list();
    expect(listed.find((p) => p.repo === "github.com/acme/ops")).toMatchObject({ id: made.id, name: "Operations", hue: 7 });
    expect(listed.find((p) => p.repo === "github.com/other/ops")?.prefix).toBe("OPS2");
  });

  it("adds a repository by its name, cloning it when asked, and says the same project to a second call", async () => {
    const w = world();
    const made = await w.projects.add({ repo: "acme/new", clone: true });
    expect(made).toMatchObject({ repo: "github.com/acme/new", checkout: { linked: false, cloned: false }, problems: [{ code: "no_checkout" }] });
    expect(w.cloned).toEqual(["github.com/acme/new"]);
    expect((await w.projects.add({ repo: "Acme/New" })).id).toBe(made.id);
    expect(w.sent).toContainEqual({ type: "project.changed", id: made.id });
  });

  it("answers a clone that cannot start with a fixed message and no path, and a clone already under way as the project", async () => {
    const refused = world({}, { clone: async () => { throw new CloneError('the parent of "/Users/me/secret/dir" does not exist'); } });
    const error = await refused.projects.add({ repo: "acme/new", clone: true }).catch((e: unknown) => e);
    expect(error).toMatchObject({ status: 409, code: "clone_refused", refused: true });
    expect((error as Error).message).not.toMatch(/\/Users|secret/);
    const outside = world({}, { clone: async () => { throw new OutsideReposError("/Users/me/x", "/Users/me/repos"); } });
    expect(((await outside.projects.add({ repo: "acme/new", clone: true }).catch((e: unknown) => e)) as Error).message).not.toMatch(/\/Users/);
    const under = world({}, { clone: async () => { throw new AlreadyCloningError("/Users/me/repos/new"); } });
    expect(await under.projects.add({ repo: "acme/new", clone: true })).toMatchObject({ repo: "github.com/acme/new" });
    const other = world({}, { clone: async () => { throw new Error("boom with /Users/me/path"); } });
    await expect(other.projects.add({ repo: "acme/new", clone: true })).rejects.toThrow(/boom/);
  });

  it("refuses with a key that may be used again: a bad name, and a clone with no folder to clone into", async () => {
    const w = world();
    const bad = await w.projects.add({ repo: "acme/.." }).catch((e: unknown) => e);
    expect(bad).toMatchObject({ status: 400, refused: true });
    const noFolder = world({}, { noClone: true }).projects;
    expect(await noFolder.add({ repo: "acme/x", clone: true }).catch((e: unknown) => e)).toMatchObject({ status: 400, refused: true });
  });

  it("checks the repository's name before it makes a project", async () => {
    const w = world();
    for (const repo of ["acme/..", "../app", "a/b/c", "acme/app name", ""]) await expect(w.projects.add({ repo }), repo).rejects.toMatchObject({ status: 400 });
    expect((await w.store.list("project")).rows).toEqual([]);
  });

  it("makes one project per repository when the list is asked for twice at once, and when add races the list", async () => {
    const w = world({ "github.com/acme/a": checkout(null), "github.com/acme/b": checkout(null) });
    const [x, y, z] = await Promise.all([w.projects.list(), w.projects.list(), w.projects.add({ repo: "acme/a" })]);
    expect(x.map((p) => p.id)).toEqual(y.map((p) => p.id));
    expect(z.id).toBe(x[0]!.id);
    expect((await w.store.list("project")).rows).toHaveLength(2);
  });

  it("edits the project's own fields at their rev, and refuses a stale one", async () => {
    const w = world({ "github.com/acme/app": checkout(null) });
    const [p] = await w.projects.list();
    const edited = await w.projects.edit(p!.id, { name: "App", hue: 3, client: { engine: "claude" } }, p!.rev);
    expect(edited).toMatchObject({ name: "App", hue: 3, client: { engine: "claude" } });
    await expect(w.projects.edit(p!.id, { name: "Other" }, p!.rev)).rejects.toMatchObject({ name: "StaleSeqError" });
  });

  it("is active by default, and turns off and on at its rev", async () => {
    const w = world({ "github.com/acme/app": checkout(null) });
    const [p] = await w.projects.list();
    expect(p!.active).toBe(true);
    const off = await w.projects.edit(p!.id, { active: false }, p!.rev);
    expect(off.active).toBe(false);
    await expect(w.projects.edit(p!.id, { active: true }, p!.rev)).rejects.toMatchObject({ name: "StaleSeqError" });
    expect((await w.projects.edit(p!.id, { active: true }, off.rev)).active).toBe(true);
  });

  it("answers the settings with the defaults and the machine's sandbox policy laid over them, and the secrets by name only", async () => {
    const app = checkout("checks:\n  - { name: unit, run: make test, secrets: [NPM_TOKEN] }\nsandbox: { cpu: 16 }\n");
    const w = world({ "github.com/acme/app": app }, { machinePolicy: MachinePolicySchema.parse({ limits: { max_cpu: 4 } }) });
    const [p] = await w.projects.list();
    await w.projects.putSecret(p!.id, "OTHER_KEY", "s3cret-value-1");
    const view = await w.projects.settingsOf(p!.id);
    expect(view).toMatchObject({ rev: 1, source: "imported", values: { sandbox: { cpu: 16 } } });
    expect(view.effective).toMatchObject({ sandbox: { cpu: 4 }, policy: { qa: "web" }, plan: expect.any(Object), checks: [{ name: "unit" }] });
    expect(view.secrets).toEqual([{ name: "NPM_TOKEN", set: false }, { name: "OTHER_KEY", set: true }]);
    expect(JSON.stringify(view)).not.toContain("s3cret");
  });

  it("patches the settings as a JSON merge patch at their rev, refuses a stale rev and a bad value with every issue, and tells the stream", async () => {
    const w = world({ "github.com/acme/app": checkout("policy: { qa: none, max_concurrent: 2 }\n") });
    const [p] = await w.projects.list();
    const patched = await w.projects.patchSettings(p!.id, { policy: { max_concurrent: null, monthly_budget_usd: 50 }, checks: [{ name: "t", run: "make" }] }, 1);
    expect(patched).toMatchObject({ rev: 2, source: "person", values: { policy: { qa: "none", monthly_budget_usd: 50 }, checks: [{ name: "t", run: "make" }] } });
    expect(patched.values.policy).not.toHaveProperty("max_concurrent");
    await expect(w.projects.patchSettings(p!.id, {}, 1)).rejects.toBeInstanceOf(StaleSettingsError);
    const bad = await w.projects.patchSettings(p!.id, { policy: { qa: "sometimes" }, nope: 1 }, 2).catch((error: unknown) => error);
    expect(bad).toBeInstanceOf(SettingsInvalidError);
    expect((bad as SettingsInvalidError).issues).toEqual(expect.arrayContaining([{ path: ["policy", "qa"], message: expect.any(String) }, { path: ["nope"], message: "not a settings key" }]));
    expect(w.sent).toContainEqual({ type: "project.changed", id: p!.id });
  });

  it("takes a settings/jira entry that waits into the project before a patch of its jira block, so the person's edit is not overlaid later", async () => {
    const app = checkout("checks: []\njira:\n  project: PLAT\n");
    const entry = { site: "acme.atlassian.net", project: "OPS", comments: "gates" as const };
    let waiting = true;
    const w0 = world({ "github.com/acme/app": app });
    const absorb = async (key: string) => {
      if (!waiting) return;
      waiting = false;
      const row = await w0.settings.get(key);
      await w0.settings.save(key, { ...row!.values, jira: { ...(row!.values.jira as object), ...entry } }, row!.source, row!.importedAt);
    };
    const wired = new Projects({ planner: w0.planner, directory: new ProjectDirectory(w0.planner), settings: w0.settings, machinePolicy: null, checkouts: async () => [{ repo: "github.com/acme/app", path: app }], checkoutOf: async () => app, remembered: async () => [], secrets: { names: async () => [], put: async () => {}, remove: async () => {} }, tell: () => {}, absorbJira: absorb });
    const [p] = await wired.list();
    // A stale rev is refused before anything moves.
    await expect(wired.patchSettings(p!.id, { jira: { project: "NEW" } }, 9)).rejects.toBeInstanceOf(StaleSettingsError);
    expect(waiting).toBe(true);
    const patched = await wired.patchSettings(p!.id, { jira: { project: "NEW" } }, 1);
    expect(waiting).toBe(false);
    expect(patched.values.jira).toEqual({ project: "NEW", site: "acme.atlassian.net", comments: "gates" });
    // A patch of something else moves nothing.
    waiting = true;
    await wired.patchSettings(p!.id, { policy: { qa: "none" } }, patched.rev);
    expect(waiting).toBe(true);
  });

  it("checks values without saving them", async () => {
    const w = world({ "github.com/acme/app": checkout(null) });
    const [p] = await w.projects.list();
    expect(await w.projects.check(p!.id, { checks: [{ name: "t", run: "make" }] })).toEqual({ ok: true, issues: [] });
    expect(await w.projects.check(p!.id, { engines: { plan: "claude:haiku" } })).toMatchObject({ ok: false, issues: [{ path: ["engines", "plan"] }] });
    expect(await w.rows.list()).toEqual([]);
  });

  it("imports the luna.yaml again on request, resets to defaults, and says when there is no file", async () => {
    const app = checkout("policy: { qa: none }\n");
    const w = world({ "github.com/acme/app": app, "github.com/acme/bare": checkout(null) });
    const [p, bare] = await w.projects.list();
    await w.projects.patchSettings(p!.id, { policy: { qa: "web" } }, 1);
    writeFileSync(join(app, "luna.yaml"), "policy: { qa: none, max_concurrent: 3 }\n");
    expect(await w.projects.importFile(p!.id)).toMatchObject({ rev: 3, source: "imported", values: { policy: { qa: "none", max_concurrent: 3 } } });
    expect(await w.projects.reset(p!.id)).toMatchObject({ rev: 4, source: "person", values: {} });
    await expect(w.projects.importFile(bare!.id)).rejects.toBeInstanceOf(NoConfigFileError);
  });

  it("keeps a secret write-only: stored, named as set, taken away; a bad name is refused", async () => {
    const w = world({ "github.com/acme/app": checkout(null) });
    const [p] = await w.projects.list();
    await w.projects.putSecret(p!.id, "API_KEY", "value-0123456789");
    expect(w.secretValues.get("github.com/acme/app")?.get("API_KEY")).toBe("value-0123456789");
    expect((await w.projects.settingsOf(p!.id)).secrets).toEqual([{ name: "API_KEY", set: true }]);
    await w.projects.removeSecret(p!.id, "API_KEY");
    expect((await w.projects.settingsOf(p!.id)).secrets).toEqual([]);
    await expect(w.projects.putSecret(p!.id, "bad name", "value-0123456789")).rejects.toMatchObject({ status: 400 });
  });

  it("refuses a project that is not one, and one whose repository has no address", async () => {
    const w = world();
    await expect(w.projects.get("11111111-1111-4111-8111-111111111111")).rejects.toMatchObject({ status: 404 });
    const local = await w.planner.create("project", { name: "Local", prefix: "LOC" }, { key: "k", sent: {} });
    await expect(w.projects.settingsOf(local.id)).rejects.toMatchObject({ status: 404 });
  });
});
