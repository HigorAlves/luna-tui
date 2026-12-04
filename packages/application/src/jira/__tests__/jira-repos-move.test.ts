// settings/jira's per-repository mapping moves into each project's own settings once its luna.yaml has been imported, and only then; an entry that waits
// stays in settings/jira, shown and read as before, and moving never makes a row for a repository that has none.
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { afterEach, describe, expect, it } from "vitest";

import { testSettings } from "@hardness/testing/settings";
import { jiraValues } from "../jira-values.ts";
import { moveJiraRepo, moveJiraRepos } from "../jira-repos-move.ts";
import { ProjectSettings, memoryProjectSettings } from "@application/projects/project-settings.ts";

const dirs: string[] = [];
afterEach(() => {
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});
const checkout = (yaml: string | null, file = "luna.yaml") => {
  const dir = mkdtempSync(join(tmpdir(), "jira-move-"));
  dirs.push(dir);
  if (yaml !== null) writeFileSync(join(dir, file), yaml);
  return dir;
};

async function world(stored: Record<string, unknown>, paths: Record<string, string>) {
  const area = await testSettings(["jira"]);
  area.define("jira", jiraValues);
  const port = area.port("jira");
  expect(await port.write(stored, (await port.read()).rev)).toBe(true);
  const rows = memoryProjectSettings();
  const addressOf: Record<string, string> = Object.fromEntries(Object.entries(paths).map(([repo, path]) => [path, repo]));
  const settings = new ProjectSettings({ store: rows, addressOf: async (path) => addressOf[path] ?? null, checkoutOf: async (repo) => paths[repo] ?? null, warn: () => {} });
  const deps = { port, settings, checkoutOf: async (repo: string) => paths[repo] ?? null };
  settings.onImported((key) => moveJiraRepo(deps, key).then(() => undefined));
  return { area, port, rows, settings, deps };
}
const APP = { site: "acme.atlassian.net", project: "OPS", on: { closed: "" }, intake: { jql: "project = OPS", everyMinutes: 10 } };
const FAR = { site: "acme.atlassian.net", project: "FAR" };

describe("moveJiraRepos", () => {
  it("lays a mapping over its repository's luna.yaml (imported first) and takes it out of settings/jira, once; the entries that wait stay, and no row is made for them", async () => {
    const app = checkout("checks: []\njira:\n  project: PLAT\n  on: { closed: Done, implementing: In Progress }\n");
    const bare = checkout(null);
    const w = await world({ repos: { "github.com/Acme/App": APP, "github.com/acme/far": FAR, "github.com/acme/bare": FAR }, incidents: { site: "acme.atlassian.net" }, actionItems: {} }, { "github.com/acme/app": app, "github.com/acme/bare": bare });
    expect(await moveJiraRepos(w.deps)).toBe(1);
    expect(await w.rows.get("github.com/acme/app")).toMatchObject({ source: "imported", values: { checks: [], jira: { site: "acme.atlassian.net", project: "OPS", on: { implementing: "In Progress" }, intake: { jql: "project = OPS", every: "10m" } } } });
    // No checkout, and a checkout with no luna.yaml: nothing is made of them, they are still mapped in settings/jira.
    expect(await w.rows.list()).toHaveLength(1);
    expect(Object.keys(w.area.get("jira").values.repos as object).sort()).toEqual(["github.com/acme/bare", "github.com/acme/far"]);
    expect(await w.settings.hasSettings(bare)).toBe(false);
    expect(await moveJiraRepos(w.deps)).toBe(0);
    expect((await w.rows.get("github.com/acme/app"))?.rev).toBe(2);
  });

  it("moves an entry the moment its luna.yaml is first seen, not before", async () => {
    const dir = checkout(null);
    const w = await world({ repos: { "github.com/acme/far": FAR } }, { "github.com/acme/far": dir });
    await moveJiraRepos(w.deps);
    expect(await w.rows.list()).toEqual([]);
    writeFileSync(join(dir, "luna.yaml"), "checks: []\n");
    expect((await w.settings.forCheckout(dir)).row?.values).toMatchObject({ jira: { site: "acme.atlassian.net", project: "FAR" } });
    expect(w.area.get("jira").values.repos).toEqual({});
  });

  it("moves an entry on demand even before its repository has settings: a person editing its Jira makes the row, with the entry in it", async () => {
    const dir = checkout(null);
    const w = await world({ repos: { "github.com/acme/far": FAR } }, { "github.com/acme/far": dir });
    expect(await moveJiraRepo(w.deps, "github.com/acme/far")).toBe(false);
    expect(await moveJiraRepo(w.deps, "github.com/acme/far", { force: true })).toBe(true);
    expect(await w.rows.get("github.com/acme/far")).toMatchObject({ source: "person", values: { jira: { site: "acme.atlassian.net", project: "FAR" } } });
    expect(w.area.get("jira").values.repos).toEqual({});
    expect(await moveJiraRepo(w.deps, "github.com/acme/far", { force: true })).toBe(false);
  });

  it("leaves an entry whose repository has only a PIPELINE.md, which is no config of its own", async () => {
    const dir = checkout("---\nqa: none\n---\n", "PIPELINE.md");
    const w = await world({ repos: { "github.com/acme/far": FAR } }, { "github.com/acme/far": dir });
    expect(await moveJiraRepos(w.deps)).toBe(0);
    expect(Object.keys(w.area.get("jira").values.repos as object)).toEqual(["github.com/acme/far"]);
  });

  it("moves nothing when settings/jira holds no repos", async () => {
    const w = await world({ incidents: {}, actionItems: {} }, {});
    expect(await moveJiraRepos(w.deps)).toBe(0);
    expect(await w.rows.list()).toEqual([]);
  });
});

describe("settings/jira", () => {
  it("takes no repository's mapping in a PATCH, and keeps, shows and reads what has not moved", () => {
    expect(() => jiraValues.patch({}, { repos: { "github.com/acme/app": { site: "acme.atlassian.net", project: "OPS" } } })).toThrow();
    const stored = { repos: { "github.com/acme/app": { site: "acme.atlassian.net", project: "OPS" } } };
    expect(jiraValues.patch(stored, { incidents: { site: "acme.atlassian.net" } })).toEqual({ repos: stored.repos, incidents: { site: "acme.atlassian.net" }, actionItems: {} });
    expect(jiraValues.read(stored).repos).toEqual(stored.repos);
  });
});
