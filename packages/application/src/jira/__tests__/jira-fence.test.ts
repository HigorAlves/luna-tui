// What ends a pass under way: a credential that changes, an area that is turned off, a loop that is stopped. None of the pass's later calls reaches Jira or
// the board, the pass that comes after does the work once, and another site's pass goes on.
import { JiraSettings, type JiraIntakeAnswer, type JiraLink, type TaskState } from "@hardness/contracts";
import { describe, expect, it, vi } from "vitest";

import { bareLink, sameLink } from "@hardness/domain/jira";
import { siteOfLink, siteOfSource } from "@hardness/domain/shared";
import { DEFAULT_POLICY, type JiraPolicy } from "@hardness/domain/projects";
import type { EventRow, TaskRow } from "@hardness/domain/tasks";
import { ACME, BETA, type FakeJira, WORKFLOW, fakeJira } from "@hardness/testing/jira";
import { JiraAuthError } from "../jira.ts";
import { JiraIntake } from "../jira-intake.ts";
import { JiraIssues } from "../jira-issues.ts";
import { JiraMapping } from "../jira-mapping.ts";
import { type JiraCredential, JiraSites } from "../jira-sites.ts";
import { JiraSync } from "../jira-sync.ts";
import { JiraTasks } from "../jira-tasks.ts";
import { JiraWatch } from "../jira-watch.ts";
import { KeyedLock } from "../keyed-lock.ts";
import type { NewTask } from "@application/pipeline/pipeline.ts";
import { TicketEvents } from "@application/tickets/ticket-events.ts";
import { TicketMachine } from "@application/tickets/ticket-machine.ts";
import type { TicketRow, TicketStore } from "@application/tickets/tickets.ts";

/** A door a call waits at: how many are there, and one opening. */
function gate() {
  const waiting: Array<() => void> = [];
  return { wait: () => new Promise<void>((resolve) => void waiting.push(resolve)), waiting, open: () => waiting.splice(0).forEach((go) => go()) };
}
const until = async (what: () => boolean) => {
  for (let i = 0; i < 400 && !what(); i++) await new Promise((resolve) => setTimeout(resolve, 2));
  if (!what()) throw new Error("it never happened");
};
const rest = () => new Promise((resolve) => setTimeout(resolve, 25));

const POLICY: JiraPolicy = { project: "PLAT", intake: { jql: "project = PLAT", everySecs: 300 }, on: { implementing: "In Progress" }, comments: "milestones", fields: {}, branch: "{type}/{key}" };

/** Sites whose every token has a client of its own, so a write says which credential made it. */
function world(sites: string[] = [ACME, BETA], now: () => Date = () => new Date("2026-12-01T12:00:00Z")) {
  const clients = new Map<string, FakeJira>();
  let credentials: JiraCredential[] = sites.map((site) => ({ id: `c-${site}`, site, email: "me@acme.com", token: "old", cloudId: null, tokenExpiresAt: null }));
  const noted: unknown[] = [];
  const client = (site: string, token: string): FakeJira => {
    const key = `${site}:${token}`;
    if (!clients.has(key)) clients.set(key, fakeJira({ site: `https://${site}`, issues: [{ key: "PLAT-1", updated: "2026-11-30T00:00:00Z" }], transitions: WORKFLOW }));
    return clients.get(key)!;
  };
  const all = new JiraSites({ credentials: { list: () => credentials }, connect: (c) => client(c.site, c.token), now, noted: (id, what) => void noted.push([id, what]) });
  all.list();

  const rows = new Map<string, TaskRow>();
  const events: Array<[string, string]> = [];
  let seq = 0;
  const pipeline = {
    get: async (id: string) => rows.get(id)!,
    list: async () => [...rows.values()],
    events: async () => [],
    stageRuns: async () => [],
    artifacts: async () => [],
    policyFor: async () => ({ ...DEFAULT_POLICY, jira: POLICY }),
    record: async (id: string, kind: string) => void events.push([id, kind]),
    setJira: async (id: string, jira: JiraLink | null) => {
      if (!sameLink(rows.get(id)!.jira, jira)) rows.set(id, { ...rows.get(id)!, jira, seq: ++seq } as unknown as TaskRow);
      return rows.get(id)!;
    },
    createTask: async (input: NewTask) => {
      const row = { id: `task-${rows.size + 1}`, state: "draft" as TaskState, jira: null, ...input, seq: ++seq } as unknown as TaskRow;
      rows.set(row.id, row);
      return row;
    },
    findByJiraKey: async (key: string, site?: string | null) => [...rows.values()].find((r) => (r.jira?.key === key && (!site || siteOfLink(r.jira) === site)) || (r.source?.kind === "jira" && r.source.key === key && (!site || siteOfSource(r.source) === site))) ?? null,
  };
  const policies = { for: async () => ({ ...DEFAULT_POLICY, jira: POLICY }) };
  const mapping = new JiraMapping({ sites: all, settings: () => JiraSettings.parse({ repos: { "github.com/o/acme": { site: ACME, project: "PLAT" }, "github.com/o/beta": { site: BETA, project: "PLAT" } } }), repoOf: async (p) => ({ "/r/acme": "github.com/o/acme", "/r/beta": "github.com/o/beta" })[p] ?? null, policies });
  const add = (id: string, site: string, state: TaskState = "implementing") => void rows.set(id, { id, title: id, state, source: null, jira: bareLink("PLAT-1", `https://${site}/browse/PLAT-1`), repoPath: "/r/acme", criteria: [], branch: null, worktreePath: null, description: "", seq: ++seq } as unknown as TaskRow);
  const rotate = (site: string) => void (credentials = credentials.map((c) => (c.site === site ? { ...c, token: "new" } : c)));
  const remove = (site: string) => void (credentials = credentials.filter((c) => c.site !== site));
  return { sites: all, client, pipeline, mapping, rows, events, noted, add, rotate, remove };
}
type World = ReturnType<typeof world>;

function intakeOf(w: World, over: { enabled?: () => boolean; answer?: () => JiraIntakeAnswer; paths?: string[]; at?: ReturnType<typeof gate>; tickets?: { ingest: (...args: never[]) => Promise<unknown> } } = {}) {
  const at = over.at ?? gate();
  const answer = over.answer ?? (() => ({ verdict: "ready", reason: "ok" }) as JiraIntakeAnswer);
  const intake = new JiraIntake({
    pipeline: w.pipeline,
    sites: w.sites,
    mapping: w.mapping,
    repos: async () => over.paths ?? ["/r/acme"],
    triager: { triage: async () => (await at.wait(), answer()) },
    ...(over.enabled ? { enabled: over.enabled } : {}),
    log: () => {},
    now: () => new Date("2026-12-01T12:00:00Z"),
  });
  return { intake, at };
}

describe("an intake pass", () => {
  it("that read with the old token makes no card and no comment once the token is changed, and the next pass makes one of each", async () => {
    const w = world([ACME]);
    const { intake, at } = intakeOf(w);
    const first = intake.tick();
    await until(() => at.waiting.length === 1);
    w.rotate(ACME);
    const second = intake.tick();
    at.open();
    await first;
    expect(w.rows.size).toBe(0);
    expect(w.client(ACME, "old").writes).toEqual([]);
    const third = intake.tick();
    await until(() => at.waiting.length > 0);
    at.open();
    await Promise.all([second, third]);
    await until(() => w.rows.size === 1);
    expect(w.rows.size).toBe(1);
    expect(w.client(ACME, "old").writes).toEqual([]);
    expect(w.client(ACME, "new").comments["PLAT-1"]).toHaveLength(1);
  });

  it("asks nothing and remembers nothing once the area is off, so the question is asked when it is on again", async () => {
    const w = world([ACME]);
    let on = true;
    const { intake, at } = intakeOf(w, { enabled: () => on, answer: () => ({ verdict: "needs_brief", reason: "why?", questions: [] }) as never });
    const first = intake.tick();
    await until(() => at.waiting.length === 1);
    on = false;
    at.open();
    await first;
    expect(w.client(ACME, "old").writes).toEqual([]);
    on = true;
    const second = intake.tick();
    await until(() => at.waiting.length === 1);
    at.open();
    await second;
    expect(w.client(ACME, "old").comments["PLAT-1"]).toHaveLength(1);
  });

  it("that was turned off and on again does not go on: only the pass after it makes the card, once", async () => {
    const w = world([ACME]);
    const { intake, at } = intakeOf(w);
    intake.start();
    await until(() => at.waiting.length === 1);
    intake.stop();
    intake.start();
    await rest();
    // The issue is not taken up beside the pass that still has it.
    expect(at.waiting).toHaveLength(1);
    at.open();
    await rest();
    expect(w.rows.size).toBe(0);
    // And it is read again at the next tick, not a whole `every` later.
    const next = intake.tick();
    await until(() => at.waiting.length === 1);
    at.open();
    await next;
    intake.stop();
    await intake.settled();
    expect(w.rows.size).toBe(1);
    expect(w.client(ACME, "old").comments["PLAT-1"]).toHaveLength(1);
  });

  it("that still waits for a questionnaire is not joined by another on the same issue", async () => {
    const w = world([ACME]);
    const at = gate();
    const fromJira = vi.fn(async () => (await at.wait(), { id: "d" }));
    const intake = new JiraIntake({ pipeline: w.pipeline, sites: w.sites, mapping: w.mapping, repos: async () => ["/r/acme"], triager: null, classifier: { classify: async () => ({ kind: "compliance_request" }) as never }, questionnaires: { fromJira }, log: () => {} });
    const first = intake.tick();
    await until(() => at.waiting.length === 1);
    intake.stop();
    await intake.tick();
    expect(fromJira).toHaveBeenCalledTimes(1);
    at.open();
    await first;
  });

  it("is settled only when the pass under way has ended", async () => {
    const w = world([ACME]);
    const { intake, at } = intakeOf(w);
    intake.start();
    await until(() => at.waiting.length === 1);
    intake.stop();
    let settled = false;
    const done = intake.settled().then(() => (settled = true));
    await rest();
    expect(settled).toBe(false);
    at.open();
    await done;
    expect(w.rows.size).toBe(0);
  });

  it("holds no ticket once the area is off", async () => {
    const w = world([ACME]);
    let on = true;
    const at = gate();
    const ingest = vi.fn(async () => {});
    const intake = new JiraIntake({ pipeline: w.pipeline, sites: w.sites, mapping: w.mapping, repos: async () => ["/r/acme"], triager: null, classifier: { classify: async () => (await at.wait(), null) }, tickets: { ingest } as never, enabled: () => on, log: () => {} });
    const pass = intake.tick();
    await until(() => at.waiting.length === 1);
    on = false;
    at.open();
    await pass;
    expect(ingest).not.toHaveBeenCalled();
  });

  it("of one site ends with that site's credential, and the other's goes on", async () => {
    const w = world();
    const { intake, at } = intakeOf(w, { paths: ["/r/acme", "/r/beta"] });
    const pass = intake.tick();
    await until(() => at.waiting.length === 1);
    w.remove(ACME);
    at.open();
    await until(() => at.waiting.length === 1);
    at.open();
    await pass;
    expect([...w.rows.values()].map((r) => siteOfSource(r.source))).toEqual([BETA]);
    expect(w.client(ACME, "old").writes).toEqual([]);
    expect(w.client(BETA, "old").comments["PLAT-1"]).toHaveLength(1);
  });

  it("goes on with a click's import of the same issue, which makes the one card", async () => {
    const w = world([ACME]);
    const locks = new KeyedLock();
    const at = gate();
    const intake = new JiraIntake({ pipeline: w.pipeline, sites: w.sites, mapping: w.mapping, repos: async () => ["/r/acme"], triager: { triage: async () => (await at.wait(), { verdict: "ready", reason: "ok" }) as JiraIntakeAnswer }, locks, log: () => {} });
    const issues = new JiraIssues({ sites: w.sites, mapping: w.mapping, pipeline: w.pipeline, start: async () => ({ state: "triage" }), resolveRepo: async () => null, checkouts: async () => [], repoOf: async () => null, locks });
    const pass = intake.tick();
    await until(() => at.waiting.length === 1);
    w.rotate(ACME);
    await issues.import({ issues: [{ site: ACME, key: "PLAT-1" }], start: false });
    at.open();
    await pass;
    expect(w.rows.size).toBe(1);
  });
});

describe("a watch pass", () => {
  const watchOf = (w: World, over: { enabled?: () => boolean; retryBlocked?: () => Promise<void> } = {}) => {
    const published: string[] = [];
    const watch = new JiraWatch({ pipeline: w.pipeline, sites: w.sites, intervalMs: 300_000, publish: (t) => void published.push(t.id), warn: () => {}, ...over });
    return { watch, published };
  };
  const slow = (jira: FakeJira, at: ReturnType<typeof gate>) => {
    const issue = jira.issue;
    jira.issue = async (key) => {
      const answer = await issue(key);
      await at.wait();
      return answer;
    };
  };

  it("writes nothing of what the old token read, and another site's ticket is written", async () => {
    const w = world();
    const at = gate();
    w.add("a", ACME);
    w.add("b", BETA);
    slow(w.client(ACME, "old"), at);
    slow(w.client(BETA, "old"), at);
    const { watch, published } = watchOf(w);
    const pass = watch.pollOnce();
    await until(() => at.waiting.length === 2);
    w.rotate(ACME);
    at.open();
    await pass;
    expect(w.rows.get("a")!.jira!.status).toBeNull();
    expect(w.rows.get("b")!.jira!.status).toBe("To Do");
    expect(published).toEqual(["b"]);
  });

  it("writes nothing once the area is off, and is not shared with the pass after a stop and a start", async () => {
    const w = world([ACME]);
    const at = gate();
    w.add("a", ACME);
    slow(w.client(ACME, "old"), at);
    let on = true;
    const { watch } = watchOf(w, { enabled: () => on });
    const pass = watch.pollOnce();
    await until(() => at.waiting.length === 1);
    on = false;
    at.open();
    await pass;
    expect(w.rows.get("a")!.jira!.status).toBeNull();
    on = true;
    watch.start();
    await until(() => at.waiting.length === 1);
    watch.stop();
    watch.start();
    await until(() => at.waiting.length === 2);
    at.open();
    await watch.settled();
    watch.stop();
    expect(w.rows.get("a")!.jira!.status).toBe("To Do");
    expect(Number(w.rows.get("a")!.seq)).toBe(2);
  });

  it("starts again after a stop, and one loop polls however often it is toggled", async () => {
    vi.useFakeTimers();
    try {
      const w = world([ACME]);
      w.add("a", ACME);
      const asked = vi.spyOn(w.client(ACME, "old"), "issue");
      const { watch } = watchOf(w);
      for (let i = 0; i < 5; i++) {
        watch.start();
        watch.stop();
      }
      watch.start();
      await vi.advanceTimersByTimeAsync(1);
      const before = asked.mock.calls.length;
      await vi.advanceTimersByTimeAsync(300_000);
      expect(asked.mock.calls.length - before).toBe(1);
      watch.stop();
      await vi.advanceTimersByTimeAsync(900_000);
      expect(asked.mock.calls.length - before).toBe(1);
    } finally {
      vi.useRealTimers();
    }
  });
});

describe("what an old token answers late", () => {
  it("says nothing about the secret that came after it under the same credential", async () => {
    const w = world([ACME]);
    const at = gate();
    w.client(ACME, "old").me = async () => {
      await at.wait();
      throw new JiraAuthError("refused");
    };
    const call = w.sites.resolve(ACME).jira.me().catch(() => {});
    await until(() => at.waiting.length === 1);
    w.rotate(ACME);
    w.sites.list();
    at.open();
    await call;
    expect(w.noted).toEqual([]);
    expect(w.sites.statuses()[0]!.problem).toBeNull();
  });

  it("is not asked any more: a client of a changed credential refuses every call before it is made", async () => {
    const w = world([ACME]);
    const old = w.sites.resolve(ACME);
    w.rotate(ACME);
    await expect(old.jira.comment("PLAT-1", "x")).rejects.toThrow("stopped");
    expect(w.client(ACME, "old").writes).toEqual([]);
  });
});

describe("a reaction of the sync", () => {
  const syncOf = (w: World, enabled: () => boolean = () => true) => {
    const sync = new JiraSync({ pipeline: w.pipeline, sites: w.sites, enabled });
    const moved = (id: string, to: TaskState = "implementing") => sync.handle({ taskId: id, kind: "transition", payload: { to, from: "triage" } } as unknown as EventRow);
    return { sync, moved };
  };
  const slowTransitions = (jira: FakeJira, at: ReturnType<typeof gate>) => {
    const transitions = jira.transitions;
    jira.transitions = async (key, o) => {
      const answer = await transitions(key, o);
      await at.wait();
      return answer;
    };
  };

  it("moves nothing and marks nothing once the tickets area is off", async () => {
    const w = world([ACME]);
    const at = gate();
    let on = true;
    w.add("a", ACME);
    slowTransitions(w.client(ACME, "old"), at);
    const { sync, moved } = syncOf(w, () => on);
    const done = moved("a");
    await until(() => at.waiting.length === 1);
    on = false;
    at.open();
    await done;
    expect(w.client(ACME, "old").writes).toEqual([]);
    expect(w.rows.get("a")!.jira!.blocked).toBeNull();
    expect(w.events).toEqual([]);
    void sync;
  });

  it("that a person tapped is sent though the tickets area is off, and is not ended by its stop; a machine's is", async () => {
    const w = world([ACME]);
    w.rows.set("a", { id: "a", title: "a", state: "archived", jira: bareLink("PLAT-1", `https://${ACME}/browse/PLAT-1`), source: { kind: "jira", key: "PLAT-1", url: `https://${ACME}/browse/PLAT-1`, issueType: null }, repoPath: "/r/acme", criteria: [], seq: 1 } as unknown as TaskRow);
    const { sync } = syncOf(w, () => false);
    const reply = (by: string) => sync.handle({ taskId: "a", kind: "task.reply", payload: { body: `from a ${by}`, by } } as unknown as EventRow);
    const person = reply("person");
    sync.stop();
    await Promise.all([person, reply("machine")]);
    expect(w.client(ACME, "old").comments["PLAT-1"]).toEqual(["from a person"]);
  });

  it("that waits in line when the loop is stopped and started does not run", async () => {
    const w = world([ACME]);
    const at = gate();
    w.add("a", ACME);
    slowTransitions(w.client(ACME, "old"), at);
    const { sync, moved } = syncOf(w);
    const first = moved("a");
    await until(() => at.waiting.length === 1);
    const second = moved("a", "closed");
    sync.stop();
    sync.start();
    at.open();
    await Promise.all([first, second]);
    expect(w.client(ACME, "old").writes).toEqual([]);
    const third = moved("a");
    await until(() => at.waiting.length === 1);
    at.open();
    await third;
    expect(w.client(ACME, "old").writes).toHaveLength(1);
    await sync.settled();
  });

  it("ends with its site's credential, marking nothing, while the other site's goes on", async () => {
    const w = world();
    const at = gate();
    w.add("a", ACME);
    w.add("b", BETA);
    slowTransitions(w.client(ACME, "old"), at);
    slowTransitions(w.client(BETA, "old"), at);
    const { moved } = syncOf(w);
    const both = Promise.all([moved("a"), moved("b")]);
    await until(() => at.waiting.length === 2);
    w.remove(ACME);
    at.open();
    await both;
    expect(w.client(ACME, "old").writes).toEqual([]);
    expect(w.rows.get("a")!.jira!.blocked).toBeNull();
    expect(w.rows.get("b")!.jira!.status).toBe("In Progress");
  });

  it("that has made its move keeps the record of it, so nothing makes it twice", async () => {
    const w = world([ACME]);
    const at = gate();
    let on = true;
    w.add("a", ACME);
    const jira = w.client(ACME, "old");
    const transition = jira.transition;
    jira.transition = async (...args) => {
      await transition(...args);
      await at.wait();
    };
    const done = syncOf(w, () => on).moved("a");
    await until(() => at.waiting.length === 1);
    on = false;
    at.open();
    await done;
    expect(w.rows.get("a")!.jira!.status).toBe("In Progress");
    expect(w.events).toEqual([["a", "jira.transitioned"]]);
  });
});

describe("a person's request", () => {
  it("sends nothing with a credential that changed while it was read, and what it did send is kept", async () => {
    const w = world([ACME]);
    const at = gate();
    w.add("a", ACME);
    w.rows.set("a", { ...w.rows.get("a")!, jira: null });
    const policyFor = w.pipeline.policyFor;
    const tasks = new JiraTasks({ sites: w.sites, pipeline: { ...w.pipeline, policyFor: async () => (await at.wait(), policyFor()) } });
    const refused = tasks.create("a", {}).catch((error: Error) => error.message);
    await until(() => at.waiting.length === 1);
    w.rotate(ACME);
    at.open();
    expect(await refused).toContain("stopped");
    expect(w.client(ACME, "old").writes).toEqual([]);
    expect(w.rows.get("a")!.jira).toBeNull();

    const jira = w.client(ACME, "new");
    const create = jira.createIssue;
    jira.createIssue = async (...args) => {
      const made = await create(...args);
      w.remove(ACME);
      return made;
    };
    const made = tasks.create("a", {});
    await until(() => at.waiting.length === 1);
    at.open();
    expect((await made).jira?.key).toBe("PLAT-500");
  });
});

describe("a person's link and import", () => {
  it("keep nothing that was read with a credential that changed since", async () => {
    const w = world([ACME]);
    const at = gate();
    w.add("a", ACME);
    w.rows.set("a", { ...w.rows.get("a")!, jira: null });
    const issue = w.client(ACME, "old").issue;
    w.client(ACME, "old").issue = async (key) => (await at.wait(), issue(key));
    const locks = new KeyedLock();
    const link = new JiraTasks({ sites: w.sites, pipeline: w.pipeline, locks }).link("a", "PLAT-1").catch((error: Error) => error.message);
    await until(() => at.waiting.length === 1);
    w.remove(ACME);
    at.open();
    expect(await link).toContain("stopped");
    expect(w.rows.get("a")!.jira).toBeNull();

    const v = world([ACME]);
    const read = v.client(ACME, "old").issue;
    v.client(ACME, "old").issue = async (key) => (await at.wait(), read(key));
    const issues = new JiraIssues({ sites: v.sites, mapping: v.mapping, pipeline: v.pipeline, start: async () => ({ state: "triage" }), resolveRepo: async () => null, checkouts: async () => [], repoOf: async () => null, locks });
    const made = issues.import({ issues: [{ site: ACME, key: "PLAT-1" }], start: false });
    await until(() => at.waiting.length === 1);
    v.rotate(ACME);
    at.open();
    expect(await made).toEqual([{ site: ACME, key: "PLAT-1", ok: false, error: "credential_changed", message: expect.any(String) }]);
    expect(v.rows.size).toBe(0);
  });
});

describe("the ticket machine", () => {
  const ticket = { tool: "jira", id: "PLAT-1", key: "PLAT-1", site: ACME, title: "t", description: "d", type: null, status: null, priority: null, reporter: null, assignee: null, labels: [], components: [], links: { blocks: [], duplicates: [], epic: null }, comments: [], attachments: [], sprint: null, dueAt: null, createdAt: null, updatedAt: "u1", permalink: `https://${ACME}/browse/PLAT-1` } as never;
  function store() {
    const writes: string[] = [];
    let row: TicketRow | null = null;
    const fake: TicketStore = {
      read: async (t) => (writes.push("read"), (row = { id: `${ACME}/PLAT-1`, key: "PLAT-1", site: ACME, canonical: t, assessments: [], cardId: null, drafts: [], clocks: {}, machineStatus: null, machineLinks: [], createdAt: new Date(), updatedAt: new Date() })),
      get: async () => row,
      list: async () => (row ? [row] : []),
      setMachine: async () => void writes.push("setMachine"),
      claimCard: async () => true,
      releaseCard: async () => {},
      appendAssessment: async () => void writes.push("appendAssessment"),
      setDrafts: async () => void writes.push("setDrafts"),
      updateDrafts: async () => void writes.push("updateDrafts"),
      setClocks: async () => void writes.push("setClocks"),
    };
    return { fake, writes };
  }
  function machineOf(s: ReturnType<typeof store>, at: ReturnType<typeof gate>) {
    return new TicketMachine({
      store: s.fake,
      port: () => ({}) as never,
      candidates: async () => [],
      config: async () => DEFAULT_POLICY.factory,
      createCard: async () => ({ id: "c" }),
      validity: { decide: async () => ({}) as never },
      assess: { decide: async () => ({}) as never },
      recommend: { decide: async () => ({}) as never },
      reply: { write: async () => (await at.wait(), { reply: "no", confidence: 1 }) as never },
    });
  }

  it("keeps nothing of an ingest whose pass ended while a pack ran", async () => {
    const s = store();
    const at = gate();
    const machine = machineOf(s, at);
    const run = machine.ingest(ticket, { repoPath: null, question: true }).catch((error: Error) => error.message);
    await until(() => at.waiting.length === 1);
    const before = [...s.writes];
    machine.stop();
    at.open();
    expect(await run).toContain("stopped");
    expect(s.writes).toEqual(before);
    await machine.settled();
  });

  it("ends with the pass of the intake that called it", async () => {
    const w = world([ACME]);
    const s = store();
    const at = gate();
    const machine = machineOf(s, at);
    const intake = new JiraIntake({ pipeline: w.pipeline, sites: w.sites, mapping: w.mapping, repos: async () => ["/r/acme"], triager: null, classifier: { classify: async () => ({ kind: "question", confidence: 1, kindConfidence: 1, area: "x", ready: false, size: 1, at: "t", model: "m" }) as never }, tickets: machine, log: () => {} });
    const pass = intake.tick();
    await until(() => at.waiting.length === 1);
    const before = [...s.writes];
    w.rotate(ACME);
    at.open();
    await pass;
    expect(s.writes).toEqual(before);
  });

  it("is asked nothing by the events of a watch pass that ended", async () => {
    const s = store();
    await s.fake.read(ticket);
    s.writes.length = 0;
    const at = gate();
    const ingest = vi.fn(async () => {});
    const recorded: string[] = [];
    const events = new TicketEvents({ store: s.fake, machine: { ingest }, pipeline: { record: async (_id, kind) => void recorded.push(kind), noteTicketChange: async () => {} }, config: async () => (await at.wait(), DEFAULT_POLICY.factory), now: () => new Date("2026-12-01T12:00:00Z") });
    const { Fence } = await import("@application/ops/fence.ts");
    const fence = new Fence();
    const run = events.handle({ ...(ticket as object), title: "changed" } as never, { id: "a", state: "draft", repoPath: null, worktreePath: null, branch: null }, fence.pass()).catch((error: Error) => error.message);
    await until(() => at.waiting.length === 1);
    fence.renew();
    at.open();
    expect(await run).toContain("stopped");
    expect(ingest).not.toHaveBeenCalled();
    expect(s.writes).toEqual([]);
  });
});
