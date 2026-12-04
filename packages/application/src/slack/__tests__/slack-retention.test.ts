// Slack text is cleared 30 days after an item is done, wherever it is. Files in a temporary folder, a fake for the tables.
import { mkdir, mkdtemp, readFile, readdir, stat, symlink, utimes, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

import type { DecisionRecord } from "@hardness/contracts";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { ComplianceDrafts, complianceHash } from "@application/compliance/compliance-drafts.ts";
import { ConversationTruth } from "@application/agents/conversation-truth.ts";
import { DecisionLog } from "@application/agents/decision-log.ts";
import { IncidentJob } from "@application/compliance/incidents.ts";
import { SlackRetention, type SlackRetentionStore } from "../slack-retention.ts";

const NOW = new Date("2026-12-01T12:00:00Z");
const DAY = 86_400_000;
const ago = (days: number): Date => new Date(NOW.getTime() - days * DAY);
const SECRET = "the secret launch is on friday";
let dir: string;
beforeEach(async () => void (dir = await mkdtemp(join(tmpdir(), "retention-"))));
afterEach(() => vi.restoreAllMocks());

const record = (id: string, at: Date, over: Partial<DecisionRecord> = {}): DecisionRecord => ({
  schema: 1, id, pack: "conversation_assess", engine: "claude:haiku", model: "m", at: at.toISOString(), client: null, traceId: null, verdicts: {}, overall: "proceed", answer: { kind: { choice: "bug", confidence: 0.9 } },
  context: { conversation: { channel: "eng", private: false, thread: [`marta: ${SECRET}`], latest: SECRET, author: { profile: "member", title: null }, candidates: [{ slot: 1, kind: "open", title: SECRET, summary: SECRET }] } }, ...over,
});

interface Rows {
  due?: Array<{ id: string; records: string[] }>;
  kept?: Array<{ id: string; records: string[] }>;
  ended?: Array<{ taskId: string; runIds: string[]; records: string[] }>;
}

function world(rows: Rows = {}) {
  const log = new DecisionLog({ stateDir: dir });
  const order: string[] = [];
  const store: SlackRetentionStore = {
    due: async (cutoff) => (order.push(`due ${cutoff.toISOString()}`), rows.due ?? []),
    kept: async () => rows.kept ?? [],
    clearDrafts: async () => (order.push("drafts"), 1),
    clearCards: async (ids) => (order.push(`cards ${ids.join(",")}`), 1),
    deleteItems: async (ids) => (order.push(`items ${ids.join(",")}`), ids.length),
    pruneRuns: async () => 0,
    endedCards: async () => rows.ended ?? [],
    clearCard: async (id, clear) => void order.push(`card ${id} ${String(clear(SECRET))}`),
    markCard: async (id) => void order.push(`marked ${id}`),
  };
  const drafts = new ComplianceDrafts({ stateDir: dir, now: () => NOW });
  const incidents = new IncidentJob({ stateDir: dir, log: () => {} });
  return { log, store, order, drafts, incidents, retention: new SlackRetention({ store, decisions: log, stateDir: dir, drafts, incidents, now: () => NOW }) };
}
const truthDir = () => join(dir, "ground-truth", "conversation");
/** A truth file as the machine writes it when a draft goes out edited. */
async function truth(thread: string, at: Date, isPrivate = false): Promise<void> {
  await new ConversationTruth(dir, null, () => at).outcome({ thread, draft: `d-${thread}`, outcome: "edited", machine: SECRET, person: `${SECRET}!`, records: { assess: "r" }, private: isPrivate });
}
/** Every byte under the state folder. */
async function everything(at = dir): Promise<string> {
  const out: string[] = [];
  for (const entry of await readdir(at, { withFileTypes: true })) out.push(entry.isDirectory() ? await everything(join(at, entry.name)) : await readFile(join(at, entry.name), "utf8"));
  return out.join("\n");
}

describe("30 days after an item is done", () => {
  it("its text is gone from the truth files, the decision records and the failed runs, and the tables are cleared before the item goes", async () => {
    const w = world({ due: [{ id: "T1:C1:17.5", records: ["a1", "l1"] }] });
    await truth("T1:C1:17.5", ago(40));
    await w.log.append(record("a1", ago(40)));
    await w.log.append(record("l1", ago(40), { pack: "conversation_relation" }));
    const run = join(dir, "slack-triage", "2026-10-20T10-00-00-000Z");
    await mkdir(run, { recursive: true });
    await writeFile(join(run, "stage.json"), SECRET);
    expect(await w.retention.run()).toMatchObject({ items: 1, drafts: 1, cards: 1, truthFiles: 1, records: 2, runs: 1 });
    expect(await everything()).not.toContain("secret launch");
    expect(w.order).toEqual([`due ${ago(30).toISOString()}`, "drafts", "cards T1:C1:17.5", "items T1:C1:17.5"]);
  });

  it("what is no text stays: the outcome, the size of the change, the record ids, the answer, the truth", async () => {
    const w = world({ due: [{ id: "T1:C1:17.5", records: ["a1"] }] });
    await truth("T1:C1:17.5", ago(40));
    await w.log.append(record("a1", ago(40)));
    await w.log.setTruth("conversation_assess", "a1", { label: { kind: { choice: "bug" } }, source: "person", kind: "person", at: ago(39).toISOString() });
    await w.retention.run();
    const [file] = await readdir(truthDir());
    const body = JSON.parse(await readFile(join(truthDir(), file!), "utf8"));
    expect(body).toMatchObject({ thread: "T1:C1:17.5", outcome: "edited", records: { assess: "r" }, lineDifference: 0, cleared: NOW.toISOString() });
    expect([body.machine, body.person]).toEqual([undefined, undefined]);
    expect((await stat(join(truthDir(), file!))).mode & 0o777).toBe(0o600);
    const kept = (await w.log.read("conversation_assess", "a1"))!;
    // `private`: the mark that keeps a record with no text out of the eval cases.
    expect([kept.private, kept.answer.kind, kept.truth?.label]).toEqual([true, { choice: "bug", confidence: 0.9 }, { kind: { choice: "bug" } }]);
  });

  it("an item that is open, or done for less, keeps its text, however old its records are", async () => {
    const w = world({ kept: [{ id: "T1:C1:17.5", records: ["a1"] }] });
    await truth("T1:C1:17.5", ago(300));
    await w.log.append(record("a1", ago(300)));
    expect(await w.retention.run()).toMatchObject({ truthFiles: 0, records: 0 });
    expect(await everything()).toContain("secret launch");
  });

  it("a file from before several workspaces is its item's by channel and message", async () => {
    const w = world({ kept: [{ id: "T1:C1:17.5", records: [] }] });
    await truth("C1:17.5", ago(300));
    expect((await w.retention.run()).truthFiles).toBe(0);
  });

  it("a record a later assessment replaced, and a file whose item is long gone, go when they are 30 days old", async () => {
    const w = world({ kept: [{ id: "T1:C1:17.5", records: ["new"] }] });
    await w.log.append(record("new", ago(5)));
    await w.log.append(record("replaced", ago(31)));
    await w.log.append(record("recent", ago(29)));
    await truth("T1:C9:99.9", ago(31));
    await truth("T1:C9:88.8", ago(29));
    expect(await w.retention.run()).toMatchObject({ records: 1, truthFiles: 1 });
    expect((await w.log.read("conversation_assess", "replaced"))?.private).toBe(true);
    expect((await w.log.read("conversation_assess", "recent"))?.private).toBeUndefined();
  });

  it("a private thread's file never held text, and is left as it is", async () => {
    const w = world({ due: [{ id: "T1:D1:17.5", records: [] }] });
    await truth("T1:D1:17.5", ago(40), true);
    expect(await everything()).not.toContain("secret launch");
    expect((await w.retention.run()).truthFiles).toBe(0);
  });

  it("another pack's records are not Slack's to clear", async () => {
    const w = world();
    await w.log.append(record("x1", ago(300), { pack: "triage_signals" as never }));
    await w.retention.run();
    expect((await w.log.read("triage_signals" as never, "x1"))?.private).toBeUndefined();
  });

  it("a failed run of the last 30 days stays, whatever the machine's own retention is", async () => {
    const w = world();
    const run = join(dir, "slack-triage", "2026-11-20T10-00-00-000Z");
    await mkdir(run, { recursive: true });
    expect((await w.retention.run()).runs).toBe(0);
  });

  it("runs a second time and changes nothing", async () => {
    const w = world({ due: [{ id: "T1:C1:17.5", records: ["a1"] }] });
    await truth("T1:C1:17.5", ago(40));
    await w.log.append(record("a1", ago(40)));
    await w.retention.run();
    const before = await everything();
    expect(await w.retention.run()).toMatchObject({ truthFiles: 0, records: 0 });
    expect(await everything()).toBe(before);
  });

  it("never follows a link out of the folder", async () => {
    const w = world({ due: [{ id: "T1:C1:17.5", records: [] }] });
    await mkdir(truthDir(), { recursive: true });
    const outside = join(dir, "outside.json");
    const body = JSON.stringify({ thread: "T1:C1:17.5", machine: SECRET, at: ago(40).toISOString() });
    await writeFile(outside, body);
    await symlink(outside, join(truthDir(), "link.json"));
    expect((await w.retention.run()).truthFiles).toBe(0);
    expect(await readFile(outside, "utf8")).toBe(body);
  });
});

describe("a step that fails", () => {
  it("leaves the item, so the next run clears the rest, and never logs the text", async () => {
    const w = world({ due: [{ id: "T1:C1:17.5", records: ["a1"] }] });
    await truth("T1:C1:17.5", ago(40));
    await w.log.append(record("a1", ago(40)));
    w.store.clearDrafts = async () => Promise.reject(new Error("db down"));
    const said = [vi.spyOn(console, "warn").mockImplementation(() => {}), vi.spyOn(console, "log").mockImplementation(() => {})];
    expect(await w.retention.run()).toMatchObject({ items: 0, truthFiles: 1, records: 1 });
    expect(w.order.some((o) => o.startsWith("items"))).toBe(false);
    expect(said[0]).toHaveBeenCalled();
    expect(JSON.stringify(said.flatMap((s) => s.mock.calls))).not.toContain("secret");
  });

  it("a truth file that is not readable leaves the others cleared", async () => {
    const w = world({ due: [{ id: "T1:C1:17.5", records: [] }] });
    await truth("T1:C1:17.5", ago(40));
    await writeFile(join(truthDir(), "broken.json"), "{");
    expect((await w.retention.run()).truthFiles).toBe(1);
  });
});

describe("a card that came from Slack and ended 30 days ago", () => {
  const TASK = "b933eac0-7593-4564-ac9b-906df1577792";
  const RUN = "0a0a0a0a-7593-4564-ac9b-906df1577792";
  const put = async (path: string, text: string = SECRET) => {
    await mkdir(join(dir, path, ".."), { recursive: true });
    await writeFile(join(dir, path), text);
  };
  const there = (path: string) => stat(join(dir, path)).then(() => true, () => false);
  async function ready() {
    await put(`runs/${RUN}/in/stage.json`);
    await put(`runs/${RUN}/out/result.json`);
    await put(`runs/${RUN}/out/events.jsonl`);
    await put(`runs/${RUN}/transcript.log`);
    await put(`runs/${RUN}/files/qa/video.webm`, "media");
    await put(`runs/${RUN}/checks.log`, "12 tests passed");
    await put(`runs/${RUN}-plan/in/stage.json`);
    await put(`runs/${RUN}-video/runs/cut/transcript.log`);
    await put("runs/other-run/in/stage.json", "another card's");
    await put(`tasks/${TASK}/session/projects/x.jsonl`);
    await put(`tasks/${TASK}/ship.json`, "{}");
    await put(`ground-truth/plan/${TASK}-a1.json`, JSON.stringify({ schema: 1, task: { id: TASK, title: SECRET, description: SECRET }, decidedAt: ago(40).toISOString() }));
    return world({ ended: [{ taskId: TASK, runIds: [RUN], records: ["dd1"] }] });
  }

  it("loses the text of its gates, its events, its runs, its agent's session, its truth files and its decision records", async () => {
    const w = await ready();
    await w.log.append(record("pp1", ago(40), { pack: "plan_check" as never, taskId: TASK, context: { plan: { brief: SECRET } } }));
    await w.log.append(record("dd1", ago(40), { pack: "intake_dedup" as never, context: { dedup: { title: SECRET, text: SECRET } } }));
    await w.log.append(record("pp2", ago(40), { pack: "plan_check" as never, taskId: "other", context: { plan: { brief: "another card's" } } }));
    expect(await w.retention.run()).toMatchObject({ endedCards: 1 });
    expect(w.order).toContain(`card ${TASK} [cleared]`);
    expect(await everything()).not.toContain("secret launch");
    expect((await w.log.read("plan_check" as never, "pp2"))?.context).toEqual({ plan: { brief: "another card's" } });
    expect(JSON.parse(await readFile(join(dir, `ground-truth/plan/${TASK}-a1.json`), "utf8"))).toMatchObject({ task: { id: TASK, title: "[cleared]" }, decidedAt: ago(40).toISOString() });
    expect(w.order.at(-1)).toBe(`marked ${TASK}`);
  });

  it("keeps what is no text: media, check logs, the ship cursor, and every other card's runs", async () => {
    const w = await ready();
    await w.retention.run();
    for (const path of [`runs/${RUN}/files/qa/video.webm`, `runs/${RUN}/checks.log`, `tasks/${TASK}/ship.json`, "runs/other-run/in/stage.json"]) expect(await there(path), path).toBe(true);
  });

  it("is not marked when a part of it failed, and the items are still cleared", async () => {
    const w = await ready();
    vi.spyOn(console, "warn").mockImplementation(() => {});
    w.store.clearCard = async () => Promise.reject(new Error("db down"));
    w.store.due = async () => [{ id: "T1:C1:17.5", records: [] }];
    expect(await w.retention.run()).toMatchObject({ endedCards: 0, items: 1 });
    expect(w.order.some((o) => o.startsWith("marked"))).toBe(false);
  });

  it("never follows a link out of a run's folder, nor one in place of the session", async () => {
    const w = await ready();
    await put("outside/stage.json", "not a run's");
    await symlink(join(dir, "outside"), join(dir, `runs/${RUN}/linked`));
    await symlink(join(dir, "outside"), join(dir, "linked-session"));
    await w.retention.run();
    expect(await readFile(join(dir, "outside/stage.json"), "utf8")).toBe("not a run's");
  });

  it("refuses an id that is no id", async () => {
    await put("keep.txt", "x");
    vi.spyOn(console, "warn").mockImplementation(() => {});
    const w = world({ ended: [{ taskId: "..", runIds: [".", "../.."], records: [] }] });
    expect(await w.retention.run()).toMatchObject({ endedCards: 0 });
    expect(await there("keep.txt")).toBe(true);
  });
});

describe("a questionnaire from Slack", () => {
  const ID = "questionnaire:slack:T0ACME:C0123ABCD:17.5";
  const THREAD = "T0ACME:C0123ABCD:17.5";
  const source = () => join(dir, "compliance", "questionnaires", "q.json");
  async function opened(settle: "ignored" | "waiting", at: Date, id = ID) {
    const drafts = new ComplianceDrafts({ stateDir: dir, now: () => at });
    const d = await drafts.open({ id, kind: "questionnaire", repo: "a/b", title: "Questionnaire: acme.csv", period: null, summary: "2 answered", text: SECRET, targets: [{ kind: "slack_thread", channel: "C0123ABCD", ts: "17.5", workspace: "T0ACME" }] });
    if (settle === "ignored") await drafts.ignore(id, d.hash, "person");
    await mkdir(join(dir, "compliance", "questionnaires"), { recursive: true });
    await writeFile(source(), JSON.stringify({ name: "acme.csv", markdown: SECRET, source: "slack", requester: "marta", reply: { kind: "slack_thread", channel: "C0123ABCD", ts: "17.5", workspace: "T0ACME" }, hint: SECRET }));
    await utimes(source(), at, at);
  }

  it("loses its answers and the questions kept beside it, once settled for 30 days and its thread is", async () => {
    await opened("ignored", ago(31));
    const w = world({ due: [{ id: THREAD, records: [] }] });
    expect(await w.retention.run()).toMatchObject({ questionnaires: 1 });
    expect(await everything()).not.toContain("secret launch");
    const held = (await w.drafts.get(ID))!;
    expect([held.status, held.text, held.title]).toEqual(["ignored", "", "Questionnaire: acme.csv"]);
    expect(held.hash).toBe(complianceHash(""));
    expect((await w.retention.run()).questionnaires).toBe(0);
  });

  it.each([
    ["it still waits for a person", "waiting" as const, 60, []],
    ["it was settled less than 30 days ago", "ignored" as const, 29, []],
    ["its thread is not done", "ignored" as const, 60, [{ id: THREAD, records: [] }]],
  ])("keeps them while %s", async (_why, settle, days, kept) => {
    await opened(settle, ago(days));
    expect((await world({ kept }).retention.run()).questionnaires).toBe(0);
    expect(await everything()).toContain("secret launch");
  });

  it("from Jira is not Slack's to clear", async () => {
    await opened("ignored", ago(60), "questionnaire:jira:P-1");
    await writeFile(source(), JSON.stringify({ name: "x", markdown: SECRET, source: "jira", requester: null, reply: { kind: "jira_comment", key: "P-1" }, hint: "" }));
    expect((await world().retention.run()).questionnaires).toBe(0);
  });
});

describe("an incident", () => {
  const signal = (source: "slack" | "jira", text: string) => ({ source, id: `${source}:1`, title: text, severity: "high", status: "open", startedAt: ago(50).toISOString(), updatedAt: ago(50).toISOString(), url: null, service: null, summary: text });
  const incident = (over: object) => ({ id: "slack:C1:1", title: SECRET, severity: "high", status: "resolved", startedAt: ago(50).toISOString(), seenAt: ago(50).toISOString(), resolvedAt: ago(40).toISOString(), service: null, signals: [signal("slack", SECRET), signal("jira", "OPS-1 is down")], timeline: [{ at: ago(50).toISOString(), source: "slack", text: `slack signal: ${SECRET}` }, { at: ago(49).toISOString(), source: "jira", text: "jira signal: OPS-1 is down" }], breach: { assessedAt: ago(49).toISOString(), regimes: ["gdpr"], clocks: { gdpr: ago(47).toISOString() }, answers: {} }, ...over });
  async function stored(over: object = {}) {
    // Saved by the job itself, under the name it gives the file.
    await (new IncidentJob({ stateDir: dir, log: () => {} }) as unknown as { save(incident: unknown): Promise<void> }).save(incident(over));
  }

  it("loses the words Slack gave it 30 days after it was resolved, and keeps its record: times, severity, breach clocks and the other tools' words", async () => {
    await stored();
    const w = world();
    expect(await w.retention.run()).toMatchObject({ incidents: 1 });
    expect(await everything()).not.toContain("secret launch");
    const [held] = await w.incidents.list();
    expect(held).toMatchObject({ title: "[cleared]", severity: "high", resolvedAt: ago(40).toISOString(), breach: { regimes: ["gdpr"], clocks: { gdpr: ago(47).toISOString() } } });
    expect(held!.signals[1]).toMatchObject({ title: "OPS-1 is down" });
    expect(held!.timeline.map((t) => t.text)).toEqual(["[cleared]", "jira signal: OPS-1 is down"]);
    expect((await w.retention.run()).incidents).toBe(0);
  });

  it.each([["is open", { status: "open", resolvedAt: null }], ["was resolved less than 30 days ago", { resolvedAt: ago(29).toISOString() }]])("keeps them while it %s", async (_why, over) => {
    await stored(over);
    expect((await world().retention.run()).incidents).toBe(0);
  });
});

describe("a decision record that cannot be read", () => {
  it("is counted in a warning, once per count, with no word of it", async () => {
    const folder = join(dir, "decisions", "conversation_assess", "2026-10-01");
    await mkdir(folder, { recursive: true });
    for (const name of ["a.json", "b.json"]) await writeFile(join(folder, name), JSON.stringify({ id: name, context: { conversation: { latest: SECRET } } }));
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    const w = world();
    expect((await w.retention.run()).unreadable).toBe(2);
    await w.retention.run();
    expect(warn).toHaveBeenCalledTimes(1);
    expect(String(warn.mock.calls[0])).toMatch(/2 decision record\(s\)/);
    expect(JSON.stringify(warn.mock.calls)).not.toContain("secret launch");
  });
});

describe("the retention, stopped", () => {
  it("in the middle clears nothing further, deletes no item, and starts over when it is started again", async () => {
    const w = world({ due: [{ id: "T1:C1:17.5", records: ["a1"] }] });
    await w.log.append(record("a1", ago(40)));
    let go!: () => void;
    const held = new Promise<void>((resolve) => (go = resolve));
    const real = w.store.clearDrafts;
    w.store.clearDrafts = async (...args) => (await held, real(...args));
    w.retention.start();
    await vi.waitFor(() => expect(w.order.length).toBeGreaterThan(0));
    w.retention.stop();
    go();
    await w.retention.settled();
    expect(w.order.some((o) => /^(cards|items)/.test(o))).toBe(false);
    expect((await w.log.read("conversation_assess", "a1"))?.private).toBeUndefined();
    w.store.clearDrafts = real;
    w.retention.start();
    await w.retention.settled();
    expect(w.order).toContain("items T1:C1:17.5");
    w.retention.stop();
  });
});
