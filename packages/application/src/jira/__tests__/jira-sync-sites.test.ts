// JiraSync over several sites and through screens, with the pipeline in memory. One site's behaviour on the real store is in jira-sync.test.ts.
import type { JiraLink, TaskSource, TaskState } from "@hardness/contracts";
import { describe, expect, it, vi } from "vitest";

import { bareLink, sameLink } from "@hardness/domain/jira";
import { DEFAULT_POLICY, type JiraPolicy } from "@hardness/domain/projects";
import type { EventRow, TaskRow } from "@hardness/domain/tasks";
import { ACME, BETA, WORKFLOW, siteSet } from "@hardness/testing/jira";
import { JiraAuthError, type JiraField } from "../jira.ts";
import { JiraSync } from "../jira-sync.ts";

const POLICY: JiraPolicy = { project: "PLAT", intake: null, on: { implementing: "In Progress" }, comments: "milestones", fields: {}, branch: "{type}/{key}" };

function wire(over: { policy?: Partial<JiraPolicy>; enabled?: () => boolean } = {}) {
  const set = siteSet({ [ACME]: { issues: [{ key: "PLAT-1" }], transitions: WORKFLOW }, [BETA]: { issues: [{ key: "PLAT-1" }], transitions: WORKFLOW } });
  let seq = 0;
  const rows = new Map<string, TaskRow>();
  const events: Array<{ id: string; kind: string; payload: Record<string, unknown> }> = [];
  const published: string[] = [];
  const add = (id: string, jira: JiraLink | null, source: TaskSource | null = null, state: TaskState = "implementing") => void rows.set(id, { id, title: id, state, jira, source, repoPath: "/r/app", criteria: [], branch: null, seq: ++seq } as unknown as TaskRow);
  const pipeline = {
    get: async (id: string) => rows.get(id)!,
    events: async () => [],
    stageRuns: async () => [],
    artifacts: async () => [],
    record: async (id: string, kind: string, payload: Record<string, unknown>) => void events.push({ id, kind, payload }),
    setJira: async (id: string, jira: JiraLink | null) => {
      const before = rows.get(id)!;
      if (!sameLink(before.jira, jira)) rows.set(id, { ...before, jira, seq: ++seq } as unknown as TaskRow);
      return rows.get(id)!;
    },
    policyFor: async () => ({ ...DEFAULT_POLICY, jira: { ...POLICY, ...over.policy } }),
  };
  const sync = new JiraSync({ pipeline, sites: set.sites, enabled: over.enabled ?? (() => true), publish: (t) => void published.push(t.id), now: () => new Date("2026-12-01T12:00:00Z") });
  const moved = (id: string, to: TaskState, from: TaskState = "triage") => sync.handle({ taskId: id, kind: "transition", payload: { to, from } } as unknown as EventRow);
  return { ...set, rows, events, published, add, sync, moved };
}
const link = (site: string) => bareLink("PLAT-1", `https://${site}/browse/PLAT-1`);

describe("JiraSync over several sites", () => {
  it("moves and comments on the site of each ticket's link, the same key on both", async () => {
    const { add, moved, fakes, rows } = wire();
    add("a", link(ACME));
    add("b", link(BETA));
    await moved("b", "implementing");
    expect(fakes[BETA]!.issues.get("PLAT-1")!.status).toBe("In Progress");
    expect(fakes[ACME]!.writes).toEqual([]);
    expect(rows.get("b")!.jira).toMatchObject({ site: BETA, status: "In Progress" });
    await moved("a", "closed");
    expect(fakes[ACME]!.comments["PLAT-1"]).toHaveLength(1);
    expect(fakes[BETA]!.comments["PLAT-1"]).toBeUndefined();
  });

  it("writes nothing for a link whose site has no credential, whatever else is configured", async () => {
    const { add, moved, fakes, events } = wire();
    add("a", link("gone.atlassian.net"));
    await moved("a", "implementing");
    await moved("a", "closed");
    expect([...fakes[ACME]!.writes, ...fakes[BETA]!.writes]).toEqual([]);
    expect(events).toEqual([]);
  });

  it("replies on the issue the ticket came from, on that issue's site, even when its link names another", async () => {
    const { add, sync, fakes } = wire();
    add("a", link(ACME), { kind: "jira", key: "PLAT-1", url: `https://${BETA}/browse/PLAT-1`, issueType: null });
    await sync.handle({ taskId: "a", kind: "task.reply", payload: { body: "done" } } as unknown as EventRow);
    expect(fakes[BETA]!.comments["PLAT-1"]).toEqual(["done"]);
    expect(fakes[ACME]!.comments["PLAT-1"]).toBeUndefined();
  });

  it("goes on with one site's tickets while another refuses its token, and marks only the failing link", async () => {
    const { add, moved, fakes, rows } = wire();
    vi.spyOn(console, "warn").mockImplementation(() => {});
    add("a", link(ACME));
    add("b", link(BETA));
    fakes[ACME]!.issue = () => Promise.reject(new JiraAuthError("refused"));
    await Promise.all([moved("a", "implementing"), moved("b", "implementing")]);
    expect(rows.get("a")!.jira!.blocked).not.toBeNull();
    expect(rows.get("b")!.jira).toMatchObject({ status: "In Progress", blocked: null });
  });

  it("runs only while settings/tickets is on, read at each event", async () => {
    let on = false;
    const { add, moved, sync, fakes, rows } = wire({ enabled: () => on });
    add("a", link(ACME));
    await moved("a", "implementing");
    await sync.retry(rows.get("a")!);
    expect(fakes[ACME]!.writes).toEqual([]);
    on = true;
    await moved("a", "implementing");
    expect(fakes[ACME]!.writes).toHaveLength(1);
  });

  it("applies to a ticket of the notch's new kind, and never to an old notch row", async () => {
    const { add, moved, fakes } = wire();
    add("n", link(ACME), { kind: "notch", ref: "LUNA-1", id: "x" });
    await moved("n", "implementing");
    expect(fakes[ACME]!.writes).toEqual([]);
    add("l", link(ACME), { kind: "luna", by: "session" } as never);
    await moved("l", "implementing");
    expect(fakes[ACME]!.writes).toHaveLength(1);
  });

  it("says nothing of Jira's words when a comment is refused", async () => {
    const { add, moved, fakes } = wire();
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    add("a", link(ACME));
    fakes[ACME]!.comment = () => Promise.reject(new Error("secret summary"));
    await moved("a", "closed");
    expect(warn.mock.calls.flat().join()).not.toContain("secret");
    warn.mockRestore();
  });

  it("says a refusal once: the same one again neither moves the seq nor records an event", async () => {
    const { add, moved, sync, fakes, rows, events, published } = wire();
    add("a", link(ACME));
    fakes[ACME]!.transition = () => Promise.reject(new Error("no"));
    await moved("a", "implementing");
    await sync.retry(rows.get("a")!);
    await sync.retry(rows.get("a")!);
    expect(events.map((e) => e.kind)).toEqual(["jira.blocked"]);
    expect(published).toEqual(["a"]);
  });

  it("publishes the ticket it wrote, once its link is stored", async () => {
    const { add, moved, published, events, rows } = wire();
    add("a", link(ACME));
    await moved("a", "implementing");
    expect(published).toEqual(["a"]);
    expect(rows.get("a")!.jira!.status).toBe("In Progress");
    expect(events.map((e) => e.kind)).toEqual(["jira.transitioned"]);
    await moved("a", "implementing");
    expect(published).toEqual(["a"]);
  });
});

describe("JiraSync through a transition's screen", () => {
  const screen = (...fields: Array<Partial<JiraField> & { id: string }>): JiraField[] => fields.map((f) => ({ name: f.id, required: false, hasDefault: false, type: "string", items: null, custom: null, allowed: null, ...f }));

  it("sends the declared fields in the shape the screen takes", async () => {
    const { add, moved, fakes } = wire({ policy: { fields: { implementing: { customfield_1: "code", customfield_2: "{task_id}" } } } });
    fakes[ACME]!.transitions = async () => [{ id: "11", name: "Start", to: { name: "In Progress", categoryKey: "indeterminate" }, hasScreen: true, fields: screen({ id: "customfield_1", type: "option", allowed: [{ id: "9", name: "Code" }] }) }];
    const sent: unknown[] = [];
    fakes[ACME]!.transition = async (_key, _id, fields) => void sent.push(fields);
    add("a", link(ACME));
    await moved("a", "implementing");
    // A declared field the screen does not list goes as it is, as before: Jira says when it will not take it.
    expect(sent).toEqual([{ customfield_1: { id: "9" }, customfield_2: "a" }]);
  });

  it("marks the link blocked, with what the screen asks for, and sends nothing", async () => {
    const { add, moved, fakes, rows, events } = wire();
    fakes[ACME]!.transitions = async () => [{ id: "11", name: "Start", to: { name: "In Progress", categoryKey: "indeterminate" }, hasScreen: true, fields: screen({ id: "resolution", name: "Resolution", required: true }) }];
    const sent = vi.fn();
    fakes[ACME]!.transition = sent;
    add("a", link(ACME));
    await moved("a", "implementing");
    expect(sent).not.toHaveBeenCalled();
    expect(rows.get("a")!.jira!.blocked).toMatchObject({ wanted: "In Progress", why: "Resolution is required" });
    expect(events.map((e) => e.kind)).toEqual(["jira.blocked"]);
  });
});
