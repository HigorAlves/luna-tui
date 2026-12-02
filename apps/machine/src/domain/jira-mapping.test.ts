import { JiraConfig, JiraRepoMapping } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { jiraConfigOver } from "./jira-mapping.ts";
import { jiraPolicyOf } from "./luna-config.ts";

const yaml: JiraConfig = {
  project: "PLAT",
  intake: { jql: "project = PLAT AND labels = luna", every: "5m" },
  on: { implementing: "In Progress", closed: "Done" },
  comments: "milestones",
  fields: { closed: { customfield_1: "{pr_url}" } },
  branch: "{type}/{key}",
};
const mapping = (over: Record<string, unknown> = {}) => JiraRepoMapping.parse({ site: "https://Beta.atlassian.net/", project: "OPS", ...over });

describe("jiraConfigOver: a settings/jira mapping moved into a project's jira block", () => {
  it("overrides only what the mapping says, field by field and state by state, and names the site", () => {
    expect(jiraConfigOver(yaml, mapping())).toEqual({ ...yaml, site: "beta.atlassian.net", project: "OPS" });
    expect(jiraConfigOver(yaml, mapping({ on: { implementing: "Doing", awaiting_ship: "In Review" }, comments: "gates" }))).toEqual({
      ...yaml,
      site: "beta.atlassian.net",
      project: "OPS",
      on: { implementing: "Doing", closed: "Done", awaiting_ship: "In Review" },
      comments: "gates",
    });
  });

  it("turns a state, its fields or the intake off with an empty value", () => {
    const out = jiraConfigOver(yaml, mapping({ on: { closed: "" }, fields: { closed: {} }, intake: { jql: "  " } }));
    expect(out.on).toEqual({ implementing: "In Progress" });
    expect(out.fields).toEqual({});
    expect(out.intake).toBeUndefined();
  });

  it("gives a repository with no jira block one from the mapping alone, its interval in minutes", () => {
    expect(jiraConfigOver(undefined, mapping({ intake: { jql: "project = OPS", everyMinutes: 1 } }))).toEqual({ site: "beta.atlassian.net", project: "OPS", intake: { jql: "project = OPS", every: "1m" }, on: {}, fields: {} });
    expect(jiraConfigOver(yaml, mapping({ intake: { jql: "x" } })).intake).toEqual({ jql: "x", every: "5m" });
  });

  it("keeps luna.yaml's branch pattern when the mapping's could give two tickets one branch", () => {
    expect(jiraConfigOver(yaml, mapping({ branch: "work" })).branch).toBe("{type}/{key}");
    expect(jiraConfigOver(yaml, mapping({ branch: "j/{key}" })).branch).toBe("j/{key}");
  });

  it("reads as the policy the mapping over luna.yaml was read as before", () => {
    const policy = jiraPolicyOf(JiraConfig.parse(jiraConfigOver(yaml, mapping({ intake: { jql: "x", everyMinutes: 2 }, on: { closed: "" } }))));
    expect(policy).toEqual({ site: "beta.atlassian.net", project: "OPS", intake: { jql: "x", everySecs: 120 }, on: { implementing: "In Progress" }, comments: "milestones", fields: { closed: { customfield_1: "{pr_url}" } }, branch: "{type}/{key}" });
  });

  it("refuses a mapping that names no site, a bad project or an unknown state", () => {
    const parse = (entry: unknown) => JiraRepoMapping.safeParse(entry).success;
    expect(parse({ site: "acme.atlassian.net", project: "OPS" })).toBe(true);
    for (const bad of [{ project: "OPS" }, { site: "http://acme.atlassian.net", project: "OPS" }, { site: "acme.atlassian.net", project: "ops" }, { site: "acme.atlassian.net", project: "OPS", on: { nope: "x" } }, { site: "acme.atlassian.net", project: "OPS", token: "x" }]) expect(parse(bad)).toBe(false);
  });
});

describe("a project's jira block", () => {
  it("may name its site, which the policy carries", () => {
    expect(jiraPolicyOf(JiraConfig.parse({ site: "https://Acme.atlassian.net", project: "OPS" })).site).toBe("acme.atlassian.net");
    expect(jiraPolicyOf(JiraConfig.parse({ project: "OPS" })).site).toBeUndefined();
    expect(JiraConfig.safeParse({ site: "not a site" }).success).toBe(false);
  });
});
