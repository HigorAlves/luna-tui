import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import type { SlackItemRow } from "../../domain/slack-item.ts";
import { clearedText } from "../../domain/slack-text.ts";
import { freshTestDatabase } from "../../test/database.ts";
import { PgSlackRetention } from "./slack-retention.ts";
import { PgSlackStore } from "./slack-store.ts";
import { PgSlackWorkspaces } from "./slack-workspaces.ts";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks cascade; truncate slack_cleared_cards, slack_items, slack_drafts, slack_workspaces, slack_triage_runs");
});

const DAY = 86_400_000;
const NOW = new Date("2026-12-01T12:00:00Z");
const ago = (days: number): Date => new Date(NOW.getTime() - days * DAY);
const CUTOFF = ago(30);
const row = (id: string, over: Partial<SlackItemRow> = {}): SlackItemRow => ({
  id, kind: "mention", channel: { id: "C1", name: "eng", kind: "channel" }, author: { id: "U2", name: "marta", isBot: false }, text: "secret", threadTs: null, context: [], permalink: "", ts: ago(50).toISOString(), slackTs: "17.0", matched: [], count: 1, replies: 0, youReplied: false,
  seenAt: null, doneAt: null, snoozedUntil: null, reopenedAt: null, triage: null, linked: { pr: null, taskId: null }, arrivedAt: ago(50).toISOString(), repliedAt: null, ...over,
});
const conversation = (records: Record<string, string>, relation: string | null) => ({ history: [], participants: [], private: false, repo: null, redactions: 0, pii: [], classification: { kind: "bug", confidence: 1, by: "model" as const, at: "", records }, relation: relation ? { type: "none" as const, target: null, confidence: 1, by: "model" as const, at: "", record: relation } : null });
const draft = (thread: string, over: { status?: string; created?: Date } = {}) =>
  db.query(`insert into slack_drafts (workspace, thread, channel, thread_ts, kind, status, text, original, history, created_at, expires_at, records) values ('T1',$1,'C1','1','reply',$2,'secret edit','secret draft','[{"at":"x","did":"edited","from":"secret draft"}]',$3,now(),'{"assess":"a1"}')`, [thread, over.status ?? "edited", over.created ?? ago(1)]);
const task = async (over: { source?: object; state?: string; updated?: Date } = {}): Promise<string> => {
  const [t] = await db.query(`insert into tasks (title, state, retries, source, card, updated_at) values ('t',$1,'{}',$2,'{"history":[{"author":"m","text":"secret","at":null}],"links":{"a":"b"}}',$3) returning id`, [over.state ?? "closed", JSON.stringify(over.source ?? { kind: "slack", channel: "C1", ts: "17.0", permalink: "" }), over.updated ?? ago(40)]);
  return t.id;
};
const historyOf = async (id: string) => (await db.query(`select card from tasks where id = $1`, [id]))[0].card;

describe("what is due", () => {
  it("is what was done before the cutoff, with the records its conversation names; the rest is kept", async () => {
    const store = new PgSlackStore(db, "T1");
    await store.save([row("T1:C1:1.0", { doneAt: ago(31).toISOString(), conversation: conversation({ assess: "a1", relation: "l0" }, "l1") as never }), row("T1:C1:2.0", { doneAt: ago(29).toISOString(), conversation: conversation({ assess: "a2" }, null) as never }), row("T1:C1:3.0")]);
    const retention = new PgSlackRetention(db);
    expect(await retention.due(CUTOFF)).toEqual([{ id: "T1:C1:1.0", records: ["a1", "l0", "l1"] }]);
    expect((await retention.kept(CUTOFF)).sort((a, b) => a.id.localeCompare(b.id))).toEqual([{ id: "T1:C1:2.0", records: ["a2"] }, { id: "T1:C1:3.0", records: [] }]);
  });

  it("is also an open item of a workspace removed before the cutoff, and not of one that came back", async () => {
    const states = new PgSlackWorkspaces(db);
    for (const team of ["T1", "T2"]) await states.known({ teamId: team, teamName: team, url: null, userId: "U", userName: "h" }, "c", "1.0");
    await new PgSlackStore(db, "T1").save([row("T1:C1:1.0")]);
    await new PgSlackStore(db, "T2").save([row("T2:C1:1.0")]);
    await states.remove("T1", ago(31));
    await states.remove("T2", ago(5));
    const retention = new PgSlackRetention(db);
    expect((await retention.due(CUTOFF)).map((i) => i.id)).toEqual(["T1:C1:1.0"]);
    await states.known({ teamId: "T1", teamName: "T1", url: null, userId: "U", userName: "h" }, "c", "1.0");
    expect(await retention.due(CUTOFF)).toEqual([]);
  });

  it("is deleted only when it still is due", async () => {
    const store = new PgSlackStore(db, "T1");
    await store.save([row("T1:C1:1.0", { doneAt: ago(31).toISOString() }), row("T1:C1:2.0")]);
    expect(await new PgSlackRetention(db).deleteItems(["T1:C1:1.0", "T1:C1:2.0"], CUTOFF)).toBe(1);
    expect((await store.items(new Date(0))).map((r) => r.id)).toEqual(["T1:C1:2.0"]);
  });
});

describe("the drafts", () => {
  it("lose their text, the machine's own and what an edit kept; the rest stays, and a waiting one is no longer offered", async () => {
    await draft("T1:C1:1.0");
    await draft("T1:C1:2.0", { status: "waiting" });
    expect(await new PgSlackRetention(db).clearDrafts(["T1:C1:1.0", "T1:C1:2.0"], CUTOFF)).toBe(2);
    const rows = await db.query(`select * from slack_drafts order by thread`);
    expect(JSON.stringify(rows)).not.toContain("secret");
    expect(rows.map((r: Record<string, unknown>) => [r.text, r.original, r.status, r.records])).toEqual([["", null, "edited", { assess: "a1" }], ["", null, "expired", { assess: "a1" }]]);
    expect(rows[0].history).toEqual([{ at: "x", did: "edited" }]);
  });

  it("of an item that is kept stay; one whose item is gone goes at 30 days", async () => {
    await new PgSlackStore(db, "T1").save([row("T1:C1:1.0")]);
    await draft("T1:C1:1.0", { created: ago(90) });
    await draft("T1:C1:8.0", { created: ago(31) });
    await draft("T1:C1:9.0", { created: ago(29) });
    expect(await new PgSlackRetention(db).clearDrafts([], CUTOFF)).toBe(1);
    expect((await db.query(`select thread from slack_drafts where text = ''`)).map((r: { thread: string }) => r.thread)).toEqual(["T1:C1:8.0"]);
  });
});

describe("a card", () => {
  it("made from a due item loses the thread Intake copied, and nothing else; its time of change stays", async () => {
    const id = await task({ state: "draft" });
    const other = await task({ state: "draft", source: { kind: "jira", key: "P-1" } });
    await new PgSlackStore(db, "T1").save([row("T1:C1:1.0", { linked: { pr: null, taskId: id } }), row("T1:C1:2.0", { linked: { pr: null, taskId: other } })]);
    const before = (await db.query(`select updated_at from tasks where id = $1`, [id]))[0].updated_at;
    expect(await new PgSlackRetention(db).clearCards(["T1:C1:1.0", "T1:C1:2.0"], CUTOFF)).toBe(1);
    expect(await historyOf(id)).toEqual({ links: { a: "b" } });
    expect((await db.query(`select updated_at from tasks where id = $1`, [id]))[0].updated_at).toEqual(before);
    expect(await historyOf(other)).toHaveProperty("history");
  });

  it("whose item is gone loses it 30 days after it ended", async () => {
    const [old, open, recent] = [await task(), await task({ state: "draft" }), await task({ updated: ago(10) })];
    expect(await new PgSlackRetention(db).clearCards([], CUTOFF)).toBe(1);
    expect(await historyOf(old)).not.toHaveProperty("history");
    for (const id of [open, recent]) expect(await historyOf(id)).toHaveProperty("history");
  });
});

describe("triage runs", () => {
  it("started before a time go", async () => {
    const store = new PgSlackStore(db);
    const run = { endedAt: NOW.toISOString(), items: 1, model: "m", turns: 1, costUsd: 0, ok: true, error: null };
    await store.recordTriageRun({ ...run, startedAt: ago(91).toISOString() });
    await store.recordTriageRun({ ...run, startedAt: ago(1).toISOString() });
    expect(await new PgSlackRetention(db).pruneRuns(ago(90))).toBe(1);
    expect((await store.triageRuns(new Date(0))).length).toBe(1);
  });
});

describe("the cards that came from Slack and ended", () => {
  const ended = (cutoff = CUTOFF) => new PgSlackRetention(db).endedCards(cutoff, 50);
  const run = async (taskId: string) => (await db.query(`insert into stage_runs (task_id, stage, attempt, status, transcript_path, started_at) values ($1,'triage',1,'passed','/x/transcript.log', now()) returning id`, [taskId]))[0].id as string;
  const card = async (over: { source?: object; state?: string; since?: Date; card?: object } = {}): Promise<string> => {
    const [t] = await db.query(`insert into tasks (title, state, retries, source, card, state_since) values ('t',$1,'{}',$2,$3,$4) returning id`, [over.state ?? "closed", JSON.stringify(over.source ?? { kind: "slack", channel: "C1", ts: "17.0", permalink: "" }), JSON.stringify(over.card ?? {}), over.since ?? ago(31)]);
    return t.id;
  };

  it("are named with their runs and the record of their duplicate check", async () => {
    const id = await card({ card: { dedup: { recordId: "dd1" } } });
    const runId = await run(id);
    expect(await ended()).toEqual([{ taskId: id, runIds: [runId], records: ["dd1"] }]);
  });

  it("are those of every shape a Slack card has, and no other", async () => {
    const want = [
      await card({ source: { kind: "github" }, card: { sources: [{ kind: "github" }, { kind: "slack" }] } }),
      await card({ source: { kind: "manual" }, card: { audience: [{ kind: "slack" }] } }),
      await card({ source: { kind: "luna", by: "person" }, card: { links: { "slack:T1:C1:1.0": "" } } }),
      await card({ state: "archived" }),
    ];
    for (const other of [{ source: { kind: "github" }, card: { links: { "slack:T1:C1:1.0": "" } } }, { state: "awaiting_approval" }, { since: ago(29) }, { source: { kind: "notch", ref: "L-1", id: "x" } }]) await card(other);
    expect((await ended()).map((c) => c.taskId).sort()).toEqual([...want].sort());
  });

  it("wait for their thread: an item that is kept keeps its card, one that is due does not", async () => {
    const [open, due] = [await card(), await card()];
    await new PgSlackStore(db, "T1").save([row("T1:C1:1.0", { linked: { pr: null, taskId: open } }), row("T1:C1:2.0", { doneAt: ago(31).toISOString(), linked: { pr: null, taskId: due } })]);
    expect((await ended()).map((c) => c.taskId)).toEqual([due]);
  });

  it("lose the text of their gates and events and the path of a transcript that is gone; the times, the answers and the shape stay", async () => {
    const id = await card();
    await run(id);
    await db.query(`insert into approvals (task_id, kind, requested, response) values ($1,'awaiting_answers',$2,$3)`, [id, JSON.stringify({ kind: "reply", reply: "secret", questions: [{ question: "secret", proposed: null }], n: 2 }), JSON.stringify({ note: "mine" })]);
    await db.query(`insert into events (task_id, kind, payload) values ($1,'transition',$2)`, [id, JSON.stringify({ from: "triage", to: "escalated", reason: "secret words" })]);
    const other = await card({ source: { kind: "github" } });
    await db.query(`insert into events (task_id, kind, payload) values ($1,'task.created','{"title":"another"}')`, [other]);
    const before = (await db.query(`select updated_at from tasks where id = $1`, [id]))[0].updated_at;
    const retention = new PgSlackRetention(db);
    await retention.clearCard(id, clearedText);
    const [approval] = await db.query(`select * from approvals where task_id = $1`, [id]);
    expect([approval.requested, approval.response]).toEqual([{ kind: "reply", reply: "[cleared]", questions: [{ question: "[cleared]", proposed: null }], n: 2 }, { note: "mine" }]);
    expect((await db.query(`select payload from events where task_id = $1`, [id]))[0].payload).toEqual({ from: "triage", to: "escalated", reason: "[cleared]" });
    expect((await db.query(`select payload from events where task_id = $1`, [other]))[0].payload).toEqual({ title: "another" });
    expect((await db.query(`select transcript_path from stage_runs where task_id = $1`, [id]))[0].transcript_path).toBeNull();
    expect((await db.query(`select updated_at from tasks where id = $1`, [id]))[0].updated_at).toEqual(before);
  });

  it("are cleared once, and a card that left its ended state in between is left alone", async () => {
    const retention = new PgSlackRetention(db);
    const id = await card();
    await retention.markCard(id, NOW);
    await retention.markCard(id, NOW);
    expect(await ended()).toEqual([]);
    const back = await card();
    await db.query(`insert into events (task_id, kind, payload) values ($1,'task.created','{"title":"secret"}')`, [back]);
    await db.query(`update tasks set state = 'draft' where id = $1`, [back]);
    await expect(retention.clearCard(back, clearedText)).rejects.toThrow("not ended");
    expect((await db.query(`select payload from events where task_id = $1`, [back]))[0].payload).toEqual({ title: "secret" });
  });
});
