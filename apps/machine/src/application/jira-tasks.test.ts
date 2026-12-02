// JiraTasks over several sites, with the pipeline in memory. The routes over one site are in adapters/http/jira.test.ts.
import { mappedPolicies } from "../test/jira-mapped.ts";
import { JiraSettings, type JiraLink, type TaskState } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { sameLink } from "../domain/jira-link.ts";
import { siteOfLink } from "../domain/jira-site.ts";
import { DEFAULT_POLICY } from "../domain/policy.ts";
import type { TaskRow } from "../domain/task.ts";
import { ACME, BETA, type FakeJiraOptions, siteSet } from "../test/jira.ts";
import { JiraAuthError, NoJiraTokenError, SiteRequiredError, UnknownSiteError } from "./jira.ts";
import { JiraMapping } from "./jira-mapping.ts";
import { AlreadyLinkedElsewhereError, HasWorktreeError, JiraTasks, NoProjectError, NotchTaskError } from "./jira-tasks.ts";

function wire(options: Record<string, FakeJiraOptions>, repos: Record<string, unknown> = {}) {
  const set = siteSet(options);
  const rows = new Map<string, TaskRow>();
  const events: Array<[string, string, Record<string, unknown>]> = [];
  const add = (over: Partial<TaskRow> & { id: string }): TaskRow => {
    const row = { title: over.id, description: "", criteria: [], state: "draft" as TaskState, jira: null, source: null, repoPath: null, branch: null, worktreePath: null, ...over } as TaskRow;
    rows.set(row.id, row);
    return row;
  };
  const policies = { for: async () => ({ ...DEFAULT_POLICY, jira: { project: "PLAT", intake: null, on: {}, comments: "milestones" as const, fields: {}, branch: "{type}/{key}" } }) };
  const tasksRepoOf = async (p: string) => (p === "/r/app" ? "github.com/acme/app" : null);
  const mapping = new JiraMapping({ sites: set.sites, repoOf: tasksRepoOf, checkouts: async () => ["/r/app"], policies: mappedPolicies(policies, repos, tasksRepoOf) });
  const pipeline = {
    get: async (id: string) => rows.get(id)!,
    setJira: async (id: string, jira: JiraLink | null) => {
      if (!sameLink(rows.get(id)!.jira, jira)) rows.set(id, { ...rows.get(id)!, jira });
      return rows.get(id)!;
    },
    record: async (id: string, kind: string, payload: Record<string, unknown>) => void events.push([id, kind, payload]),
    policyFor: policies.for,
    findByJiraKey: async (key: string, site?: string | null) => [...rows.values()].reverse().find((r) => r.jira?.key === key && (!site || siteOfLink(r.jira) === site)) ?? null,
  };
  const tasks = new JiraTasks({ sites: set.sites, pipeline, mapping, now: () => new Date("2026-12-01T12:00:00Z") });
  return { ...set, tasks, add, rows, events };
}
const both = { [ACME]: { issues: [{ key: "PLAT-1", summary: "acme one" }] }, [BETA]: { issues: [{ key: "PLAT-1", summary: "beta one" }] } };

describe("JiraTasks over several sites", () => {
  it("links the same key on two sites to two open tickets, each with its own site", async () => {
    const { tasks, add, events } = wire(both);
    add({ id: "a" });
    add({ id: "b" });
    add({ id: "c" });
    expect((await tasks.link("a", "PLAT-1", ACME)).jira).toMatchObject({ key: "PLAT-1", site: ACME, url: `https://${ACME}/browse/PLAT-1` });
    expect((await tasks.link("b", "PLAT-1", `https://${BETA}`)).jira).toMatchObject({ site: BETA });
    await expect(tasks.link("c", "PLAT-1", ACME)).rejects.toBeInstanceOf(AlreadyLinkedElsewhereError);
    expect(events.map(([id, kind, p]) => [id, kind, p.site])).toEqual([["a", "jira.linked", ACME], ["b", "jira.linked", BETA]]);
  });

  it("refuses a write that names no site among several, and one that names a site nobody configured", async () => {
    const { tasks, add, fakes } = wire(both);
    add({ id: "a" });
    await expect(tasks.link("a", "PLAT-1")).rejects.toBeInstanceOf(SiteRequiredError);
    await expect(tasks.link("a", "PLAT-1", "gone.atlassian.net")).rejects.toBeInstanceOf(UnknownSiteError);
    await expect(tasks.create("a", { project: "PLAT" })).rejects.toBeInstanceOf(SiteRequiredError);
    expect([...fakes[ACME]!.writes, ...fakes[BETA]!.writes]).toEqual([]);
    const none = wire({});
    none.add({ id: "a" });
    await expect(none.tasks.link("a", "PLAT-1")).rejects.toBeInstanceOf(NoJiraTokenError);
  });

  it("implies the site when one is configured", async () => {
    const { tasks, add } = wire({ [ACME]: both[ACME]! });
    add({ id: "a" });
    expect((await tasks.link("a", "PLAT-1")).jira?.site).toBe(ACME);
  });

  it("holds a ticket on its branch to its issue, another site's issue of the same key included", async () => {
    const { tasks, add } = wire(both);
    add({ id: "a" });
    await tasks.link("a", "PLAT-1", ACME);
    add({ ...(await tasks.link("a", "PLAT-1", ACME)), worktreePath: "/wt", branch: "task/PLAT-1" });
    await expect(tasks.link("a", "PLAT-1", BETA)).rejects.toBeInstanceOf(HasWorktreeError);
    await expect(tasks.link("a", "PLAT-1", ACME)).resolves.toMatchObject({ id: "a" });
  });

  it("creates an issue on the site and in the project the repository is mapped to, over luna.yaml's", async () => {
    const { tasks, add, fakes } = wire(both, { "github.com/acme/app": { site: BETA, project: "OPS" } });
    add({ id: "a", repoPath: "/r/app", title: "Login" });
    expect((await tasks.create("a", {})).jira).toMatchObject({ key: "OPS-500", site: BETA });
    expect(fakes[BETA]!.writes).toEqual([["createIssue", "OPS", "Task", "Login", ""]]);
    expect(fakes[ACME]!.writes).toEqual([]);
    // Another site than the mapped one: the mapped project says nothing about it.
    add({ id: "b", repoPath: "/r/app" });
    await expect(tasks.create("b", { site: ACME })).rejects.toBeInstanceOf(NoProjectError);
    expect((await tasks.create("b", { site: ACME, project: "PLAT" })).jira).toMatchObject({ key: "PLAT-500", site: ACME });
    // Not mapped, the site named: luna.yaml's project.
    add({ id: "c" });
    expect((await tasks.create("c", { site: ACME })).jira).toMatchObject({ key: "PLAT-501", site: ACME });
  });

  it("makes one issue when a ticket is created on twice at once", async () => {
    const { tasks, add, fakes } = wire({ [ACME]: {} });
    add({ id: "a" });
    const out = await Promise.allSettled([tasks.create("a", {}), tasks.create("a", {})]);
    expect(out.map((o) => o.status).sort()).toEqual(["fulfilled", "rejected"]);
    expect(fakes[ACME]!.writes).toHaveLength(1);
  });

  it("searches every site, each hit with its own, and one that fails leaves the other's hits", async () => {
    const { tasks, fakes } = wire(both);
    expect((await tasks.search("plat-1")).map((h) => [h.site, h.summary])).toEqual([[ACME, "acme one"], [BETA, "beta one"]]);
    expect((await tasks.search("plat-1", BETA)).map((h) => h.site)).toEqual([BETA]);
    fakes[ACME]!.issue = () => Promise.reject(new JiraAuthError("no"));
    fakes[ACME]!.search = () => Promise.reject(new JiraAuthError("no"));
    expect((await tasks.search("plat-1")).map((h) => h.site)).toEqual([BETA]);
    expect((await tasks.search("one")).map((h) => h.site)).toEqual([BETA]);
    await expect(tasks.search("plat-1", ACME)).rejects.toBeInstanceOf(JiraAuthError);
  });

  it("says how each site is, the old fields the first one's", async () => {
    const { tasks, fakes } = wire(both);
    fakes[BETA]!.me = () => Promise.reject(new JiraAuthError("refused", "2026-11-30T00:00:00Z"));
    const status = await tasks.status();
    expect(status).toMatchObject({ configured: true, site: `https://${ACME}`, error: null });
    expect(status.sites!.map((s) => [s.site, s.problem?.code ?? null, s.identity?.displayName ?? null])).toEqual([[ACME, null, "Higor"], [BETA, "expired", null]]);
    expect(await wire({}).tasks.status()).toEqual({ configured: false, site: null, tokenExpiresAt: null, error: null, sites: [] });
  });

  it("keeps the exclusion of an old notch ticket, and takes a ticket of any other kind", async () => {
    const { tasks, add } = wire({ [ACME]: both[ACME]! });
    add({ id: "n", source: { kind: "notch", ref: "LUNA-1", id: "x" } });
    await expect(tasks.link("n", "PLAT-1")).rejects.toBeInstanceOf(NotchTaskError);
    await expect(tasks.create("n", {})).rejects.toBeInstanceOf(NotchTaskError);
    add({ id: "l", source: { kind: "luna", by: "person" } as never });
    expect((await tasks.link("l", "PLAT-1")).jira?.key).toBe("PLAT-1");
  });
});
