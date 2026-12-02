// JiraIntake over several sites, with the pipeline in memory. One site's behaviour on the real store is in jira-intake.test.ts.
import { mappedPolicies } from "../test/jira-mapped.ts";
import { JiraSettings, type TaskSource, type TaskState } from "@hardness/contracts";
import { describe, expect, it, vi } from "vitest";

import { siteOfSource } from "../domain/jira-site.ts";
import { DEFAULT_POLICY } from "../domain/policy.ts";
import type { TaskRow } from "../domain/task.ts";
import { ACME, BETA, type FakeJiraOptions, siteSet } from "../test/jira.ts";
import { JiraAuthError, JiraRateLimitError } from "./jira.ts";
import { JiraIntake } from "./jira-intake.ts";
import { JiraMapping } from "./jira-mapping.ts";
import type { NewTask } from "./pipeline.ts";

const REPOS: Record<string, string> = { "/r/acme": "github.com/o/acme", "/r/beta": "github.com/o/beta", "/r/none": "github.com/o/none" };
const MAPPED = { "github.com/o/acme": { site: ACME, project: "PLAT" }, "github.com/o/beta": { site: BETA, project: "PLAT" } };

function wire(over: { options?: Record<string, FakeJiraOptions>; repos?: Record<string, unknown>; paths?: string[]; enabled?: () => boolean; triage?: () => Promise<void> } = {}) {
  let now = new Date("2026-12-01T12:00:00Z");
  const set = siteSet(over.options ?? { [ACME]: { issues: [{ key: "PLAT-1", summary: "acme secret" }], me: { accountId: "ME-A", displayName: "A", email: null, timeZone: null } }, [BETA]: { issues: [{ key: "PLAT-1", summary: "beta secret" }], me: { accountId: "ME-B", displayName: "B", email: null, timeZone: null } } }, () => now);
  const policies = { for: async () => ({ ...DEFAULT_POLICY, jira: { project: "PLAT", intake: { jql: "project = PLAT", everySecs: 60 }, on: {}, comments: "milestones" as const, fields: {}, branch: "{type}/{key}" } }) };
  const mapping = new JiraMapping({ sites: set.sites, repoOf: async (p) => REPOS[p] ?? null, policies: mappedPolicies(policies, over.repos ?? MAPPED, async (p) => REPOS[p] ?? null) });
  const rows: TaskRow[] = [];
  const pipeline = {
    createTask: async (input: NewTask) => {
      const row = { id: `task-${rows.length + 1}`, state: "draft" as TaskState, ...input } as unknown as TaskRow;
      rows.push(row);
      return row;
    },
    findByJiraKey: async (key: string, site?: string | null) => rows.find((r) => r.source?.kind === "jira" && r.source.key === key && (!site || siteOfSource(r.source) === site)) ?? null,
    record: async () => {},
  };
  const logs: string[] = [];
  const intake = new JiraIntake({
    pipeline,
    sites: set.sites,
    mapping,
    repos: async () => over.paths ?? ["/r/acme", "/r/beta"],
    triager: over.triage ? { triage: async () => (await over.triage!(), null) } : null,
    now: () => now,
    log: (l) => void logs.push(l),
    ...(over.enabled ? { enabled: over.enabled } : {}),
  });
  const sources = () => rows.map((r) => r.source as Extract<TaskSource, { kind: "jira" }>).map((s) => [s.site, s.key]);
  return { ...set, intake, rows, sources, logs, later: (ms: number) => (now = new Date(now.getTime() + ms)) };
}

describe("JiraIntake over several sites", () => {
  it("reads each repository on its own site, and takes the same key on two sites in as two tickets, each once", async () => {
    const { intake, sources, fakes, later } = wire();
    await intake.tick();
    expect(sources()).toEqual([[ACME, "PLAT-1"], [BETA, "PLAT-1"]]);
    expect(fakes[ACME]!.comments["PLAT-1"]).toHaveLength(1);
    expect(fakes[BETA]!.comments["PLAT-1"]).toHaveLength(1);
    later(120_000);
    await intake.tick();
    expect(sources()).toHaveLength(2);
  });

  it("reads nothing for a repository that no site is named for, and says so once; with one site it needs no mapping", async () => {
    const { intake, fakes, logs, later } = wire({ paths: ["/r/none"] });
    await intake.tick();
    later(120_000);
    await intake.tick();
    expect([...fakes[ACME]!.searches, ...fakes[BETA]!.searches]).toEqual([]);
    expect(logs.filter((l) => l.includes("/r/none"))).toHaveLength(1);
    const one = wire({ options: { [ACME]: { issues: [{ key: "PLAT-1" }] } }, repos: {}, paths: ["/r/none"] });
    await one.intake.tick();
    expect(one.sources()).toEqual([[ACME, "PLAT-1"]]);
  });

  it("goes on with the others when a site refuses its token or limits the rate, and asks the failing one again later", async () => {
    for (const error of [new JiraAuthError("secret words"), new JiraRateLimitError("slow", 60_000)]) {
      const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
      const { intake, sources, fakes, later } = wire({ paths: ["/r/acme", "/r/beta"] });
      const search = fakes[ACME]!.search;
      const failing = vi.fn(() => Promise.reject(error));
      fakes[ACME]!.search = failing;
      await intake.tick();
      expect(sources()).toEqual([[BETA, "PLAT-1"]]);
      await intake.tick();
      expect(failing).toHaveBeenCalledTimes(1);
      fakes[ACME]!.search = search;
      later(16 * 60_000);
      await intake.tick();
      expect(sources()).toEqual([[BETA, "PLAT-1"], [ACME, "PLAT-1"]]);
      expect(warn.mock.calls.flat().join()).not.toContain("secret");
      warn.mockRestore();
    }
  });

  it("knows its own comment by the account of that site", async () => {
    const comment = (authorId: string) => [{ author: "x", authorId, text: "asked", created: "2026-12-01T10:00:00Z" }];
    const me = (accountId: string) => ({ accountId, displayName: accountId, email: null, timeZone: null });
    const { intake, sources } = wire({
      options: {
        [ACME]: { issues: [{ key: "PLAT-1", updated: "2026-12-01T10:00:00Z", comments: comment("ME-A") }], me: me("ME-A") },
        [BETA]: { issues: [{ key: "PLAT-1", updated: "2026-12-01T10:00:00Z", comments: comment("ME-A") }], me: me("ME-B") },
      },
    });
    await intake.tick();
    expect(sources()).toEqual([[BETA, "PLAT-1"]]);
  });

  it("makes one ticket when an issue is taken in twice at once", async () => {
    const { intake, sources } = wire({ triage: () => new Promise((resolve) => setTimeout(resolve, 5)) });
    await Promise.all([intake.pollRepo("/r/acme", "project = PLAT"), intake.pollRepo("/r/acme", "project = PLAT")]);
    expect(sources()).toEqual([[ACME, "PLAT-1"]]);
  });

  it("does nothing while settings/jira is off, and makes no ticket and no comment once it is turned off", async () => {
    let on = false;
    const { intake, sources, fakes } = wire({ enabled: () => on, triage: async () => void (on = false) });
    await intake.tick();
    expect(fakes[ACME]!.searches).toEqual([]);
    on = true;
    await intake.tick();
    expect(sources()).toEqual([]);
    expect(fakes[ACME]!.writes).toEqual([]);
  });

  it("logs no word of an issue", async () => {
    const { intake, logs } = wire();
    await intake.tick();
    expect(logs.join()).toContain("PLAT-1");
    expect(logs.join()).not.toContain("secret");
  });
});
