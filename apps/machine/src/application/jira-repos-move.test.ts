// settings/jira's per-repository mapping moves into each project's own settings once, and the key goes; the area keeps its other values.
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { afterEach, describe, expect, it } from "vitest";

import { testSettings } from "../test/settings.ts";
import { jiraValues } from "./jira-values.ts";
import { moveJiraRepos } from "./jira-repos-move.ts";
import { ProjectSettings, memoryProjectSettings } from "./project-settings.ts";

const dirs: string[] = [];
afterEach(() => {
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});
const checkout = (yaml: string | null) => {
  const dir = mkdtempSync(join(tmpdir(), "jira-move-"));
  dirs.push(dir);
  if (yaml !== null) writeFileSync(join(dir, "luna.yaml"), yaml);
  return dir;
};

async function world(stored: Record<string, unknown>, paths: Record<string, string>) {
  const area = await testSettings(["jira"]);
  area.define("jira", jiraValues);
  // What an older machine stored, before the key was taken out of the schema.
  const port = area.port("jira");
  expect(await port.write(stored, (await port.read()).rev)).toBe(true);
  const rows = memoryProjectSettings();
  const addressOf: Record<string, string> = Object.fromEntries(Object.entries(paths).map(([repo, path]) => [path, repo]));
  const settings = new ProjectSettings({ store: rows, addressOf: async (path) => addressOf[path] ?? null, checkoutOf: async (repo) => paths[repo] ?? null, warn: () => {} });
  return { area, port, rows, settings, checkoutOf: async (repo: string) => paths[repo] ?? null };
}

describe("moveJiraRepos", () => {
  it("lays each repository's mapping over its project's jira (its luna.yaml imported first), and takes repos out of settings/jira", async () => {
    const app = checkout("checks: []\njira:\n  project: PLAT\n  on: { closed: Done, implementing: In Progress }\n");
    const w = await world(
      {
        repos: { "github.com/Acme/App": { site: "acme.atlassian.net", project: "OPS", on: { closed: "" }, intake: { jql: "project = OPS", everyMinutes: 10 } }, "github.com/acme/far": { site: "acme.atlassian.net", project: "FAR" } },
        incidents: { site: "acme.atlassian.net" },
        actionItems: {},
      },
      { "github.com/acme/app": app },
    );
    expect(await moveJiraRepos({ port: w.port, settings: w.settings, checkoutOf: w.checkoutOf })).toBe(2);
    expect(await w.rows.get("github.com/acme/app")).toMatchObject({ source: "imported", values: { checks: [], jira: { site: "acme.atlassian.net", project: "OPS", on: { implementing: "In Progress" }, intake: { jql: "project = OPS", every: "10m" } } } });
    // A repository with no checkout gets its row from the mapping alone.
    expect(await w.rows.get("github.com/acme/far")).toMatchObject({ source: "person", values: { jira: { site: "acme.atlassian.net", project: "FAR" } } });
    const after = await w.port.read();
    expect(after.values).toEqual({ incidents: { site: "acme.atlassian.net" }, actionItems: {} });
    // Done once: a second boot moves nothing and changes no row.
    expect(await moveJiraRepos({ port: w.port, settings: w.settings, checkoutOf: w.checkoutOf })).toBe(0);
    expect((await w.rows.get("github.com/acme/app"))?.rev).toBe(2);
  });

  it("moves nothing when settings/jira holds no repos", async () => {
    const w = await world({ incidents: {}, actionItems: {} }, {});
    expect(await moveJiraRepos({ port: w.port, settings: w.settings, checkoutOf: w.checkoutOf })).toBe(0);
    expect(await w.rows.list()).toEqual([]);
  });
});

describe("settings/jira", () => {
  it("no longer takes a repository's mapping: it is the project's (PATCH /projects/{id}/settings)", () => {
    expect(() => jiraValues.patch({}, { repos: { "github.com/acme/app": { site: "acme.atlassian.net", project: "OPS" } } })).toThrow();
    expect(jiraValues.patch({}, { incidents: { site: "acme.atlassian.net" } })).toEqual({ incidents: { site: "acme.atlassian.net" }, actionItems: {} });
    expect(jiraValues.read({ repos: { "github.com/acme/app": {} }, incidents: { site: "acme.atlassian.net" } })).toEqual({ incidents: { site: "acme.atlassian.net" }, actionItems: {} });
  });
});
