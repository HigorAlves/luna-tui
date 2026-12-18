import { JiraSettings } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { DEFAULT_POLICY } from "@hardness/domain/projects";
import { ACME, BETA, siteSet } from "@hardness/testing/jira";
import { JiraMapping } from "../jira-mapping.ts";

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

  it("with several sites and none named, takes the one site that has the repository's project, and never guesses between two", async () => {
    const keys = (list: string[]) => list.map((key) => ({ id: key, key, name: key }));
    const projectReads: Record<string, number> = { [ACME]: 0, [BETA]: 0 };
    const on = (acme: string[], beta: string[], betaDown = false) => {
      const set = siteSet({ [ACME]: { projects: keys(acme) }, [BETA]: { projects: keys(beta), ...(betaDown ? { failing: { projects: new Error("down") } } : {}) } });
      for (const site of [ACME, BETA]) {
        const read = set.fakes[site]!.projects.bind(set.fakes[site]);
        set.fakes[site]!.projects = async (...args) => {
          projectReads[site]!++;
          return read(...args);
        };
      }
      return new JiraMapping({
        sites: set.sites,
        settings: () => JiraSettings.parse({}),
        repoOf: async () => "github.com/acme/ops",
        policies: { for: async () => ({ ...DEFAULT_POLICY, jira: { project: "PLAT", intake: null, on: {}, comments: "milestones", fields: {}, branch: "{type}/{key}" } }) },
      });
    };
    expect((await on(["PLAT"], ["OPS"]).siteOf("/r/ops")).site?.site).toBe(ACME);
    expect(await on(["PLAT"], ["PLAT"]).siteOf("/r/ops")).toEqual({ site: null, why: "site_required" });
    expect(await on(["X"], ["OPS"]).siteOf("/r/ops")).toEqual({ site: null, why: "site_required" });
    // A site whose project list cannot be read has no project here.
    expect((await on(["PLAT"], ["PLAT"], true).siteOf("/r/ops")).site?.site).toBe(ACME);
    // The lists are read once, not on every check.
    const cached = on(["PLAT"], ["OPS"]);
    projectReads[ACME] = 0;
    projectReads[BETA] = 0;
    await cached.siteOf("/r/ops");
    expect((await cached.siteOf("/r/ops")).site?.site).toBe(ACME);
    expect(projectReads).toEqual({ [ACME]: 1, [BETA]: 1 });
  });

  it("hands out the repo's policy with the mapping over luna.yaml, for that repository alone", async () => {
    const mapping = wire([ACME], { "github.com/acme/app": { site: ACME, project: "OPS", on: { closed: "Shipped" } } });
    expect((await mapping.for("/r/app")).jira).toMatchObject({ project: "OPS", on: { closed: "Shipped" } });
    expect((await mapping.for("/r/ops")).jira).toMatchObject({ project: "PLAT", on: {} });
    expect((await mapping.for("/unknown")).jira).toMatchObject({ project: "PLAT" });
    expect(await mapping.reposOf(ACME, "OPS")).toEqual(["github.com/acme/app"]);
    expect(await mapping.reposOf(BETA, "OPS")).toEqual([]);
    // An entry that waits for its checkout is still its repository's, with no checkout to find it by.
    expect(await wire([ACME], { "github.com/acme/far": { site: ACME, project: "FAR" } }).reposOf(ACME, "FAR")).toEqual(["github.com/acme/far"]);
  });

  it("takes the site and project a repository's own settings name, and finds the repositories of a site's project through its checkouts", async () => {
    const own = new JiraMapping({
      sites: siteSet({ [ACME]: {}, [BETA]: {} }).sites,
      settings: () => JiraSettings.parse({}),
      repoOf: async (path) => ({ "/r/app": "github.com/Acme/App" })[path] ?? null,
      checkouts: async () => ["/r/app", "/r/ops"],
      policies: { for: async (path) => ({ ...DEFAULT_POLICY, jira: path === "/r/app" ? { site: BETA, project: "OPS", intake: null, on: {}, comments: "milestones", fields: {}, branch: "{type}/{key}" } : null }) },
    });
    expect((await own.siteOf("/r/app")).site?.site).toBe(BETA);
    expect(await own.siteOf("/r/ops")).toEqual({ site: null, why: "site_required" });
    expect(await own.named("/r/app")).toBe(true);
    expect(await own.named("/r/ops")).toBe(false);
    expect(await own.reposOf(BETA, "OPS")).toEqual(["github.com/acme/app"]);
  });
});
