// The Slack routes with several workspaces: what names one, what is refused, the thread, the undo and the keys of a send. No database.
import { describe, expect, it, vi } from "vitest";
import type { SlackItem, SlackThread } from "@hardness/contracts";

import { Pipeline } from "../../application/pipeline.ts";
import { UnknownWorkspaceError, WorkspaceMismatchError, WorkspaceRequiredError } from "../../application/slack-hub.ts";
import { FencedError } from "../../application/fence.ts";
import { NoCheckoutError } from "../../application/pr-tasks.ts";
import { BadTaskRepoError, NothingToUndoError, SentNotRecordedError, type SlackInboxPort } from "../../application/slack-inbox.ts";
import { SlackError, SlackUnknownError } from "../../application/slack.ts";
import { StubStages } from "../../application/stages/stubs.ts";
import { DEFAULT_POLICY } from "../../domain/policy.ts";
import { createApp } from "./app.ts";
import { Bus } from "./bus.ts";
import type { SlackIdempotency } from "./routes/slack.routes.ts";

const item = (workspace: string): SlackItem => ({
  id: `${workspace}:C1:17.5`, workspace, kind: "mention", channel: { id: "C1", name: "eng", kind: "channel" }, author: { id: "U2", name: "marta", isBot: false }, text: "can you?", threadTs: null, context: [], permalink: "", ts: "2026-10-28T10:00:00Z", matched: ["me"], count: 1, replies: 0,
  youReplied: false, seenAt: null, doneAt: null, snoozedUntil: null, reopenedAt: null, dueAt: null, overdue: false, triage: null, split: "fyi", linked: { pr: null, taskId: null },
});
const thread: SlackThread = { id: "T1:C1:17.5", workspace: "T1", channel: item("T1").channel, threadTs: "17.5", messages: [{ ts: "17.5", at: "2026-10-28T10:00:00Z", author: item("T1").author, text: "can you?", runs: [{ text: "can " }, { text: "you?", style: ["bold"] }], files: [], editedAt: null, mine: false }], truncated: false, error: null };
const sla = { P0: 600, P1: 1800, P2: 3600, P3: 3600 };
const workspaces = [{ id: "T1", name: "Acme", credential: "c1", me: null, polledAt: null, error: "fetch failed", backoffUntil: null, socket: "off" as const, quiet: false, sla, scope: "opted_in" as const, optedIn: 1 }];

function setup(over: Partial<SlackInboxPort> = {}, idempotency?: SlackIdempotency) {
  const snapshot = { items: [item("T1")], watches: [], me: null, polledAt: null, error: null, socket: "off" as const, sla, quiet: false, workspaces };
  const slack = {
    snapshot,
    pollOnce: vi.fn(async () => snapshot), patch: vi.fn(async () => item("T1")), relate: vi.fn(async () => item("T1")), reply: vi.fn(async () => item("T1")), undo: vi.fn(async () => item("T1")), thread: vi.fn(async () => thread),
    watches: vi.fn(async () => []), addWatch: vi.fn(async (input) => ({ id: "w", label: "x", enabled: true, builtin: false, createdAt: "", ...input })), usergroups: vi.fn(async () => []), channels: vi.fn(async () => [{ workspace: "T1", id: "C1", name: "eng", kind: "channel" as const }]),
    ...over,
  };
  const unused = {} as never;
  const pipeline = new Pipeline(unused, new StubStages().runnerFor, { inline: true, policies: { for: async () => DEFAULT_POLICY }, hasConfig: () => true });
  const app = createApp({ db: unused, pipeline, bus: new Bus(), repoHealth: async () => [], approveBase: async () => ({ ok: true }), economy: unused, backlog: unused, tickets: unused, compliance: unused, slack: slack as never, ...(idempotency ? { slackIdempotency: idempotency } : {}) } as never);
  const send = async (method: string, path: string, body?: unknown, headers: Record<string, string> = {}) => {
    const response = await app.request(path, { method, headers: { host: "127.0.0.1:4317", ...(body === undefined ? {} : { "content-type": "application/json" }), ...headers }, ...(body === undefined ? {} : { body: JSON.stringify(body) }) });
    return { status: response.status, body: (await response.json().catch(() => null)) as Record<string, unknown> };
  };
  return { slack, send };
}
const ID = "/slack/items/T1:C1:17.5";

describe("a request that names a workspace", () => {
  it("hands it on, from the body of a write and the query of a read", async () => {
    const { slack, send } = setup();
    await send("POST", `${ID}/reply`, { text: "hi", workspace: "T1" });
    expect(slack.reply).toHaveBeenCalledWith("T1:C1:17.5", "hi", expect.anything(), false, undefined, "T1");
    await send("PATCH", ID, { done: true, workspace: "T1" });
    expect(slack.patch).toHaveBeenCalledWith("T1:C1:17.5", { done: true, workspace: "T1" }, expect.anything());
    await send("POST", `${ID}/undo`, { workspace: "T1" });
    expect(slack.undo).toHaveBeenCalledWith("T1:C1:17.5", "T1");
    await send("GET", `${ID}/thread?workspace=T1`);
    expect(slack.thread).toHaveBeenCalledWith("T1:C1:17.5", "T1");
    await send("POST", "/slack/refresh?workspace=T1");
    expect(slack.pollOnce).toHaveBeenCalledWith(true, "T1");
    await send("GET", "/slack/watches?workspace=T1");
    expect(slack.watches).toHaveBeenCalledWith("T1");
    await send("POST", "/slack/watches", { kind: "keyword", value: "x", workspace: "T1" });
    expect(slack.addWatch).toHaveBeenCalledWith(expect.objectContaining({ workspace: "T1" }));
    expect((await send("GET", "/slack/channels?workspace=T1")).body).toEqual([{ workspace: "T1", id: "C1", name: "eng", kind: "channel" }]);
  });

  it("keeps the old form as it was", async () => {
    const { slack, send } = setup();
    expect((await send("POST", "/slack/items/C1:17.5/reply", { text: "hi" })).status).toBe(200);
    expect(slack.reply).toHaveBeenCalledWith("C1:17.5", "hi", expect.anything(), false, undefined, undefined);
    expect((await send("POST", "/slack/refresh")).status).toBe(200);
    expect((await send("POST", "/slack/items/C1:17.5/undo")).status).toBe(200);
  });
});

describe("a refusal", () => {
  it.each([
    [new WorkspaceRequiredError(), 409, "workspace_required"],
    [new UnknownWorkspaceError("T9"), 404, "no_workspace"],
    [new WorkspaceMismatchError("T1:C1:17.5", "T2"), 400, "workspace_mismatch"],
  ])("%s", async (error, status, word) => {
    const { send } = setup({ reply: async () => Promise.reject(error) });
    expect(await send("POST", `${ID}/reply`, { text: "hi" })).toMatchObject({ status, body: { error: word, message: error.message } });
  });
  it("of an undo with nothing to take back", async () => {
    const { send } = setup({ undo: async (id: string) => Promise.reject(new NothingToUndoError(id)) });
    expect(await send("POST", `${ID}/undo`, {})).toMatchObject({ status: 409, body: { error: "nothing_to_undo" } });
  });
});

describe("a reply that fails, by what may have happened", () => {
  // The status decides what the key records: a 4xx frees it, a 502 keeps it pending (`didNothing`, application/idempotency.ts).
  it.each([
    [new SlackError("chat.postMessage: channel_not_found"), 409, "slack_failed"],
    [new SlackError("Slack rate limit on chat.postMessage: retry after 60s"), 429, "slack_rate_limited"],
    [new SlackUnknownError("timed out"), 502, "slack_unknown"],
    [new SentNotRecordedError("db down"), 502, "sent_not_recorded"],
    [new FencedError(), 409, "credential_changed"],
  ])("%s", async (error, status, word) => {
    const { send } = setup({ reply: async () => Promise.reject(error) });
    expect(await send("POST", `${ID}/reply`, { text: "hi" })).toMatchObject({ status, body: { error: word } });
  });
  it("of a ticket names a repository with no checkout, or two", async () => {
    for (const [error, status, word] of [[new NoCheckoutError("acme/app"), 409, "no_checkout"], [new BadTaskRepoError(), 400, "invalid_request"]] as const) {
      const { send } = setup({ toTask: async () => Promise.reject(error) });
      expect(await send("POST", `${ID}/task`, { repo: "acme/app" })).toMatchObject({ status, body: { error: word } });
    }
  });
  it("of a ticket whose repository is no owner and name is refused before anything", async () => {
    const toTask = vi.fn();
    const { send } = setup({ toTask });
    for (const repo of ["app", "a/b/c", "gitlab.com/a/b", "../x"]) expect((await send("POST", `${ID}/task`, { repo })).status, repo).toBe(400);
    expect(toTask).not.toHaveBeenCalled();
  });
  it("documents what the key records", async () => {
    const { send } = setup();
    const doc = (await send("GET", "/openapi.json")).body as { paths: Record<string, Record<string, { description: string }>> };
    const said = doc.paths["/slack/items/{id}/reply"]!.post!.description;
    for (const word of ["idempotency_pending", "slack_unknown", "sent_not_recorded", "slack_failed"]) expect(said).toContain(word);
  });
});

describe("the new reads", () => {
  it("the thread", async () => {
    const { send } = setup();
    expect(await send("GET", `${ID}/thread`)).toEqual({ status: 200, body: thread });
  });
  it("the workspaces, each with its own error", async () => {
    const { send } = setup();
    expect(await send("GET", "/slack/workspaces")).toEqual({ status: 200, body: { workspaces } });
    expect((await send("GET", "/slack/items")).body).toMatchObject({ workspaces });
  });
});

describe("an Idempotency-Key", () => {
  const recorder = () => {
    const asked: unknown[] = [];
    const held = new Map<string, unknown>();
    const idempotency: SlackIdempotency = {
      once: async (request, work) => {
        asked.push(request);
        const key = `${request.route} ${request.key}`;
        if (!held.has(key)) held.set(key, await work());
        return held.get(key) as never;
      },
    };
    return { idempotency, asked };
  };
  it("sends a reply once, and the hash covers the item and every field", async () => {
    const r = recorder();
    const { slack, send } = setup({}, r.idempotency);
    for (let i = 0; i < 2; i++) expect((await send("POST", `${ID}/reply`, { text: "hi", nudge: true }, { "idempotency-key": "k1" })).status).toBe(200);
    expect(slack.reply).toHaveBeenCalledTimes(1);
    expect(r.asked[0]).toEqual({ route: "POST /slack/items/{id}/reply", key: "k1", sends: true, body: { id: "T1:C1:17.5", text: "hi", nudge: true } });
  });
  it("is refused when it is too long, and not asked for", async () => {
    const r = recorder();
    const { slack, send } = setup({}, r.idempotency);
    expect((await send("POST", `${ID}/reply`, { text: "hi" }, { "idempotency-key": "k".repeat(201) })).status).toBe(400);
    expect(slack.reply).not.toHaveBeenCalled();
    await send("POST", `${ID}/reply`, { text: "hi" });
    expect(r.asked).toEqual([]);
  });
});
