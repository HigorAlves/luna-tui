import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import type { SlackItemRow } from "@hardness/domain/slack";
import { freshTestDatabase } from "@hardness/testing/database";
import { PgSlackStore } from "../slack-store.ts";

let db: DataSource;
let store: PgSlackStore;

beforeAll(async () => {
  db = await freshTestDatabase();
  store = new PgSlackStore(db);
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate slack_items, slack_watches, slack_triage_runs");
});

const now = new Date("2026-10-28T12:00:00Z");
const daysAgo = (d: number) => new Date(now.getTime() - d * 86_400_000).toISOString();

const row = (id: string, over: Partial<SlackItemRow> = {}): SlackItemRow => ({
  id,
  kind: "mention",
  channel: { id: "C1", name: "eng", kind: "channel" },
  author: { id: "U2", name: "marta", isBot: false },
  text: "hi",
  threadTs: null,
  context: [{ ts: "0.5", user: { id: "U2", name: "marta", isBot: false }, text: "earlier" }],
  permalink: "https://x.slack.com/p1",
  ts: daysAgo(1),
  slackTs: "1730000000.000100",
  matched: ["me"],
  count: 1,
  replies: 0,
  youReplied: false,
  seenAt: null,
  doneAt: null,
  snoozedUntil: null,
  reopenedAt: null,
  triage: null,
  linked: { pr: null, taskId: null },
  arrivedAt: daysAgo(1),
  repliedAt: null,
  ...over,
});

describe("PgSlackStore items", () => {
  it("saves, replaces and reads items back unchanged", async () => {
    await store.save([row("C1:1"), row("C1:2", { slackTs: "1730000001.000100", ts: daysAgo(3), doneAt: daysAgo(2) })]);
    await store.save([row("C1:1", { text: "edited", count: 2, triage: { priority: "P1", category: "question", expectsReply: true, summary: "s", why: "w", draft: null, refs: [], deadline: null, by: "model", triagedAt: now.toISOString(), overridden: false } })]);
    const all = await store.items(new Date(0));
    expect(all.map((r) => r.id)).toEqual(["C1:1", "C1:2"]);
    expect(all[0]).toEqual(row("C1:1", { conversation: null, text: "edited", count: 2, triage: expect.objectContaining({ priority: "P1" }) as never }));
    expect(await store.item("C1:2")).toMatchObject({ doneAt: daysAgo(2) });
    expect(await store.item("nope")).toBeNull();
    expect(await store.latestTs()).toBe("1730000001.000100");
  });

  it("keeps open items and done ones after the cutoff only", async () => {
    await store.save([row("a"), row("b", { doneAt: daysAgo(10) }), row("c", { doneAt: daysAgo(40) })]);
    expect((await store.items(new Date(now.getTime() - 30 * 86_400_000))).map((r) => r.id).sort()).toEqual(["a", "b"]);
    expect(await new PgSlackStore(db).latestTs()).toBe("1730000000.000100");
  });

  it("answers the metric rows in a window", async () => {
    await store.save([
      row("a", { arrivedAt: daysAgo(1), repliedAt: daysAgo(0), triage: { priority: "P0", category: "blocker", expectsReply: true, summary: "", why: "", draft: null, refs: [], deadline: null, by: "model", triagedAt: now.toISOString(), overridden: false } }),
      row("b", { arrivedAt: daysAgo(9) }),
    ]);
    expect(await store.metricRows(new Date(now.getTime() - 7 * 86_400_000))).toEqual([{ ts: daysAgo(1), arrivedAt: daysAgo(1), repliedAt: daysAgo(0), priority: "P0", expectsReply: true }]);
    expect(await store.latestTs()).toBe("1730000000.000100");
  });

  it("prunes items done before a cutoff and runs started before another, leaving open items alone", async () => {
    await store.save([row("open"), row("fresh", { doneAt: daysAgo(10) }), row("stale", { doneAt: daysAgo(40) })]);
    const run = { endedAt: daysAgo(0), items: 1, model: "m", turns: 1, costUsd: null, ok: true, error: null };
    await store.recordTriageRun({ ...run, startedAt: daysAgo(100) });
    await store.recordTriageRun({ ...run, startedAt: daysAgo(1) });
    expect(await store.prune(new Date(now.getTime() - 30 * 86_400_000), new Date(now.getTime() - 90 * 86_400_000))).toEqual({ items: 1, runs: 1 });
    expect((await store.items(new Date(0))).map((r) => r.id).sort()).toEqual(["fresh", "open"]);
    expect((await store.triageRuns(new Date(0))).map((r) => r.startedAt)).toEqual([daysAgo(1)]);
    expect(await store.prune(new Date(now.getTime() - 30 * 86_400_000), null)).toEqual({ items: 0, runs: 0 });
  });

  it("starts empty", async () => {
    expect(await store.latestTs()).toBeNull();
    expect(await store.items(now)).toEqual([]);
  });
});

describe("PgSlackStore watches", () => {
  it("adds, patches, lists and deletes watches; kind+value is unique", async () => {
    const here = await store.addWatch({ kind: "broadcast", value: "here", label: "@here", channels: [], priority: null, builtin: true });
    const word = await store.addWatch({ kind: "keyword", value: "luna", label: "luna", channels: ["C1"], priority: "P2" });
    expect(here).toMatchObject({ kind: "broadcast", value: "here", builtin: true, enabled: true, priority: null });
    expect(word).toMatchObject({ kind: "keyword", channels: ["C1"], priority: "P2", builtin: false });
    expect(typeof word.createdAt).toBe("string");
    await expect(store.addWatch({ kind: "keyword", value: "luna", label: "again", channels: [], priority: null })).rejects.toThrow();
    const patched = await store.patchWatch(word.id, { enabled: false, priority: null, label: "Luna" });
    expect(patched).toMatchObject({ id: word.id, enabled: false, priority: null, label: "Luna", channels: ["C1"] });
    expect(await store.patchWatch("00000000-0000-0000-0000-000000000000", { enabled: true })).toBeNull();
    expect((await store.watches()).map((w) => w.value)).toEqual(["here", "luna"]);
    await store.deleteWatch(word.id);
    expect((await store.watches()).map((w) => w.value)).toEqual(["here"]);
  });
});

describe("PgSlackStore triage runs", () => {
  it("records a run with its cost and lists the ones in a window, newest first", async () => {
    const base = { endedAt: daysAgo(0), items: 3, model: "claude-haiku", turns: 1, costUsd: 0.0123, ok: true, error: null };
    const saved = await store.recordTriageRun({ ...base, startedAt: daysAgo(1) });
    await store.recordTriageRun({ ...base, startedAt: daysAgo(10), ok: false, costUsd: null, error: "timed out" });
    await store.recordTriageRun({ ...base, startedAt: daysAgo(0) });
    expect(saved).toMatchObject({ id: expect.any(String), startedAt: daysAgo(1), items: 3, costUsd: 0.0123, ok: true, error: null });
    const week = await store.triageRuns(new Date(now.getTime() - 7 * 86_400_000));
    expect(week.map((r) => r.startedAt)).toEqual([daysAgo(0), daysAgo(1)]);
    expect(week[0]!.costUsd).toBe(0.0123);
    const all = await store.triageRuns(new Date(0));
    expect(all).toHaveLength(3);
    expect(all[2]).toMatchObject({ ok: false, costUsd: null, error: "timed out" });
  });

  it("keeps a run's runtime, pinned model, SDK version and fingerprint, and leaves them out on a run that named none", async () => {
    const base = { endedAt: daysAgo(0), items: 1, model: "claude-haiku", turns: 1, costUsd: 0.01, ok: true, error: null };
    const facts = { runtime: "claude", modelId: "claude-haiku-5-5", sdkVersion: "0.3.311", fingerprint: "b".repeat(64) };
    expect(await store.recordTriageRun({ ...base, ...facts, startedAt: daysAgo(0) })).toMatchObject(facts);
    const plain = await store.recordTriageRun({ ...base, startedAt: daysAgo(1) });
    expect(plain).not.toHaveProperty("fingerprint");
    expect((await store.triageRuns(new Date(0)))[0]).toMatchObject(facts);
  });
});

describe("conversations on items", () => {
  const conversation = {
    history: [],
    participants: [],
    private: false,
    repo: "o/a",
    classification: null,
    relation: { type: "related_to_backlog" as const, target: "b-1", confidence: 0.9, by: "model" as const, at: "2026-10-28T00:00:00.000Z" },
    redactions: 0,
    pii: [],
  };

  it("reads a row written before the migration with conversation null", async () => {
    await db.query(
      `insert into slack_items (id, kind, channel, author, text, ts, slack_ts, arrived_at, linked) values ('C1:9.1', 'mention', '{"id":"C1","name":"eng","kind":"channel"}', '{"id":"U2","name":"marta","isBot":false}', 'old', now(), '9.1', now(), '{"pr":null,"taskId":null}')`,
    );
    const found = await store.item("C1:9.1");
    expect(found?.conversation).toBeNull();
    expect(found?.triage).toBeNull();
  });

  it("round trips a conversation and finds items by card and by backlog item", async () => {
    await store.save([row("C1:1.0", { conversation, linked: { pr: null, taskId: "task-7" } }), row("C1:2.0")]);
    expect((await store.item("C1:1.0"))?.conversation?.repo).toBe("o/a");
    expect((await store.itemByTask("task-7"))?.id).toBe("C1:1.0");
    expect(await store.itemByTask("nope")).toBeNull();
    expect((await store.itemsLinkedTo("b-1")).map((r) => r.id)).toEqual(["C1:1.0"]);
    expect(await store.itemsLinkedTo("b-2")).toEqual([]);
  });

  it("allows one waiting draft per thread", async () => {
    const insert = (status: string) =>
      db.query(`insert into slack_drafts (thread, channel, thread_ts, kind, status, text, expires_at) values ('C1:1.0', 'C1', '1.0', 'reply', $1, 'hi', now())`, [status]);
    await insert("waiting");
    await expect(insert("waiting")).rejects.toThrow();
    await insert("superseded");
    await db.query("truncate slack_drafts");
  });
});
