import { JiraSettings } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { DEFAULT_POLICY } from "../domain/policy.ts";
import { ACME, BETA, siteSet } from "../test/jira.ts";
import { JiraMapping } from "./jira-mapping.ts";

const wire = (sites: string[], repos: Record<string, unknown>) =>
  new JiraMapping({
    sites: siteSet(Object.fromEntries(sites.map((s) => [s, {}]))).sites,
    settings: () => JiraSettings.parse({ repos }),
    repoOf: async (path) => ({ "/r/app": "github.com/Acme/App", "/r/ops": "github.com/acme/ops" })[path] ?? null,
    policies: { for: async () => ({ ...DEFAULT_POLICY, jira: { project: "PLAT", intake: null, on: {}, comments: "milestones", fields: {}, branch: "{type}/{key}" } }) },
  });

describe("JiraMapping", () => {
  it("ties a repository to the site its mapping names, else to the only one, else to none", async () => {
    const many = wire([ACME, BETA], { "github.com/acme/app": { site: BETA, project: "OPS" } });
    expect((await many.siteOf("/r/app")).site?.site).toBe(BETA);
    expect(await many.siteOf("/r/ops")).toEqual({ site: null, why: "site_required" });
    expect(await many.siteOf(null)).toEqual({ site: null, why: "site_required" });
    const one = wire([ACME], {});
    expect((await one.siteOf("/r/ops")).site?.site).toBe(ACME);
    expect(await wire([], {}).siteOf("/r/app")).toEqual({ site: null, why: "no_site" });
    // A mapped site that is gone is not swapped for the one that is left.
    expect(await wire([ACME], { "github.com/acme/app": { site: BETA, project: "OPS" } }).siteOf("/r/app")).toEqual({ site: null, why: "unknown_site" });
  });

  it("hands out the repo's policy with the mapping over luna.yaml, for that repository alone", async () => {
    const mapping = wire([ACME], { "github.com/acme/app": { site: ACME, project: "OPS", on: { closed: "Shipped" } } });
    expect((await mapping.for("/r/app")).jira).toMatchObject({ project: "OPS", on: { closed: "Shipped" } });
    expect((await mapping.for("/r/ops")).jira).toMatchObject({ project: "PLAT", on: {} });
    expect((await mapping.for("/unknown")).jira).toMatchObject({ project: "PLAT" });
    expect(mapping.reposOf(ACME, "OPS")).toEqual(["github.com/acme/app"]);
    expect(mapping.reposOf(BETA, "OPS")).toEqual([]);
  });
});
