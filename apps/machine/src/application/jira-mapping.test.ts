import { describe, expect, it } from "vitest";

import { DEFAULT_POLICY, type JiraPolicy } from "../domain/policy.ts";
import { ACME, BETA, siteSet } from "../test/jira.ts";
import { JiraMapping } from "./jira-mapping.ts";

const PLAT: JiraPolicy = { site: null, project: "PLAT", intake: null, on: {}, comments: "milestones", fields: {}, branch: "{type}/{key}" };
const PATHS: Record<string, string> = { "/r/app": "github.com/Acme/App", "/r/ops": "github.com/acme/ops" };

/** The project settings' jira block of each checkout: `/r/app` names a site when `appSite` is given. */
const wire = (sites: string[], app: Partial<JiraPolicy> = {}) =>
  new JiraMapping({
    sites: siteSet(Object.fromEntries(sites.map((s) => [s, {}]))).sites,
    repoOf: async (path) => PATHS[path] ?? null,
    checkouts: async () => Object.keys(PATHS),
    policies: { for: async (path) => ({ ...DEFAULT_POLICY, jira: path === "/r/app" ? { ...PLAT, ...app } : PLAT }) },
  });

describe("JiraMapping", () => {
  it("ties a repository to the site its settings name, else to the only one, else to none", async () => {
    const many = wire([ACME, BETA], { site: BETA, project: "OPS" });
    expect((await many.siteOf("/r/app")).site?.site).toBe(BETA);
    expect(await many.siteOf("/r/ops")).toEqual({ site: null, why: "site_required" });
    expect(await many.siteOf(null)).toEqual({ site: null, why: "site_required" });
    const one = wire([ACME]);
    expect((await one.siteOf("/r/ops")).site?.site).toBe(ACME);
    expect(await wire([]).siteOf("/r/app")).toEqual({ site: null, why: "no_site" });
    // A named site that is gone is not swapped for the one that is left.
    expect(await wire([ACME], { site: BETA, project: "OPS" }).siteOf("/r/app")).toEqual({ site: null, why: "unknown_site" });
  });

  it("hands out the repo's policy as its settings say, and finds the repositories that name a site's project", async () => {
    const mapping = wire([ACME], { site: ACME, project: "OPS", on: { closed: "Shipped" } });
    expect((await mapping.for("/r/app")).jira).toMatchObject({ project: "OPS", on: { closed: "Shipped" } });
    expect((await mapping.for("/r/ops")).jira).toMatchObject({ project: "PLAT", on: {} });
    expect(await mapping.named("/r/app")).toBe(true);
    expect(await mapping.named("/r/ops")).toBe(false);
    expect(await mapping.reposOf(ACME, "OPS")).toEqual(["github.com/acme/app"]);
    expect(await mapping.reposOf(BETA, "OPS")).toEqual([]);
  });
});
