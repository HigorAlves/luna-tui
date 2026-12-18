// A Slack inbox that is stopped while a pass is under way stores nothing more, and what was done is still kept.
import { describe, expect, it } from "vitest";

import { SlackInbox } from "../slack-inbox.ts";

const tick = (ms = 15) => new Promise((resolve) => setTimeout(resolve, ms));
/** A call that hangs while held, and can be let go. */
function gate() {
  let open!: () => void;
  let held = Promise.resolve();
  return { hold: () => void (held = new Promise((resolve) => (open = resolve))), release: () => open(), wait: () => held };
}

function inbox(over: Record<string, unknown> = {}) {
  const slow = gate();
  const saved: unknown[] = [];
  const store = { items: async () => [], watches: async () => [], latestTs: async () => "1.0", save: async (rows: unknown[]) => void saved.push(rows), item: async () => null, untriaged: async () => [], addWatch: async () => (saved.push("watch"), {}), prune: async () => (saved.push("prune"), { items: 0, runs: 0 }) };
  const inbox = new SlackInbox({
    slack: { me: async () => (await slow.wait(), { id: "U1", name: "ada" }), searchMentions: async () => ({ hits: [], nextCursor: null }), usergroups: async () => [], conversations: async () => [], history: async () => [] }, triager: null, store, intervalMs: 3_600_000, publish: () => {}, findTask: async () => null, linkPr: () => null,
    createTask: async () => ({}), markRead: false, rulesPath: "/r", socketToken: "x", scope: "all", files: { read: async () => "", write: async () => {} }, ...over,
  } as never);
  return { inbox, slow, saved };
}

describe("what was done is recorded, though the loop was stopped meanwhile", () => {
  it("SlackInbox: an action that was applied is kept on its row, or it would be applied again", async () => {
    const slow = gate();
    const saved: Array<{ conversation: { relation: { applied?: unknown } } }> = [];
    let applied = 0;
    const row = { id: "C1:1.1", ts: "2026-01-01T00:00:00Z", slackTs: "1.1", triage: null, doneAt: null, snoozedUntil: null, kind: "mention", channel: { id: "C1", name: "c", kind: "channel" }, linked: {}, conversation: null, author: { id: "U2", name: "bo", isBot: false }, text: "x", context: [], matched: [], replies: 0, count: 1 };
    const { inbox: subject } = inbox({
      store: { items: async () => [], watches: async () => [], latestTs: async () => "1.0", save: async (rows: never[]) => void saved.push(...rows), item: async () => row, untriaged: async () => [], addWatch: async () => ({}), prune: async () => ({ items: 0, runs: 0 }) },
      assessor: { assess: async () => ({ classification: { kind: "request", by: "model", records: {} }, relation: { type: "new_candidate", target: null, by: "model" }, triage: { priority: "P2", category: "fyi", summary: "", why: "", draft: null, refs: [], deadline: null, by: "model", triagedAt: "", overridden: false, expectsReply: false }, shortlist: [] }) },
      actions: { apply: async (_: unknown, relation: object) => (applied++, slow.hold(), await slow.wait(), { relation: { ...relation, applied: { what: "added" } } }), undo: async () => {} },
    });
    subject.start();
    await tick(30);
    saved.length = 0;
    (subject as unknown as { triageQueue: Map<string, unknown> }).triageQueue.set(row.id, { floor: null, failures: 0, notBefore: 0 });
    subject.tick();
    await tick();
    expect(applied).toBe(1);
    subject.stop();
    slow.release();
    await tick(30);
    expect(saved.map((r) => r.conversation.relation.applied)).toEqual([{ what: "added" }]);
  });
});

describe("SlackInbox", () => {
  it("stopped while who you are is asked: nothing is stored, and nothing is pruned", async () => {
    const { inbox: subject, slow, saved } = inbox();
    slow.hold();
    subject.start();
    await tick();
    subject.stop();
    slow.release();
    await subject.settled();
    expect(saved).toEqual([]);
  });

  it("restarted with an event waiting: the next event still asks for a poll soon", async () => {
    const { inbox: subject } = inbox();
    subject.start();
    await tick();
    subject.handleSocketEvent({ type: "message", channel: "C1", ts: "1.1" } as never);
    subject.stop();
    subject.start();
    await tick();
    const armed = subject as unknown as { soon: unknown };
    expect(armed.soon).toBeUndefined();
    subject.handleSocketEvent({ type: "message", channel: "C1", ts: "1.2" } as never);
    expect(armed.soon).toBeDefined();
    subject.stop();
    expect(armed.soon).toBeUndefined();
  });

  it("stopped while channels are listed: what was read until then is not stored either", async () => {
    const slow = gate();
    const kept: string[] = [];
    const message = { ts: "2.0", user: "U2", botId: null, text: "<@U1> hi", subtype: null, threadTs: null, replyCount: 0, latestReply: null };
    const { inbox: subject } = inbox({
      store: { items: async () => [], watches: async () => [], latestTs: async () => "1.0", save: async (rows: unknown[]) => void (rows.length > 0 && kept.push("save")), item: async () => null, untriaged: async () => [], addWatch: async () => ({}), prune: async () => (kept.push("prune"), { items: 0, runs: 0 }) },
      slack: { me: async () => ({ id: "U1", name: "ada" }), searchMentions: async () => ({ hits: [], nextCursor: null }), usergroups: async () => [], conversations: async (types: string[]) => (types.includes("im") ? [{ id: "D1", name: "bo", kind: "dm" }] : (await slow.wait(), [])), history: async () => [message], userInfo: async (id: string) => ({ id, name: id, isBot: false }), channelInfo: async (id: string) => ({ id, name: id, kind: "dm" }), permalink: async () => "", replies: async () => [] },
    });
    slow.hold();
    subject.start();
    await tick(30);
    subject.stop();
    slow.release();
    await subject.settled();
    expect(kept).toEqual([]);
    subject.start();
    await tick(30);
    subject.stop();
    expect(kept).toEqual(["save", "prune"]);
  });

  it("stopped while a triaged row is read again: its answer is not stored", async () => {
    const slow = gate();
    const did: string[] = [];
    let triaged = false;
    const row = { id: "C1:1.1", ts: "2026-01-01T00:00:00Z", slackTs: "1.1", triage: null, doneAt: null, snoozedUntil: null, kind: "mention", channel: { id: "C1", name: "c", kind: "channel" }, linked: {}, conversation: null, author: { id: "U2", name: "bo", isBot: false }, text: "x", context: [], matched: [], replies: 0, count: 1 };
    const { inbox: subject } = inbox({
      store: { items: async () => [], watches: async () => [], latestTs: async () => "1.0", save: async (rows: unknown[]) => void (rows.length > 0 && did.push("save")), item: async () => (triaged && (slow.hold(), await slow.wait()), row), untriaged: async () => [], addWatch: async () => ({}), prune: async () => ({ items: 0, runs: 0 }) },
      triager: { triage: async () => ((triaged = true), new Map()) },
    });
    subject.start();
    await tick(30);
    (subject as unknown as { triageQueue: Map<string, unknown> }).triageQueue.set(row.id, { floor: null, failures: 0, notBefore: 0 });
    subject.tick();
    await tick();
    expect(triaged).toBe(true);
    subject.stop();
    slow.release();
    await tick(30);
    expect(did).toEqual([]);
  });

  it.each([true, false])("a triage run whose loop was stopped (%s) stores nothing, and one that was not stores its answer", async (stopped) => {
    const slow = gate();
    const did: string[] = [];
    let asked = 0;
    const row = { id: "C1:1.1", ts: "2026-01-01T00:00:00Z", slackTs: "1.1", triage: null, doneAt: null, snoozedUntil: null, kind: "mention", channel: { id: "C1", name: "c", kind: "channel" }, linked: {}, conversation: null, author: { id: "U2", name: "bo", isBot: false }, text: "x", context: [], matched: [], replies: 0, count: 1 };
    const { inbox: subject } = inbox({
      store: { items: async () => [], watches: async () => [], latestTs: async () => "1.0", save: async (rows: unknown[]) => void (rows.length > 0 && did.push("save")), item: async () => row, untriaged: async () => [], addWatch: async () => ({}), prune: async () => ({ items: 0, runs: 0 }) },
      triager: { triage: async () => (asked++, await slow.wait(), new Map()) },
    });
    subject.start();
    await tick(30);
    slow.hold();
    const queue = (subject as unknown as { triageQueue: Map<string, unknown> }).triageQueue;
    queue.set(row.id, { floor: null, failures: 0, notBefore: 0 });
    subject.tick();
    await tick();
    expect(asked).toBe(1);
    if (stopped) subject.stop();
    slow.release();
    await tick(30);
    expect(did).toEqual(stopped ? [] : ["save"]);
    // Asked again by the next run.
    if (stopped) expect([...queue.keys()]).toEqual([row.id]);
    subject.stop();
  });
});
