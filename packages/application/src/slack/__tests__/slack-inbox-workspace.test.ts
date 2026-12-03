// One workspace's inbox: its ids, its cursor across a restart and an outage, its own rules, what it learns, the thread read and the undo.
import { DEFAULT_SLACK_SETTINGS } from "@hardness/contracts";
import { afterEach, describe, expect, it, vi } from "vitest";

import { rulesOf } from "@hardness/domain/slack";
import { MemorySlackStore, MemorySlackWorkspaces, fakeSlack } from "@hardness/testing/slack";
import { ConversationDrafts, MemoryDraftStore, draftHash } from "../conversation-drafts.ts";
import { NoCheckoutError } from "@application/github/pr-tasks.ts";
import { BadTaskRepoError, NothingToUndoError, SentNotRecordedError, SlackInbox, type SlackInboxOptions } from "../slack-inbox.ts";
import { type RawMessage, type SearchHit, SlackError, SlackUnknownError } from "../slack.ts";
import { tapOf } from "../slack-send.ts";

const HOUR = 3_600_000;
const T0 = new Date("2026-11-02T12:00:00Z").getTime();
const tsAt = (ms: number): string => (ms / 1000).toFixed(6);
const TAP = tapOf("test");
const msg = (at: number, over: Partial<RawMessage> = {}): RawMessage => ({ ts: tsAt(at), user: "U2", botId: null, text: "look", subtype: null, threadTs: null, replyCount: 0, latestReply: null, ...over });
afterEach(() => vi.restoreAllMocks());

/** A Slack that answers history and search by `oldest`, as Slack does, a hundred at a time from the oldest. */
function world(team = "T1", shared: { store?: MemorySlackStore; states?: MemorySlackWorkspaces } = {}) {
  const clock = { ms: T0 };
  const down = { on: false, word: "Slack rate limit on conversations.history: retry after 60s" };
  const messages: Record<string, RawMessage[]> = { C1: [] };
  const threads: Record<string, RawMessage[]> = {};
  const hits: SearchHit[] = [];
  const guard = () => {
    if (down.on) throw new Error(down.word);
  };
  const slack = fakeSlack({
    me: async () => (guard(), { id: "U1", name: "higor", team: { id: team, name: team, url: `https://${team.toLowerCase()}.slack.com/` } }),
    searchMentions: async (_u, oldest) => (guard(), { hits: hits.filter((h) => Number(h.ts) > Number(oldest)), nextCursor: null }),
    conversations: async (types) => (guard(), types.includes("im") ? [] : Object.keys(messages).map((id) => ({ id, name: "eng", kind: "channel" as const }))),
    history: async (channel, oldest, limit) => (guard(), (messages[channel] ?? []).filter((m) => Number(m.ts) > Number(oldest)).sort((a, b) => Number(a.ts) - Number(b.ts)).slice(0, limit)),
    replies: async () => [],
    thread: async (channel, ts) => (guard(), { messages: threads[`${channel}:${ts}`] ?? [], more: false }),
    usergroups: async () => [],
    userInfo: async (id) => ({ id, name: id === "U1" ? "higor" : "marta", isBot: false }),
    channelInfo: async (id) => ({ id, name: "eng", kind: id.startsWith("D") ? ("dm" as const) : ("channel" as const) }),
    permalink: async () => "https://x/p",
    postMessage: async () => "9.9",
    mark: async () => {},
    openDm: async () => "D1",
  });
  const all = shared.store ?? new MemorySlackStore();
  const store = new MemorySlackStore(team, all);
  const states = shared.states ?? new MemorySlackWorkspaces();
  const settings = { value: { ...DEFAULT_SLACK_SETTINGS } };
  const build = (over: Partial<SlackInboxOptions> = {}) =>
    new SlackInbox({
      slack, triager: null, store, intervalMs: 60_000, publish: () => {}, findTask: async () => null, linkPr: () => null,
      createTask: async () => ({}) as never, markRead: false, rulesPath: "/never-read.md", socketToken: null, now: () => new Date(clock.ms),
      files: { read: async () => { throw new Error("the old rules file was read"); }, write: async () => { throw new Error("the old rules file was written"); } },
      workspace: { id: team, states, rules: async () => rulesOf(settings.value, team, await states.learned(team)) },
      ...over,
    });
  return { slack, store, all, states, clock, down, messages, threads, hits, settings, build, know: () => states.known({ teamId: team, teamName: team, url: null, userId: "U1", userName: "higor" }, "c", tsAt(T0 - 24 * HOUR)) };
}

const watchC1 = (store: MemorySlackStore) => store.addWatch({ kind: "channel", value: "C1", label: "#eng", channels: [], priority: null });

describe("ids", () => {
  it("carry the workspace, so the same channel id on two workspaces is two items", async () => {
    const all = new MemorySlackStore();
    const states = new MemorySlackWorkspaces();
    for (const team of ["T1", "T2"]) {
      const w = world(team, { store: all, states });
      await w.know();
      await watchC1(w.store);
      w.messages.C1 = [msg(T0 - HOUR, { text: `from ${team}` })];
      await w.build().pollOnce();
    }
    expect([...all.rows.values()].map((r) => [r.id, r.workspace, r.text]).sort()).toEqual([
      [`T1:C1:${tsAt(T0 - HOUR)}`, "T1", "from T1"],
      [`T2:C1:${tsAt(T0 - HOUR)}`, "T2", "from T2"],
    ]);
  });

  it("answers in the thread of the item's own root", async () => {
    const w = world();
    await w.know();
    await watchC1(w.store);
    w.messages.C1 = [msg(T0 - HOUR)];
    const inbox = w.build();
    await inbox.pollOnce();
    await inbox.reply(`T1:C1:${tsAt(T0 - HOUR)}`, "on it", TAP);
    expect(w.slack.postMessage).toHaveBeenCalledWith("C1", "on it", tsAt(T0 - HOUR));
  });
});

describe("a workspace that fails for hours", () => {
  it("catches up from its own cursor without skipping, across a restart, with another workspace far ahead", async () => {
    const all = new MemorySlackStore();
    const states = new MemorySlackWorkspaces();
    const w = world("T1", { store: all, states });
    await w.know();
    await watchC1(w.store);
    w.messages.C1 = [msg(T0 - HOUR)];
    await w.build().pollOnce();

    // T1 fails for 40 hours while messages arrive; another workspace reads on and stores much newer items.
    w.down.on = true;
    vi.spyOn(console, "warn").mockImplementation(() => {});
    for (let h = 1; h <= 40; h++) w.messages.C1.push(msg(T0 + h * HOUR));
    const two = world("T2", { store: all, states });
    await two.know();
    await watchC1(two.store);
    two.clock.ms = T0 + 41 * HOUR;
    two.messages.C1 = [msg(T0 + 41 * HOUR - 1000)];
    await two.build().pollOnce();

    w.clock.ms = T0 + 20 * HOUR;
    const failing = w.build();
    await failing.pollOnce(true);
    expect(failing.snapshot.error).toMatch(/rate limit/i);
    expect(failing.snapshot.items.length).toBe(1);

    // The machine restarts and Slack answers again: every message of those hours is there.
    w.clock.ms = T0 + 41 * HOUR;
    w.down.on = false;
    const after = w.build();
    await after.pollOnce(true);
    expect((await w.store.items(new Date(0))).length).toBe(41);
    expect(after.snapshot.error).toBeNull();
  });

  it("that failed from its very first poll skips nothing after it", async () => {
    const w = world();
    await w.know();
    await watchC1(w.store);
    vi.spyOn(console, "warn").mockImplementation(() => {});
    w.down.on = true;
    await w.build().pollOnce(true);
    w.messages.C1 = [msg(T0 + HOUR), msg(T0 + 50 * HOUR)];
    w.clock.ms = T0 + 60 * HOUR;
    w.down.on = false;
    await w.build().pollOnce(true);
    expect((await w.store.items(new Date(0))).length).toBe(2);
  });

  it("reads a channel that filled up meanwhile to its end", async () => {
    const w = world();
    await w.know();
    await watchC1(w.store);
    w.messages.C1 = Array.from({ length: 250 }, (_, i) => msg(T0 - 5 * HOUR + i * 1000));
    await w.build().pollOnce();
    expect(w.all.rows.size).toBe(250);
  });

  it("keeps its cursor where it was when a poll fails midway", async () => {
    const w = world();
    await w.know();
    await watchC1(w.store);
    w.messages.C1 = [msg(T0 - HOUR)];
    vi.spyOn(console, "warn").mockImplementation(() => {});
    w.slack.channelInfo.mockRejectedValue(new Error("x"));
    vi.spyOn(w.store, "save").mockRejectedValueOnce(new Error("db down"));
    const inbox = w.build();
    await inbox.pollOnce();
    expect((await w.states.get("T1"))?.channels).toEqual({});
    await inbox.pollOnce();
    expect((await w.states.get("T1"))?.channels).toEqual({ C1: tsAt(T0 - HOUR) });
  });
});

describe("whose token it is", () => {
  it("stops when the token answers for another workspace, and reads nothing", async () => {
    const w = world();
    await w.know();
    vi.spyOn(console, "warn").mockImplementation(() => {});
    w.slack.me.mockResolvedValue({ id: "U9", name: "other", team: { id: "T9", name: "Other", url: null } });
    const inbox = w.build();
    await inbox.pollOnce();
    expect(inbox.snapshot.error).toMatch(/another workspace/);
    expect(w.slack.history).not.toHaveBeenCalled();
    await expect(inbox.reply("T1:C1:1.0", "x", TAP)).rejects.toThrow();
    expect(w.slack.postMessage).not.toHaveBeenCalled();
  });
});

describe("the settings' rules", () => {
  it("are the workspace's own, and the old file is neither read nor written", async () => {
    const w = world();
    await w.know();
    await watchC1(w.store);
    w.settings.value = { ...DEFAULT_SLACK_SETTINGS, workspaces: { T1: { muted: ["#eng"] } } };
    w.messages.C1 = [msg(T0 - HOUR)];
    const inbox = w.build();
    await inbox.pollOnce();
    expect(w.all.rows.size).toBe(0);
    w.settings.value = { ...DEFAULT_SLACK_SETTINGS, replyClocks: { P0: 42 } };
    await inbox.pollOnce();
    expect(inbox.snapshot.sla.P0).toBe(42);
  });

  it("mark read in Slack on Done only where the settings say so", async () => {
    const w = world();
    await w.know();
    await watchC1(w.store);
    w.messages.C1 = [msg(T0 - HOUR), msg(T0 - 2 * HOUR)];
    const inbox = w.build();
    await inbox.pollOnce();
    await inbox.patch(`T1:C1:${tsAt(T0 - HOUR)}`, { done: true }, TAP);
    expect(w.slack.mark).not.toHaveBeenCalled();
    w.settings.value = { ...DEFAULT_SLACK_SETTINGS, markRead: true };
    await inbox.patch(`T1:C1:${tsAt(T0 - 2 * HOUR)}`, { done: true }, TAP);
    expect(w.slack.mark).toHaveBeenCalledTimes(1);
  });
});

describe("undo", () => {
  const item = `T1:C1:${tsAt(T0 - HOUR)}`;
  async function ready() {
    const w = world();
    await w.know();
    await watchC1(w.store);
    w.messages.C1 = [msg(T0 - HOUR)];
    const inbox = w.build();
    await inbox.pollOnce();
    return { ...w, inbox };
  }

  it("takes back a Done, and what it taught, once", async () => {
    const w = await ready();
    await w.inbox.patch(item, { done: true }, TAP);
    expect(await w.states.learned("T1")).toMatchObject({ C1: { direction: "lowered", n: 1 } });
    const back = await w.inbox.undo(item);
    expect([back.doneAt, back.split]).toEqual([null, "fyi"]);
    expect(await w.states.learned("T1")).toEqual({});
    await expect(w.inbox.undo(item)).rejects.toThrow(NothingToUndoError);
  });

  it("takes back a Done on a snoozed item to the snooze it had", async () => {
    const w = await ready();
    const until = new Date(T0 + 5 * HOUR).toISOString();
    await w.inbox.patch(item, { snoozedUntil: until }, TAP);
    await w.inbox.patch(item, { done: true }, TAP);
    expect((await w.inbox.undo(item)).snoozedUntil).toBe(until);
  });

  it("takes back a snooze", async () => {
    const w = await ready();
    await w.inbox.patch(item, { snoozedUntil: new Date(T0 + HOUR).toISOString() }, TAP);
    expect((await w.inbox.undo(item)).snoozedUntil).toBeNull();
  });

  it("never takes back a reply: it is sent", async () => {
    const w = await ready();
    await w.inbox.reply(item, "ok", TAP);
    await expect(w.inbox.undo(item)).rejects.toThrow(NothingToUndoError);
  });

  it("never reaches the wire", async () => {
    const w = await ready();
    expect(await w.inbox.patch(item, { done: true }, TAP)).not.toHaveProperty("undo");
  });
});

describe("the thread", () => {
  const item = `T1:C1:${tsAt(T0 - HOUR)}`;
  async function ready() {
    const w = world();
    await w.know();
    await watchC1(w.store);
    w.messages.C1 = [msg(T0 - HOUR, { text: "look <@U1>" })];
    const inbox = w.build();
    await inbox.pollOnce();
    return { ...w, inbox };
  }

  it("is read from Slack, root first, plain, with secrets cut, and stored nowhere", async () => {
    const w = await ready();
    const before = JSON.stringify([...w.all.rows.values()]);
    w.threads[`C1:${tsAt(T0 - HOUR)}`] = [msg(T0 - HOUR, { text: "look <@U1>" }), msg(T0 - 1000, { user: "U1", text: "the token is xoxb-1234567890-abcdefghijkl", threadTs: tsAt(T0 - HOUR) })];
    const thread = await w.inbox.thread(item);
    expect(thread).toMatchObject({ id: item, workspace: "T1", threadTs: tsAt(T0 - HOUR), truncated: false, error: null });
    expect(thread.messages.map((m) => [m.author.name, m.mine])).toEqual([["marta", false], ["higor", true]]);
    expect(thread.messages[0]!.text).toBe("look @higor");
    expect(thread.messages[0]!.runs).toEqual([{ text: "look " }, { text: "@higor", user: "U1" }]);
    // A message that held a secret keeps no formatting: a token split by a mark or an address must not come back through a run.
    expect(thread.messages[1]!.runs).toEqual([{ text: thread.messages[1]!.text }]);
    expect(thread.messages[1]!.text).not.toContain("xoxb-1234567890");
    expect(JSON.stringify([...w.all.rows.values()])).toBe(before);
  });

  it("is what was stored, with the error, when Slack does not answer", async () => {
    const w = await ready();
    w.down.on = true;
    const thread = await w.inbox.thread(item);
    expect(thread.error).toMatch(/rate limit/i);
    expect(thread.messages.map((m) => [m.text, m.runs])).toEqual([["look @higor", [{ text: "look @higor" }]]]);
  });

  it("keeps the first and the latest messages of a long one", async () => {
    const w = await ready();
    w.threads[`C1:${tsAt(T0 - HOUR)}`] = Array.from({ length: 300 }, (_, i) => msg(T0 - HOUR + i, { text: `m${i}` }));
    const thread = await w.inbox.thread(item);
    expect(thread.truncated).toBe(true);
    expect([thread.messages.length, thread.messages[0]!.text, thread.messages.at(-1)!.text]).toEqual([200, "m0", "m299"]);
  });
});

describe("an item on the wire", () => {
  const item = `T1:C1:${tsAt(T0 - HOUR)}`;
  async function ready(over: Partial<SlackInboxOptions> = {}) {
    const w = world();
    await w.know();
    await watchC1(w.store);
    w.messages.C1 = [msg(T0 - HOUR)];
    const inbox = w.build(over);
    await inbox.pollOnce();
    return { ...w, inbox };
  }
  const may = (i: { actions?: { id: string; reason: string | null }[] }, id: string) => i.actions!.find((a) => a.id === id)!.reason;

  it("says whether its author is a VIP, by the rules of all and of its workspace, as the settings say now", async () => {
    const w = await ready();
    expect(w.inbox.snapshot.items[0]!.vip).toBe(false);
    for (const value of [{ vips: ["@marta"] }, { workspaces: { T1: { vips: ["U2"] } } }]) {
      w.settings.value = { ...DEFAULT_SLACK_SETTINGS, ...value };
      await w.inbox.show();
      expect(w.inbox.snapshot.items[0]!.vip).toBe(true);
    }
    w.settings.value = { ...DEFAULT_SLACK_SETTINGS, workspaces: { T2: { vips: ["U2"] } } };
    await w.inbox.show();
    expect(w.inbox.snapshot.items[0]!.vip).toBe(false);
  });

  it("carries its actions, and they follow what is done to it", async () => {
    const published: unknown[] = [];
    const w = await ready({ publish: (s) => void published.push(s) });
    expect([may(w.inbox.snapshot.items[0]!, "done"), may(w.inbox.snapshot.items[0]!, "undo")]).toEqual([null, "nothing to undo"]);
    const done = await w.inbox.patch(item, { done: true }, TAP);
    expect([may(done, "done"), may(done, "reopen"), may(done, "undo")]).toEqual(["already done", null, null]);
    expect(may(await w.inbox.undo(item), "undo")).toBe("nothing to undo");
  });

  it("cannot be answered where the workspace cannot send, and is published again when that changes", async () => {
    let why: string | null = "no token for this workspace";
    const published: unknown[] = [];
    const w = await ready({ canSend: () => why, publish: (s) => void published.push(s) });
    expect(may(w.inbox.snapshot.items[0]!, "reply")).toBe("no token for this workspace");
    const before = published.length;
    why = null;
    await w.inbox.show();
    expect([may(w.inbox.snapshot.items[0]!, "reply"), published.length]).toEqual([null, before + 1]);
  });

  it("turns waiting on them by the clock alone, its nudge with it", async () => {
    const w = await ready();
    const row = (await w.store.item(item))!;
    await w.store.save([{ ...row, youReplied: true }]);
    await w.inbox.show();
    expect(may(w.inbox.snapshot.items[0]!, "nudge")).toBe("only while waiting on them");
    w.clock.ms += 25 * HOUR;
    w.inbox.tick();
    expect(may(w.inbox.snapshot.items[0]!, "nudge")).toBeNull();
  });
});

describe("a ticket from an item", () => {
  const item = `T1:C1:${tsAt(T0 - HOUR)}`;
  async function ready() {
    const w = world();
    await w.know();
    await watchC1(w.store);
    w.messages.C1 = [msg(T0 - HOUR)];
    const made: Array<{ repoPath?: string | null }> = [];
    const asked: string[] = [];
    const inbox = w.build({ createTask: async (input) => (made.push(input), { id: "t" }) as never, resolveRepo: async (slug) => (asked.push(slug), slug === "acme/app" ? "/r/app" : null) });
    await inbox.pollOnce();
    return { inbox, made, asked };
  }
  it("takes the repository by owner and name, with or without its host", async () => {
    for (const repo of ["acme/app", "github.com/acme/app"]) {
      const w = await ready();
      await w.inbox.toTask(item, { repo }, TAP);
      expect([w.made[0]!.repoPath, w.asked]).toEqual(["/r/app", ["acme/app"]]);
    }
  });
  it("makes none for a repository with no checkout here, nor when both forms are given", async () => {
    const w = await ready();
    await expect(w.inbox.toTask(item, { repo: "acme/other" }, TAP)).rejects.toThrow(NoCheckoutError);
    await expect(w.inbox.toTask(item, { repo: "acme/app", repoPath: "/r/app" }, TAP)).rejects.toThrow(BadTaskRepoError);
    expect(w.made).toEqual([]);
  });
  it("keeps the path form as it was", async () => {
    const w = await ready();
    await w.inbox.toTask(item, { repoPath: "/r/other" }, TAP);
    expect(w.made[0]!.repoPath).toBe("/r/other");
  });
});

describe("a reply that fails", () => {
  const item = `T1:C1:${tsAt(T0 - HOUR)}`;
  async function ready() {
    const w = world();
    await w.know();
    await watchC1(w.store);
    w.messages.C1 = [msg(T0 - HOUR)];
    const inbox = w.build();
    await inbox.pollOnce();
    return { ...w, inbox };
  }
  it("says that Slack refused it when Slack did", async () => {
    const w = await ready();
    w.slack.postMessage.mockRejectedValue(new SlackError("chat.postMessage: channel_not_found"));
    const error = await w.inbox.reply(item, "x", TAP).catch((e: unknown) => e);
    expect(error).toBeInstanceOf(SlackError);
    expect(error).not.toBeInstanceOf(SlackUnknownError);
  });
  it.each([
    ["it timed out", Object.assign(new Error("timed out"), { name: "TimeoutError" })],
    ["the connection broke", Object.assign(new TypeError("fetch failed"), { cause: { code: "ECONNRESET" } })],
    ["Slack failed while it sent", new SlackError("chat.postMessage answered HTTP 502", true)],
  ])("says that it may have gone out when %s", async (_why, thrown) => {
    const w = await ready();
    w.slack.postMessage.mockRejectedValue(thrown);
    await expect(w.inbox.reply(item, "x", TAP)).rejects.toThrow(SlackUnknownError);
  });
  it("says Slack was not reached when nothing left the machine", async () => {
    const w = await ready();
    w.slack.postMessage.mockRejectedValue(Object.assign(new TypeError("fetch failed"), { cause: { code: "ENOTFOUND" } }));
    const error = await w.inbox.reply(item, "x", TAP).catch((e: unknown) => e);
    expect([error instanceof SlackError, error instanceof SlackUnknownError]).toEqual([true, false]);
  });
  it("says that it was sent when only the record of it failed", async () => {
    const w = await ready();
    vi.spyOn(w.store, "save").mockRejectedValue(new Error("db down"));
    await expect(w.inbox.reply(item, "x", TAP)).rejects.toThrow(SentNotRecordedError);
    expect(w.slack.postMessage).toHaveBeenCalledTimes(1);
  });
});

describe("a send that timed out", () => {
  it("may have gone out: its draft is not offered again", async () => {
    const w = world();
    await w.know();
    await watchC1(w.store);
    w.messages.C1 = [msg(T0 - HOUR)];
    const drafts = new ConversationDrafts(new MemoryDraftStore(), { expiryHours: () => 24, now: () => new Date(w.clock.ms) });
    const inbox = w.build({ drafts });
    await inbox.pollOnce();
    const item = `T1:C1:${tsAt(T0 - HOUR)}`;
    const draft = await drafts.open({ workspace: "T1", thread: item, channel: "C1", threadTs: tsAt(T0 - HOUR), kind: "reply", text: "On it.", cardId: null, private: false, records: {} });
    w.slack.postMessage.mockRejectedValue(Object.assign(new Error("timed out"), { name: "TimeoutError" }));
    await expect(inbox.reply(item, "On it.", TAP, false, { id: draft.id, hash: draftHash("On it.") })).rejects.toThrow(SlackUnknownError);
    expect((await drafts.get(draft.id))?.status).toBe("posting");
    w.clock.ms += 10 * 60_000;
    await inbox.expireDrafts();
    expect((await drafts.get(draft.id))?.status).toBe("unknown");
  });
});

describe("drafts of another workspace", () => {
  it("are not expired, and not settled, by this one's clock", async () => {
    const w = world();
    await w.know();
    const drafts = new ConversationDrafts(new MemoryDraftStore(), { expiryHours: () => 1, now: () => new Date(w.clock.ms) });
    const outcomes: string[] = [];
    for (const team of ["T1", "T2"]) await drafts.open({ workspace: team, thread: `${team}:C1:1.0`, channel: "C1", threadTs: "1.0", kind: "reply", text: "hi", cardId: null, private: false, records: {} });
    const inbox = w.build({ drafts, truth: { override: async () => {}, outcome: async (o: { thread: string }) => void outcomes.push(o.thread) } as never });
    w.clock.ms += 2 * HOUR;
    await inbox.expireDrafts();
    expect(outcomes).toEqual(["T1:C1:1.0"]);
    expect((await drafts.allWaiting()).map((d) => d.thread)).toEqual(["T2:C1:1.0"]);
  });
});

describe("started again", () => {
  it("polls after a stop, one loop at a time", async () => {
    vi.useFakeTimers({ now: T0 });
    try {
      const w = world();
      await w.know();
      const inbox = w.build();
      const polls = vi.spyOn(inbox, "pollOnce");
      inbox.start();
      inbox.stop();
      inbox.start();
      await vi.advanceTimersByTimeAsync(10);
      const started = polls.mock.calls.length;
      await vi.advanceTimersByTimeAsync(60_000);
      expect(polls.mock.calls.length).toBe(started + 1);
      inbox.stop();
      await vi.advanceTimersByTimeAsync(180_000);
      expect(polls.mock.calls.length).toBe(started + 1);
    } finally {
      vi.useRealTimers();
    }
  });
});
