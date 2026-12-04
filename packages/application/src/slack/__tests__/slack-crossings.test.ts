// The places that knew a channel by its id alone: the same channel id on two workspaces stays two channels in each of them.
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { FACTORY_DEFAULTS, type ComplianceDraft } from "@hardness/contracts";
import { describe, expect, it, vi } from "vitest";

import { canSeeKept } from "@hardness/domain/pipeline";
import { conversationRow } from "@hardness/testing/conversation-row";
import { fakeJira } from "@hardness/testing/jira";
import { fakeSlack } from "@hardness/testing/slack";
import { sameSource } from "@application/tickets/backlog.ts";
import { ChannelClaims, WorkspaceClaims } from "../channel-claims.ts";
import { questionnaireWriters } from "@application/compliance/compliance-writers.ts";
import { ConversationActions } from "../conversation-actions.ts";
import { enrichConversation } from "../conversation-enrich.ts";
import { SlackSender, tapOf } from "../slack-send.ts";

const tap = tapOf("test");
const row = (workspace: string | null) => ({ ...conversationRow(), ...(workspace ? { workspace, id: `${workspace}:C1:1700000000.000000` } : {}) });

describe("a repository's claim on a channel", () => {
  const base = async () => {
    const c = new ChannelClaims(async () => ["/r/a"], async () => ({ conversation: { ...FACTORY_DEFAULTS.conversation, channels: ["C1"], debounce_seconds: 5 }, scoring: FACTORY_DEFAULTS.scoring }));
    await c.refresh();
    return c;
  };
  it("counts only in the workspace the bare ids of luna.yaml mean", async () => {
    const c = await base();
    const mine = new WorkspaceClaims(c, () => true);
    const other = new WorkspaceClaims(c, () => false);
    expect([mine.repoOf("C1"), [...mine.claimed()], mine.configOf("C1").conversation.debounce_seconds]).toEqual(["/r/a", ["C1"], 5]);
    expect([other.repoOf("C1"), [...other.claimed()], other.configOf("C1").conversation.debounce_seconds]).toEqual([null, [], 90]);
  });
});

describe("a card's audience", () => {
  const slack = (channel: string, workspace?: string) => ({ kind: "slack", channel, ts: "1", permalink: "", ...(workspace ? { workspace } : {}) });
  const card = (source: unknown) => ({ repoPath: "/r", sources: [source as never] });
  it("is the same channel of the same workspace", () => {
    expect(canSeeKept(card(slack("C1", "T1")), card(slack("C1", "T1")))).toBe(true);
    expect(canSeeKept(card(slack("C1", "T2")), card(slack("C1", "T1")))).toBe(false);
    expect(canSeeKept(card(slack("C1", "T1")), card(slack("C1")))).toBe(false);
  });
  it("and a backlog item's thread is the same only in the same workspace; one from before names none", () => {
    expect(sameSource(slack("C1", "T1"), slack("C1", "T2") as never)).toBe(false);
    expect(sameSource(slack("C1", "T1"), slack("C1", "T1") as never)).toBe(true);
    expect(sameSource(slack("C1"), slack("C1", "T1") as never)).toBe(true);
  });
});

describe("what a relation does", () => {
  const actions = (over: object) => new ConversationActions({ attachThread: async () => ({ priority: null }), bump: async () => {}, unbump: async () => {}, addCandidate: async () => ({ id: "b" }), linkedTo: async () => [], ...over } as never);
  const relation = { type: "related_to_in_progress" as const, target: "card-1", confidence: 1, by: "model" as const, at: "" };
  it("attaches the thread with its workspace", async () => {
    const attachThread = vi.fn(async () => ({ priority: null }));
    await actions({ attachThread }).apply(row("T1"), relation);
    expect(attachThread).toHaveBeenCalledWith("card-1", expect.objectContaining({ workspace: "T1", channel: "C1", ts: "1700000000.000000" }));
  });
  it("adds a candidate whose source names the workspace", async () => {
    const addCandidate = vi.fn(async (_input: { sources: unknown[] }) => ({ id: "b" }));
    const r = row("T1");
    const scores = Object.fromEntries(["who", "what", "impact", "time", "demand"].map((k) => [k, { score: 1, confidence: 1 }]));
    const c = { ...r.conversation!, private: false, repo: "/r/a", classification: { kind: "bug", confidence: 1, by: "model" as const, at: "", records: {}, scores } };
    await actions({ addCandidate }).apply({ ...r, conversation: c }, { ...relation, type: "new_candidate", target: null });
    expect(addCandidate.mock.calls[0]![0].sources).toEqual([expect.objectContaining({ kind: "slack", channel: "C1", workspace: "T1" })]);
  });
  it("counts one author's bump per workspace: the same user id elsewhere is someone else", async () => {
    const other = row("T2");
    const held = { ...other, conversation: { ...other.conversation!, relation: { ...relation, type: "related_to_backlog" as const, target: "b-1", applied: { at: "", bumped: true } } } };
    const bump = vi.fn(async () => {});
    await actions({ bump, linkedTo: async () => [held] }).apply(row("T1"), { ...relation, type: "related_to_backlog", target: "b-1" });
    expect(bump).toHaveBeenCalledOnce();
  });
});

describe("the enrichment", () => {
  it("asks for candidates and the claim by the row's own workspace", async () => {
    const candidates = vi.fn(async () => []);
    const claimedBy = vi.fn(() => null);
    const r = row("T1");
    await enrichConversation({ ...r, conversation: { ...r.conversation!, repo: "/r/a", private: false } }, { userInfo: async () => ({ id: "U2", name: "m", isBot: false }), isVip: () => false, candidates, claimedCandidates: async () => [], claimedBy }, new Date());
    expect(candidates).toHaveBeenCalledWith("/r/a", expect.objectContaining({ kind: "slack", channel: "C1", workspace: "T1" }));
    expect(claimedBy).toHaveBeenCalledWith("C1", "T1");
  });
});

describe("an approved draft's post", () => {
  const draft = (over: Partial<ComplianceDraft> = {}) => ({ id: "d", kind: "questionnaire", repo: "a/b", title: "t", period: null, summary: "", text: "hello", status: "posting", hash: "h", targets: [], ...over }) as ComplianceDraft;
  const world = (configured: string[]) => {
    const ports = new Map(configured.map((t) => [t, fakeSlack({ postMessage: async () => "1.1" })]));
    const senderFor = (workspace: string | null) => {
      const port = workspace === null ? (configured.length === 1 ? ports.get(configured[0]!) : undefined) : ports.get(workspace);
      if (!port) throw new Error("workspace_required");
      return new SlackSender(port);
    };
    const writers = questionnaireWriters({ wiki: { readPages: async () => [], writePages: async () => ({ sha: "" }) }, sender: senderFor, jira: () => fakeJira({}), stateDir: mkdtempSync(join(tmpdir(), "crossings-")) });
    return { ports, writers };
  };
  it("goes to the workspace its target names", async () => {
    const w = world(["T0ACME", "T0BETA"]);
    await w.writers.slack_thread!(draft(), { kind: "slack_thread", channel: "C123", ts: "1.0", workspace: "T0BETA" }, tap);
    await w.writers.slack_channel!(draft(), { kind: "slack_channel", channel: "C123", workspace: "T0ACME" }, tap);
    expect(w.ports.get("T0BETA")!.postMessage).toHaveBeenCalledWith("C123", "hello", "1.0");
    expect(w.ports.get("T0ACME")!.postMessage).toHaveBeenCalledTimes(1);
  });
  it("fails, and posts nowhere, when the target names none and several are configured", async () => {
    const w = world(["T0ACME", "T0BETA"]);
    await expect(w.writers.slack_thread!(draft(), { kind: "slack_thread", channel: "C123", ts: "1.0" }, tap)).rejects.toThrow("workspace_required");
    expect([...w.ports.values()].flatMap((p) => p.calls)).toEqual([]);
  });
  it("of the same text to the same channel id on two workspaces is two posts", async () => {
    const w = world(["T0ACME", "T0BETA"]);
    for (const workspace of ["T0ACME", "T0BETA"]) await w.writers.slack_thread!(draft(), { kind: "slack_thread", channel: "C123", ts: "1.0", workspace }, tap);
    expect([...w.ports.values()].map((p) => p.calls.length)).toEqual([1, 1]);
  });
});
