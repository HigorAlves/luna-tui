import { JiraSettings } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { mappedJira } from "./jira-mapping.ts";
import type { JiraPolicy } from "./policy.ts";

const yaml: JiraPolicy = {
  project: "PLAT",
  intake: { jql: "project = PLAT AND labels = luna", everySecs: 300 },
  on: { implementing: "In Progress", closed: "Done" },
  comments: "milestones",
  fields: { closed: { customfield_1: "{pr_url}" } },
  branch: "{type}/{key}",
};
const mapping = (over: Record<string, unknown> = {}) => JiraSettings.parse({ repos: { "github.com/acme/app": { site: "https://Beta.atlassian.net/", project: "OPS", ...over } } }).repos["github.com/acme/app"]!;

describe("mappedJira", () => {
  it("leaves luna.yaml's block as it is without a mapping", () => {
    expect(mappedJira(yaml, null)).toBe(yaml);
    expect(mappedJira(null, null)).toBeNull();
  });

  it("overrides only what the mapping says, field by field and state by state", () => {
    expect(mapping().site).toBe("beta.atlassian.net");
    expect(mappedJira(yaml, mapping())).toEqual({ ...yaml, project: "OPS" });
    expect(mappedJira(yaml, mapping({ on: { implementing: "Doing", awaiting_ship: "In Review" }, comments: "gates" }))).toEqual({
      ...yaml,
      project: "OPS",
      on: { implementing: "Doing", closed: "Done", awaiting_ship: "In Review" },
      comments: "gates",
    });
  });

  it("turns a state, its fields or the intake off with an empty value", () => {
    const out = mappedJira(yaml, mapping({ on: { closed: "" }, fields: { closed: {} }, intake: { jql: "  " } }))!;
    expect(out.on).toEqual({ implementing: "In Progress" });
    expect(out.fields).toEqual({});
    expect(out.intake).toBeNull();
  });

  it("gives a repository with no jira block one from the mapping alone", () => {
    expect(mappedJira(null, mapping({ intake: { jql: "project = OPS", everyMinutes: 1 } }))).toEqual({ project: "OPS", intake: { jql: "project = OPS", everySecs: 60 }, on: {}, comments: "milestones", fields: {}, branch: "{type}/{key}" });
    expect(mappedJira(yaml, mapping({ intake: { jql: "x" } }))!.intake).toEqual({ jql: "x", everySecs: 300 });
  });

  it("keeps luna.yaml's branch pattern when the mapping's could give two tickets one branch", () => {
    expect(mappedJira(yaml, mapping({ branch: "work" }))!.branch).toBe("{type}/{key}");
    expect(mappedJira(yaml, mapping({ branch: "j/{key}" }))!.branch).toBe("j/{key}");
  });

  it("refuses a setting that names no site, a bad project or an unknown state", () => {
    const parse = (entry: unknown) => JiraSettings.safeParse({ repos: { "github.com/acme/app": entry } }).success;
    expect(parse({ site: "acme.atlassian.net", project: "OPS" })).toBe(true);
    for (const bad of [{ project: "OPS" }, { site: "http://acme.atlassian.net", project: "OPS" }, { site: "acme.atlassian.net", project: "ops" }, { site: "acme.atlassian.net", project: "OPS", on: { nope: "x" } }, { site: "acme.atlassian.net", project: "OPS", token: "x" }]) expect(parse(bad)).toBe(false);
    expect(JiraSettings.safeParse({ repos: { "gitlab.com/a/b": { site: "a.b", project: "P" } } }).success).toBe(false);
    expect(JiraSettings.parse({})).toEqual({ repos: {}, incidents: {}, actionItems: {} });
  });
});
