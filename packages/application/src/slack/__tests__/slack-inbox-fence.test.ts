// What was stopped writes nothing more: a poll, a triage, a digest, a socket's event and a reply that were under way when the workspace was
// switched off or its token was replaced.
import { DEFAULT_SLACK_SETTINGS } from "@hardness/contracts";
import { afterEach, describe, expect, it, vi } from "vitest";

import { rulesOf } from "@hardness/domain/slack";
import { MemorySlackStore, MemorySlackWorkspaces, fakeSlack } from "@hardness/testing/slack";
import { ConversationDrafts, MemoryDraftStore } from "../conversation-drafts.ts";
import { FencedError } from "@application/ops/fence.ts";
import { hotPort } from "@application/ops/hot-port.ts";
import { SlackInbox, type SlackInboxOptions } from "../slack-inbox.ts";
import type { RawMessage, Slack } from "../slack.ts";
import { tapOf } from "../slack-send.ts";
import type { TriageAnswer } from "../slack-triage.ts";

const T0 = new Date("2026-11-02T12:00:00Z").getTime();
const HOUR = 3_600_000;
const tsAt = (ms: number): string => (ms / 1000).toFixed(6);
const ROOT = tsAt(T0 - HOUR);
const ITEM = `T1:C1:${ROOT}`;
const TAP = tapOf("test");
const msg = (text: string, at = T0 - HOUR): RawMessage => ({ ts: tsAt(at), user: "U2", botId: null, text, subtype: null, threadTs: null, replyCount: 0, latestReply: null });
afterEach(() => {
  vi.restoreAllMocks();
  vi.useRealTimers();
});

const deferred = <T = void>() => {
  let resolve!: (value: T) => void;
  let reject!: (error: unknown) => void;
  const promise = new Promise<T>((a, b) => ((resolve = a), (reject = b)));
  return { promise, resolve, reject };
};

/** A token's client: who it is, and what its history answers. */
function client(name: string, history: () => Promise<RawMessage[]>, over: Partial<{ [K in keyof Slack]: Slack[K] }> = {}) {
  return fakeSlack({
    me: async () => ({ id: `U-${name}`, name, team: { id: "T1", name: "Acme", url: null } }),
    conversations: async (types) => (types.includes("im") ? [] : [{ id: "C1", name: "eng", kind: "channel" as const }]),
    history, replies: async () => [], usergroups: async () => [{ id: "S1", handle: name, name }], userInfo: async (id) => ({ id, name: `${id}-by-${name}`, isBot: false }), channelInfo: async (id) => ({ id, name: "eng", kind: "channel" as const }),
    permalink: async () => "", postMessage: async () => "9.9", mark: async () => {}, openDm: async () => "D1", thread: async () => ({ messages: [], more: false }), ...over,
  });
}

async function world(first: Slack, over: Partial<SlackInboxOptions> = {}) {
  const clock = { ms: T0 };
  const all = new MemorySlackStore();
  const store = new MemorySlackStore("T1", all);
  const states = new MemorySlackWorkspaces();
  await states.known({ teamId: "T1", teamName: "Acme", url: null, userId: "U1", userName: "h" }, "c", tsAt(T0 - 24 * HOUR));
  await store.addWatch({ kind: "channel", value: "C1", label: "#eng", channels: [], priority: null });
  const hot = hotPort(first);
  const published: unknown[] = [];
  const inbox = new SlackInbox({
    slack: hot.port, triager: null, store, intervalMs: 60_000, publish: (s) => void published.push(s), findTask: async () => null, linkPr: () => null, createTask: async () => ({ id: "t" }) as never,
    markRead: false, rulesPath: "", socketToken: null, now: () => new Date(clock.ms), externalRetention: true,
    workspace: { id: "T1", states, rules: async () => rulesOf(DEFAULT_SLACK_SETTINGS, "T1", await states.learned("T1")) },
    ...over,
  });
  const rotate = (next: Slack) => {
    hot.swap(next);
    inbox.renewed();
  };
  return { inbox, store, all, states, hot, rotate, published, clock };
}

describe("a token replaced during a poll", () => {
  it("ends that poll: nothing the old token read is kept, and the new one reads from the same cursor at once", async () => {
    const slow = deferred<RawMessage[]>();
    const old = client("old", () => slow.promise);
    const next = client("new", async () => [msg("read by the new token")]);
    const w = await world(old);
    const before = w.inbox.pollOnce(true);
    await vi.waitFor(() => expect(old.history).toHaveBeenCalled());
    w.rotate(next);
    await w.inbox.pollOnce(true);
    slow.resolve([msg("read by the old token", T0 - 2 * HOUR)]);
    await before;
    expect([...w.all.rows.values()].map((r) => [r.text, r.author.name])).toEqual([["read by the new token", "U2-by-new"]]);
    expect((await w.states.get("T1"))?.channels).toEqual({ C1: ROOT });
    expect(w.inbox.identity?.id).toBe("U-new");
    expect(old.calls.filter(([m]) => ["permalink", "userInfo", "replies"].includes(String(m)))).toEqual([]);
  });

  it("keeps the old token's failure to itself: no error, no back-off and no name of it on the new one", async () => {
    vi.spyOn(console, "warn").mockImplementation(() => {});
    const slow = deferred<RawMessage[]>();
    const old = client("old", () => slow.promise);
    const w = await world(old);
    const before = w.inbox.pollOnce(true);
    await vi.waitFor(() => expect(old.history).toHaveBeenCalled());
    w.rotate(client("new", async () => []));
    slow.reject(new Error("Slack rate limit on conversations.history: retry after 60s"));
    await before;
    expect([w.inbox.snapshot.error, w.inbox.heldUntil, w.inbox.nextDelayMs]).toEqual([null, null, 60_000]);
    await w.inbox.pollOnce();
    expect(w.inbox.identity?.id).toBe("U-new");
  });

  it("who the old token is, answered late, is never who the new one is", async () => {
    const who = deferred<{ id: string; name: string; team: { id: string; name: string; url: null } }>();
    const old = client("old", async () => [], { me: () => who.promise });
    const w = await world(old);
    const before = w.inbox.pollOnce(true);
    await vi.waitFor(() => expect(old.me).toHaveBeenCalled());
    w.rotate(client("new", async () => []));
    who.resolve({ id: "U-old", name: "old", team: { id: "T1", name: "Acme", url: null } });
    await before;
    await w.inbox.pollOnce(true);
    expect(w.inbox.identity?.id).toBe("U-new");
    expect((await w.inbox.usergroups())[0]!.handle).toBe("new");
  });
});

describe("a workspace switched off", () => {
  it("during a poll keeps and publishes nothing of it, and reads the same messages when it is on again", async () => {
    let slow: ReturnType<typeof deferred<RawMessage[]>> | null = deferred<RawMessage[]>();
    const held = slow;
    const slack = client("me", () => (slow ? slow.promise : Promise.resolve([msg("hello")])));
    const w = await world(slack);
    w.inbox.start();
    await vi.waitFor(() => expect(slack.history).toHaveBeenCalled());
    const said = w.published.length;
    w.inbox.stop();
    slow = null;
    held.resolve([msg("hello")]);
    await w.inbox.settled();
    expect([w.all.rows.size, (await w.states.get("T1"))?.channels, w.published.length]).toEqual([0, {}, said]);
    w.inbox.start();
    await vi.waitFor(() => expect(w.all.rows.size).toBe(1));
    w.inbox.stop();
  });

  it("during triage writes no verdict, runs no action and leaves the item for when it is on again", async () => {
    const answer = deferred<Map<string, TriageAnswer>>();
    const verdict: TriageAnswer = { priority: "P1", category: "question", expectsReply: true, summary: "s", why: "w", draft: null, refs: [], deadline: null };
    let runs = 0;
    const triager = { triage: async () => (++runs === 1 ? answer.promise : new Map([[ITEM, verdict]])) };
    const triaged = vi.fn();
    const w = await world(client("me", async () => [msg("hello?")]), { triager, onTriaged: triaged });
    w.inbox.start();
    await vi.waitFor(() => expect(runs).toBe(1));
    w.inbox.stop();
    answer.resolve(new Map([[ITEM, { ...verdict, category: "compliance_request" }]]));
    await w.inbox.settled();
    expect((await w.store.item(ITEM))?.triage).toBeNull();
    expect(triaged).not.toHaveBeenCalled();
    w.inbox.start();
    await vi.waitFor(async () => expect((await w.store.item(ITEM))?.triage).toMatchObject({ priority: "P1" }));
    expect(runs).toBe(2);
    w.inbox.stop();
  });

  it("during the conversation chain asks nothing further: no relation's action, no draft", async () => {
    const assessed = deferred<never>();
    const apply = vi.fn();
    const drafts = new ConversationDrafts(new MemoryDraftStore(), { expiryHours: () => 24 });
    const draft = vi.fn(async () => "hi");
    let runs = 0;
    const assessor = { assess: async () => (runs++, assessed.promise) };
    const w = await world(client("me", async () => [{ ...msg("<@U-me> hello?") }]), { triager: { triage: async () => new Map() }, assessor, drafter: { draft }, drafts, actions: { apply, undo: async () => {} } });
    w.inbox.start();
    await vi.waitFor(() => expect(runs).toBe(1));
    w.inbox.stop();
    assessed.resolve({ triage: { priority: "P1", category: "request", expectsReply: true, summary: "s", why: "w", draft: null, refs: [], deadline: null, by: "model", triagedAt: "", overridden: false }, classification: { kind: "bug", confidence: 1, by: "model", at: "", records: {}, verdict: "ok" }, verdict: "ok", relation: { type: "new_candidate", target: null, confidence: 1, by: "model", at: "" }, shortlist: [] } as never);
    await w.inbox.settled();
    expect([apply.mock.calls.length, draft.mock.calls.length, (await drafts.allWaiting()).length, (await w.store.item(ITEM))?.triage]).toEqual([0, 0, 0, null]);
  });

  it("an action that began is kept with its item, so it never runs twice", async () => {
    const began = deferred();
    const gate = deferred();
    const apply = vi.fn(async (_row: unknown, relation: Record<string, unknown>) => {
      began.resolve();
      await gate.promise;
      return { relation: { ...relation, applied: { at: "x", bumped: true } } };
    });
    const assess = async () => ({ triage: { priority: "P1", category: "request", expectsReply: true, summary: "s", why: "w", draft: null, refs: [], deadline: null, by: "model", triagedAt: "", overridden: false }, classification: { kind: "bug", confidence: 1, by: "model", at: "", records: {}, verdict: "ok" }, verdict: "ok", relation: { type: "related_to_backlog", target: "b-1", confidence: 1, by: "model", at: "" }, shortlist: [] });
    const w = await world(client("me", async () => [msg("<@U-me> hello?")]), { triager: { triage: async () => new Map() }, assessor: { assess } as never, actions: { apply, undo: async () => {} } as never });
    w.inbox.start();
    await began.promise;
    w.inbox.stop();
    gate.resolve();
    await w.inbox.settled();
    expect((await w.store.item(ITEM))?.conversation?.relation?.applied).toEqual({ at: "x", bumped: true });
    w.inbox.start();
    await new Promise((r) => setTimeout(r, 20));
    w.inbox.stop();
    await w.inbox.settled();
    expect(apply).toHaveBeenCalledTimes(1);
  });

  it("during the digest sends nothing", async () => {
    const opened = deferred<string>();
    const slack = client("me", async () => [], { openDm: () => opened.promise });
    const w = await world(slack, { digest: true });
    const sending = w.inbox.postDigest().catch((e: unknown) => e);
    await vi.waitFor(() => expect(slack.openDm).toHaveBeenCalled());
    w.inbox.stop();
    opened.resolve("D1");
    expect(await sending).toBeInstanceOf(FencedError);
    expect(slack.postMessage).not.toHaveBeenCalled();
  });

  it("while its drafts expire settles no more of them", async () => {
    const drafts = new ConversationDrafts(new MemoryDraftStore(), { expiryHours: () => 1, now: () => new Date(T0 + 2 * HOUR) });
    await drafts.open({ workspace: "T1", thread: ITEM, channel: "C1", threadTs: ROOT, kind: "reply", text: "hi", cardId: null, private: false, records: {} });
    const outcome = vi.fn(async () => {});
    const w = await world(client("me", async () => []), { drafts, truth: { override: async () => {}, outcome } as never });
    const stuck = deferred<never[]>();
    vi.spyOn(drafts, "abandonStuck").mockReturnValue(stuck.promise);
    const expiring = w.inbox.expireDrafts().catch((e: unknown) => e);
    w.inbox.stop();
    stuck.resolve([]);
    expect(await expiring).toBeInstanceOf(FencedError);
    expect(outcome).not.toHaveBeenCalled();
  });
});

describe("a socket's event", () => {
  const event = { type: "message" as const, channel: "C1", ts: ROOT, text: "x" };
  it("just before a stop does not keep the events after the next start from being read", async () => {
    vi.useFakeTimers({ now: T0 });
    const slack = client("me", async () => []);
    const w = await world(slack);
    w.inbox.start();
    await vi.advanceTimersByTimeAsync(10);
    w.inbox.handleSocketEvent(event);
    w.inbox.stop();
    await vi.advanceTimersByTimeAsync(10_000);
    w.inbox.start();
    await vi.advanceTimersByTimeAsync(10);
    const polls = slack.history.mock.calls.length;
    w.inbox.handleSocketEvent(event);
    await vi.advanceTimersByTimeAsync(3_500);
    expect(slack.history.mock.calls.length).toBe(polls + 1);
    w.inbox.stop();
  });

  it("after a stop is dropped, and one that was waiting polls nothing", async () => {
    vi.useFakeTimers({ now: T0 });
    const slack = client("me", async () => []);
    const w = await world(slack);
    w.inbox.start();
    await vi.advanceTimersByTimeAsync(10);
    w.inbox.handleSocketEvent(event);
    w.inbox.stop();
    const polls = slack.history.mock.calls.length;
    w.inbox.handleSocketEvent(event);
    await vi.advanceTimersByTimeAsync(30_000);
    expect(slack.history.mock.calls.length).toBe(polls);
  });
});

describe("a person's reply", () => {
  it("is still sent while the workspace is being switched off: a click does not need the switch", async () => {
    const slack = client("me", async () => [msg("hello?")]);
    const w = await world(slack);
    await w.inbox.pollOnce(true);
    const reply = w.inbox.reply(ITEM, "on it", TAP);
    w.inbox.stop();
    await reply;
    expect(slack.postMessage).toHaveBeenCalledWith("C1", "on it", ROOT);
  });

  it("does not go out with a token that was replaced after the click, the old one or the new one", async () => {
    const who = deferred<{ id: string; name: string; team: { id: string; name: string; url: null } }>();
    const me = { id: "U-old", name: "old", team: { id: "T1", name: "Acme", url: null } };
    const old = client("old", async () => [msg("hello?")]);
    const w = await world(old);
    await w.inbox.pollOnce(true);
    w.inbox.renewed();
    old.me.mockReturnValue(who.promise);
    const reply = w.inbox.reply(ITEM, "on it", TAP).catch((e: unknown) => e);
    await vi.waitFor(() => expect(old.me).toHaveBeenCalledTimes(2));
    const next = client("new", async () => []);
    w.rotate(next);
    who.resolve(me);
    expect(await reply).toBeInstanceOf(FencedError);
    expect([old.postMessage.mock.calls.length, next.postMessage.mock.calls.length]).toEqual([0, 0]);
    expect((await w.store.item(ITEM))?.doneAt).toBeNull();
  });

  it("that is on its way when the token is replaced is recorded: it was sent", async () => {
    const sent = deferred<string>();
    const old = client("old", async () => [msg("hello?")], { postMessage: () => sent.promise });
    const w = await world(old);
    await w.inbox.pollOnce(true);
    const reply = w.inbox.reply(ITEM, "on it", TAP);
    await vi.waitFor(() => expect(old.postMessage).toHaveBeenCalled());
    w.rotate(client("new", async () => []));
    sent.resolve("9.9");
    expect((await reply).youReplied).toBe(true);
    expect((await w.store.item(ITEM))?.repliedAt).not.toBeNull();
  });
});

describe("settled", () => {
  it("waits for the poll and the triage that were under way, whatever was started since", async () => {
    const slow = deferred<RawMessage[]>();
    const old = client("old", () => slow.promise);
    const w = await world(old);
    void w.inbox.pollOnce(true);
    await vi.waitFor(() => expect(old.history).toHaveBeenCalled());
    w.rotate(client("new", async () => []));
    await w.inbox.pollOnce(true);
    let done = false;
    const settled = w.inbox.settled().then(() => void (done = true));
    await new Promise((r) => setTimeout(r, 10));
    expect(done).toBe(false);
    slow.resolve([]);
    await settled;
  });
});
