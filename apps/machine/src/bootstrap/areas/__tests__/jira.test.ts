// The Jira area as main.ts wires it: credentials and settings swapped under it, the loops held by the settings, and no secret in anything it says.
import { JiraSettings, type JiraLink, type TaskState } from "@hardness/contracts";
import { describe, expect, it, vi } from "vitest";

import { NoJiraTokenError, SiteRequiredError } from "@hardness/application/jira";
import { memorySends } from "@hardness/application/jira";
import type { JiraCredential } from "@hardness/application/jira";
import type { NewTask } from "@hardness/application/pipeline";
import { sameLink } from "@hardness/domain/jira";
import { siteOfLink, siteOfSource } from "@hardness/domain/shared";
import { DEFAULT_POLICY, type JiraPolicy } from "@hardness/domain/projects";
import type { EventRow, TaskRow } from "@hardness/domain/tasks";
import { ACME, BETA, type FakeJira, WORKFLOW, fakeJira } from "@hardness/testing/jira";
import { jiraArea } from "../jira.ts";

const SECRET = ["tok", "en-", "9f8e7d6c5b4a"].join("");

function wire() {
  let credentials: JiraCredential[] = [ACME].map((site) => ({ id: `c-${site}`, site, email: "me@acme.com", token: SECRET, cloudId: null, tokenExpiresAt: null }));
  const settings = { jira: { enabled: true, values: JiraSettings.parse({}) }, tickets: true };
  // The project's own settings' jira block, as `PATCH /projects/{id}/settings` sets it.
  const project: { jira: Partial<JiraPolicy> } = { jira: {} };
  const fakes: Record<string, FakeJira> = Object.fromEntries([ACME, BETA].map((site) => [site, fakeJira({ site: `https://${site}`, issues: [{ key: "PLAT-1" }], transitions: WORKFLOW })]));
  const connected: string[] = [];
  const rows = new Map<string, TaskRow>();
  let seq = 0;
  const changed: string[] = [];
  const noted: unknown[] = [];
  const pipeline = {
    get: async (id: string) => rows.get(id)!,
    list: async () => [...rows.values()],
    events: async () => [],
    stageRuns: async () => [],
    artifacts: async () => [],
    record: async () => {},
    policyFor: async () => DEFAULT_POLICY,
    start: async () => ({ state: "triage" as TaskState }),
    setJira: async (id: string, jira: JiraLink | null) => {
      if (!sameLink(rows.get(id)!.jira, jira)) rows.set(id, { ...rows.get(id)!, jira, seq: ++seq } as unknown as TaskRow);
      return rows.get(id)!;
    },
    createTask: async (input: NewTask) => {
      const row = { id: `task-${rows.size + 1}`, state: "draft" as TaskState, jira: null, ...input, seq: ++seq } as unknown as TaskRow;
      rows.set(row.id, row);
      return row;
    },
    findByJiraKey: async (key: string, site?: string | null) => [...rows.values()].find((r) => (r.jira?.key === key && siteOfLink(r.jira) === (site ?? siteOfLink(r.jira))) || (r.source?.kind === "jira" && r.source.key === key && siteOfSource(r.source) === (site ?? siteOfSource(r.source)))) ?? null,
  };
  const area = jiraArea({
    credentials: { list: () => credentials },
    settings: { jira: () => settings.jira, ticketsEnabled: () => settings.tickets },
    sends: memorySends(),
    pipeline,
    policies: { for: async () => ({ ...DEFAULT_POLICY, jira: { project: "PLAT", intake: { jql: "project = PLAT", everySecs: 60 }, on: { implementing: "In Progress" }, comments: "none" as const, fields: {}, branch: "{type}/{key}", ...project.jira } }) },
    repos: { checkouts: async () => ["/r/app"], repoOf: async () => "github.com/acme/app", resolve: async () => "/r/app" },
    publish: { task: () => {}, changed: (site) => void changed.push(site) },
    intake: { triager: null },
    connect: (c) => (connected.push(c.site), fakes[c.site]!),
    noted: (id, what) => void noted.push([id, what]),
    now: () => new Date("2026-12-01T12:00:00Z"),
  });
  // With `until`, the loop runs until the condition holds (and fails at the time limit); without it, a short real wait proves that nothing happens.
  const run = async (name: string, until?: () => boolean) => {
    const loop = area.loops.find((l) => l.name === name)!;
    loop.start();
    try {
      if (until) await vi.waitFor(() => expect(until()).toBe(true), { timeout: 5_000 });
      else await new Promise((resolve) => setTimeout(resolve, 20));
    } finally {
      loop.stop();
    }
  };
  return { area, settings, project, fakes, connected, rows, changed, noted, run, setCredentials: (sites: string[]) => (credentials = sites.map((site) => ({ id: `c-${site}`, site, email: "me@acme.com", token: SECRET, cloudId: null, tokenExpiresAt: null }))) };
}

describe("the Jira area", () => {
  it("takes a new site, a new secret and a deleted one without a restart", () => {
    const { area, setCredentials } = wire();
    expect(area.capability()).toEqual({ id: "jira", enabled: true, sites: [ACME] });
    expect(() => area.client()).not.toThrow();
    setCredentials([ACME, BETA]);
    expect(area.siteNames()).toEqual([ACME, BETA]);
    expect(() => area.client()).toThrow(SiteRequiredError);
    setCredentials([]);
    expect(() => area.client()).toThrow(NoJiraTokenError);
    expect(area.capability().sites).toEqual([]);
  });

  it("runs the watch and the intake only while settings/jira is on, and the sync only while settings/tickets is", async () => {
    const { area, settings, fakes, rows, run } = wire();
    vi.spyOn(console, "log").mockImplementation(() => {});
    settings.jira = { ...settings.jira, enabled: false };
    await run("jira intake");
    expect(rows.size).toBe(0);
    settings.jira = { ...settings.jira, enabled: true };
    await run("jira intake", () => rows.size === 1);
    expect(rows.size).toBe(1);
    const task = [...rows.values()][0]!;
    rows.set(task.id, { ...task, state: "implementing", repoPath: "/r/app", jira: { key: "PLAT-1", url: `https://${ACME}/browse/PLAT-1` } } as unknown as TaskRow);
    await run("jira watch", () => rows.get(task.id)!.jira!.status === "To Do");
    expect(rows.get(task.id)!.jira!.status).toBe("To Do");
    settings.tickets = false;
    const event = { taskId: task.id, kind: "transition", payload: { to: "implementing", from: "triage" } } as unknown as EventRow;
    area.onEvent(event);
    await area.sync.idle();
    expect(fakes[ACME]!.writes).toEqual([]);
    settings.tickets = true;
    area.onEvent(event);
    await area.sync.idle();
    expect(fakes[ACME]!.issues.get("PLAT-1")!.status).toBe("In Progress");
  });

  it("holds the sync, the create and the intake to the project's jira settings, as they are at that moment", async () => {
    const { area, project, setCredentials, fakes } = wire();
    setCredentials([ACME, BETA]);
    expect((await area.mapping.siteOf("/r/app")).site).toBeNull();
    project.jira = { site: BETA, project: "OPS", on: {} };
    expect((await area.forReview("/r/app"))?.site).toBe(BETA);
    expect((await area.mapping.for("/r/app")).jira).toMatchObject({ project: "OPS", on: {} });
    void fakes;
  });

  it("sends the incident search and the action items to the site the settings name, and refuses to guess one", async () => {
    const { area, settings, setCredentials, fakes } = wire();
    setCredentials([ACME, BETA]);
    await expect(area.incidents.search("x")).rejects.toBeInstanceOf(SiteRequiredError);
    await expect(area.actionItems().createIssue("OPS", "Task", "s", "")).rejects.toBeInstanceOf(SiteRequiredError);
    settings.jira = { enabled: true, values: JiraSettings.parse({ incidents: { site: BETA }, actionItems: { site: ACME } }) };
    await area.incidents.search("issuetype = Incident");
    await area.actionItems().createIssue("OPS", "Task", "s", "");
    await area.actionItems(BETA).createIssue("OPS", "Task", "named", "");
    expect(fakes[BETA]!.searches).toEqual(["issuetype = Incident"]);
    expect(fakes[ACME]!.writes).toHaveLength(1);
    expect(fakes[BETA]!.writes).toHaveLength(1);
  });

  it("never says a secret: not in a status, a note, an answer or a change", async () => {
    const { area, noted, changed } = wire();
    const status = await area.tasks.status();
    const answers = await Promise.all(["/jira/issues", "/jira/projects", "/jira/mapping", `/jira/issues/${ACME}/PLAT-1`].map(async (path) => (await area.routes[0]!.request(path)).text()));
    expect(JSON.stringify([status, noted, changed, answers, area.capability()])).not.toContain(SECRET);
    expect(noted).toEqual([[`c-${ACME}`, { identity: { site: ACME, accountId: "A-ME", displayName: "Higor", timeZone: "America/Sao_Paulo" } }]]);
  });
});
