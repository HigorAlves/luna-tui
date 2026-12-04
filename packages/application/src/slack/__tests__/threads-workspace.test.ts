// A card's Slack updates go to the workspace it came from, or nowhere. No database: the pipeline is a fake.
import { afterEach, describe, expect, it, vi } from "vitest";

import type { EventRow, TaskRow } from "@hardness/domain/tasks";
import type { SlackItemRow } from "@hardness/domain/slack";
import { fakeGitHub } from "@hardness/testing/github";
import { MemorySlackStore, fakeSlack } from "@hardness/testing/slack";
import { ConversationDrafts, MemoryDraftStore } from "../conversation-drafts.ts";
import { SlackSender } from "../slack-send.ts";
import { ThreadReplies, type SlackOptions } from "../threads.ts";

afterEach(() => vi.restoreAllMocks());

const item = (team: string | null, over: Partial<SlackItemRow> = {}): SlackItemRow => ({
  id: team ? `${team}:C1:17.5` : "C1:17.5", ...(team ? { workspace: team } : {}), kind: "mention", channel: { id: "C1", name: "eng", kind: "channel" }, author: { id: "U2", name: "marta", isBot: false }, text: "x", threadTs: null, context: [], permalink: "",
  ts: "2026-10-28T10:00:00.000Z", slackTs: "17.9", matched: [], count: 1, replies: 0, youReplied: false, seenAt: null, doneAt: null, snoozedUntil: null, reopenedAt: null, triage: null, linked: { pr: null, taskId: "t1" }, arrivedAt: "2026-10-28T10:00:00.000Z", repliedAt: null, ...over,
});

function world(options: { source?: object | null; items?: SlackItemRow[]; configured?: string[]; on?: boolean; auto?: boolean; bot?: SlackOptions | null; links?: Record<string, string>; events?: EventRow[] }) {
  const task = { id: "t1", title: "Checkout", repoPath: "/r/a", source: options.source === undefined ? { kind: "slack", channel: "C1", ts: "17.9", permalink: "", workspace: "T1" } : options.source, card: { links: options.links ?? {} } } as unknown as TaskRow;
  const recorded: Array<[string, Record<string, unknown>]> = [];
  const configured = options.configured ?? ["T1", "T2"];
  const ports = new Map(configured.map((team) => [team, fakeSlack({ postMessage: async () => "9.9" })]));
  const senders = new Map([...ports].map(([team, port]) => [team, new SlackSender(port)]));
  const store = new MemorySlackStore();
  for (const row of options.items ?? [item("T1")]) store.rows.set(row.id, row);
  const drafts = new ConversationDrafts(new MemoryDraftStore(), { expiryHours: () => 24 });
  const replies = new ThreadReplies({
    pipeline: { get: async () => task, events: async () => options.events ?? [], record: async (_id: string, kind: string, payload: Record<string, unknown>) => void recorded.push([kind, payload]) } as never,
    enabled: true,
    github: fakeGitHub({}),
    store,
    drafts,
    autoOf: () => options.auto ?? true,
    claimedBy: () => "/r/a",
    slackOn: () => options.on ?? true,
    senderFor: (workspace) => (workspace === null ? (configured.length === 1 ? senders.get(configured[0]!)! : null) : (senders.get(workspace) ?? null)),
    slack: () => options.bot ?? null,
  });
  const posts = () => Object.fromEntries([...ports].map(([team, port]) => [team, port.calls.filter((c) => c[0] === "postMessage").map((c) => c.slice(1))]));
  return { replies, posts, recorded, drafts };
}
const event = (kind: string, payload: Record<string, unknown>): EventRow => ({ id: "e", taskId: "t1", kind, payload, stageRunId: null, createdAt: new Date() }) as unknown as EventRow;
const questions = event("task.questions", { body: "Which export?", by: "machine" });
const tapped = event("task.questions", { body: "Which export?", by: "person" });
const shipped = event("task.shipped", { title: "Checkout", prUrl: "https://github.com/o/a/pull/4", number: 4, mergedSha: null, by: "machine", format: null, howToVerify: null, media: [] });

describe("a card from one workspace", () => {
  it("is answered in that workspace, in the thread it came from", async () => {
    const w = world({});
    await w.replies.handle(questions);
    expect(w.posts()).toEqual({ T1: [["C1", "Which export?", "17.5"]], T2: [] });
  });

  it("is answered nowhere when its workspace is no longer configured", async () => {
    const w = world({ configured: ["T2"] });
    await w.replies.handle(tapped);
    await w.replies.handle(shipped);
    expect(w.posts()).toEqual({ T2: [] });
    expect(w.recorded.map(([kind, p]) => [kind, p.reason])).toContainEqual(["conversation.undeliverable", "workspace_required"]);
  });

  it("that names none is answered by the only workspace, and by nobody with several", async () => {
    const source = { kind: "slack", channel: "C1", ts: "17.9", permalink: "" };
    const one = world({ source, items: [item(null)], configured: ["T1"] });
    await one.replies.handle(tapped);
    expect(one.posts()).toEqual({ T1: [["C1", "Which export?", "17.5"]] });
    const several = world({ source, items: [item(null)] });
    await several.replies.handle(tapped);
    expect(several.posts()).toEqual({ T1: [], T2: [] });
  });
});

describe("a ticket made from a Slack item by the new contract (source `luna`)", () => {
  it("follows the rules of the thread it came from", async () => {
    const w = world({ source: { kind: "luna", by: "person" } });
    await w.replies.handle(shipped);
    expect(w.posts().T1).toEqual([["C1", expect.stringContaining("pull/4"), "17.5"]]);
  });
  it("with no thread says nothing in Slack", async () => {
    const w = world({ source: { kind: "luna", by: "person" }, items: [] });
    await w.replies.handle(questions);
    await w.replies.handle(shipped);
    expect(w.posts()).toEqual({ T1: [], T2: [] });
    expect(w.recorded).toEqual([]);
  });
});

describe("an old notch row", () => {
  it("still gets nothing, tap or not", async () => {
    const w = world({ source: { kind: "notch", ref: "LUNA-1", id: "x" } });
    for (const e of [questions, tapped, shipped, event("transition", { from: "draft", to: "triage", event: "start" })]) await w.replies.handle(e);
    expect(w.posts()).toEqual({ T1: [], T2: [] });
    expect(await w.drafts.allWaiting()).toEqual([]);
  });
});

describe("the area switched off", () => {
  it("posts nothing by itself, and still sends what a person tapped", async () => {
    const w = world({ on: false });
    await w.replies.handle(shipped);
    expect(w.posts().T1).toEqual([]);
    expect((await w.drafts.allWaiting()).map((d) => [d.kind, d.workspace])).toEqual([["shipped", "T1"]]);
    await w.replies.handle(tapped);
    expect(w.posts().T1).toEqual([["C1", "Which export?", "17.5"]]);
  });
});

describe("a thread attached to a card", () => {
  it("gets its shipped draft by its own workspace", async () => {
    const other = item("T2", { linked: { pr: null, taskId: null } });
    const w = world({ auto: false, items: [item("T1"), other], links: { "slack:T2:C1:17.5": "https://b.slack.com/x" } });
    await w.replies.handle(shipped);
    expect((await w.drafts.allWaiting()).map((d) => d.thread).sort()).toEqual(["T1:C1:17.5", "T2:C1:17.5"]);
  });
  it("attached before several workspaces is found while one workspace has it", async () => {
    const w = world({ auto: false, source: null, items: [item("T1", { linked: { pr: null, taskId: null } })], links: { "slack:C1:17.5": "" } });
    await w.replies.handle(shipped);
    expect((await w.drafts.allWaiting()).map((d) => d.thread)).toEqual(["T1:C1:17.5"]);
  });
});

describe("the bot's own thread", () => {
  const bot = (over: Partial<SlackOptions> = {}): SlackOptions & { sent: unknown[] } => {
    const sent: unknown[] = [];
    return { token: "xoxb-test", channel: "C7", workspace: "T1", sent, fetch: (async (_u: string, init: { body: string }) => (sent.push(JSON.parse(init.body)), { json: async () => ({ ok: true, ts: "1.1" }) })) as unknown as typeof fetch, ...over };
  };
  const opened = (payload: object) => [event("thread.opened", { kind: "slack", channel: "C7", ts: "1.1", workspace: "T1", ...payload })];
  const closed = event("transition", { from: "awaiting_ship", to: "closed" });

  it("is opened with the workspace on its record", async () => {
    const b = bot();
    const w = world({ source: { kind: "github", repo: "o/a", number: 1, url: "" }, bot: b });
    await w.replies.handle(event("transition", { from: "draft", to: "triage", event: "start" }));
    expect(w.recorded).toContainEqual(["thread.opened", { kind: "slack", channel: "C7", ts: "1.1", workspace: "T1" }]);
  });
  it("is continued where it was opened, and not where the settings point since", async () => {
    const same = bot();
    await world({ source: null, bot: same, events: opened({}) }).replies.handle(closed);
    expect(same.sent).toEqual([{ channel: "C7", thread_ts: "1.1", text: "Closed." }]);
    for (const moved of [{ channel: "C8" }, { workspace: "T2" }]) {
      const b = bot(moved);
      await world({ source: null, bot: b, events: opened({}) }).replies.handle(closed);
      expect(b.sent).toEqual([]);
    }
  });
});
