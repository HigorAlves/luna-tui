import { describe, expect, it } from "vitest";

import { JiraRepoMapping, JiraSettings } from "../jira-settings.ts";

describe("jira settings", () => {
  it("refuses a mapping that names no site, a bad project or an unknown state", () => {
    const parse = (entry: unknown) => JiraRepoMapping.safeParse(entry).success;
    expect(parse({ site: "acme.atlassian.net", project: "OPS" })).toBe(true);
    for (const bad of [{ project: "OPS" }, { site: "http://acme.atlassian.net", project: "OPS" }, { site: "acme.atlassian.net", project: "ops" }, { site: "acme.atlassian.net", project: "OPS", on: { nope: "x" } }, { site: "acme.atlassian.net", project: "OPS", token: "x" }]) expect(parse(bad)).toBe(false);
  });

  it("refuses a setting that names no site, a bad project or an unknown state", () => {
    const parse = (entry: unknown) => JiraSettings.safeParse({ repos: { "github.com/acme/app": entry } }).success;
    expect(parse({ site: "acme.atlassian.net", project: "OPS" })).toBe(true);
    for (const bad of [{ project: "OPS" }, { site: "http://acme.atlassian.net", project: "OPS" }, { site: "acme.atlassian.net", project: "ops" }, { site: "acme.atlassian.net", project: "OPS", on: { nope: "x" } }, { site: "acme.atlassian.net", project: "OPS", token: "x" }]) expect(parse(bad)).toBe(false);
    expect(JiraSettings.safeParse({ repos: { "gitlab.com/a/b": { site: "a.b", project: "P" } } }).success).toBe(false);
    expect(JiraSettings.parse({})).toEqual({ repos: {}, incidents: {}, actionItems: {} });
  });

  it("reads the keys of a record by state as task states, in `fields` as in `on`", () => {
    const fields = { "Rework": {} };
    const parse = (entry: Record<string, unknown>) => JiraRepoMapping.safeParse({ site: "acme.atlassian.net", project: "OPS", ...entry }).success;
    expect(parse({ fields: { draft: { customfield_10045: "x" }, triage: {} } })).toBe(true);
    expect(parse({ fields: { draft: {} } })).toBe(true);
    expect(parse({ fields })).toBe(false);
    expect(parse({ fields: { draft: {}, nope: {} } })).toBe(false);
    expect(parse({ on: {} })).toBe(true);
  });

  it("refuses a field id that is not a Jira field id", () => {
    const parse = (id: string) => JiraRepoMapping.safeParse({ site: "acme.atlassian.net", project: "OPS", fields: { draft: { [id]: "x" } } }).success;
    expect(parse("customfield_10045")).toBe(true);
    for (const bad of ["1field", "bad id", ""]) expect(parse(bad), bad).toBe(false);
  });
});

