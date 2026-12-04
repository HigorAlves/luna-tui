import { describe, expect, it } from "vitest";

import { clearedText, contextHoldsSlack, namesSlack, textLengths } from "../slack-text.ts";

const SAID = "marta: fire Bob on friday";

describe("a card that holds Slack text", () => {
  const card = (over: object = {}) => ({ source: null, card: null, ...over }) as never;
  it("is one that came from Slack, by its source, a merged report, its origin's audience, or the thread a `luna` ticket was made from", () => {
    expect(namesSlack(card({ source: { kind: "slack", channel: "C1", ts: "1", permalink: "" } }))).toBe(true);
    expect(namesSlack(card({ source: { kind: "github" }, card: { sources: [{ kind: "github" }, { kind: "slack" }] } }))).toBe(true);
    expect(namesSlack(card({ card: { sources: [], audience: [{ kind: "slack" }] } }))).toBe(true);
    expect(namesSlack(card({ source: { kind: "luna", by: "person" }, card: { links: { "slack:T1:C1:1.0": "" } } }))).toBe(true);
  });
  it("is not one a thread was only attached to, nor any other", () => {
    for (const other of [card(), card({ source: { kind: "github" }, card: { links: { "slack:T1:C1:1.0": "" } } }), card({ source: { kind: "luna", by: "person" } }), card({ source: { kind: "notch" } })]) expect(namesSlack(other)).toBe(false);
  });
});

describe("a pack's context that holds Slack text", () => {
  it("is a conversation, a batch of messages, or anything that says a part of it is from Slack", () => {
    for (const c of [{ conversation: {} }, { slack: {} }, { chat: {} }, { questionnaire: { source: "slack" } }, { postmortem: { incident: { signals: [{ source: "jira" }, { source: "slack" }] } } }]) expect(contextHoldsSlack(c), JSON.stringify(c)).toBe(true);
    for (const c of [{ questionnaire: { source: "jira" } }, { dedup: { title: "slack is slow" } }, { plan: {} }]) expect(contextHoldsSlack(c), JSON.stringify(c)).toBe(false);
  });
});

describe("what a trace may carry of it", () => {
  it("is ids, enums, numbers and how long each text was, never a word of it", () => {
    const out = textLengths({ id: "T1:C1:17.5", channel: "leadership", private: false, thread: [SAID, SAID], latest: SAID, author: { profile: "member", title: "CFO" }, candidates: [{ slot: 1, kind: "open", id: "b933eac0-7593-4564-ac9b-906df1577792", title: SAID }], p: 0.9 });
    expect(out).toEqual({ id: "T1:C1:17.5", channel: { chars: 10 }, private: false, thread: [{ chars: 25 }, { chars: 25 }], latest: { chars: 25 }, author: { profile: "member", title: { chars: 3 } }, candidates: [{ slot: 1, kind: "open", id: "b933eac0-7593-4564-ac9b-906df1577792", title: { chars: 25 } }], p: 0.9 });
  });
  it("never trusts a key to hold an id: a sentence under `id` or `kind` is text", () => {
    expect(JSON.stringify(textLengths({ id: SAID, kind: SAID, at: SAID, choice: SAID }))).not.toContain("Bob");
  });
});

describe("what stays of a row once its text is cleared", () => {
  it("is its shape: states, ids, times, addresses of PRs, numbers; every other string is the mark", () => {
    expect(clearedText({ to: "escalated", event: "start", reason: SAID, at: "2026-12-01T10:00:00.000Z", detail: { prUrl: "https://github.com/o/a/pull/4", commit: "0a1b2c3d4e", summary: SAID, questions: [{ question: SAID, proposed: null }], n: 3, ok: true }, id: "b933eac0-7593-4564-ac9b-906df1577792" })).toEqual({
      to: "escalated", event: "start", reason: "[cleared]", at: "2026-12-01T10:00:00.000Z", detail: { prUrl: "https://github.com/o/a/pull/4", commit: "0a1b2c3d4e", summary: "[cleared]", questions: [{ question: "[cleared]", proposed: null }], n: 3, ok: true }, id: "b933eac0-7593-4564-ac9b-906df1577792",
    });
  });
  it("keeps a reason that is one of the machine's own words", () => {
    expect(clearedText({ reason: "over_budget" })).toEqual({ reason: "over_budget" });
    expect(clearedText({ reason: "fired" })).toEqual({ reason: "[cleared]" });
  });
  it("changes nothing the second time, and an empty text stays empty", () => {
    const once = clearedText({ a: SAID, b: "" });
    expect(clearedText(once)).toEqual(once);
    expect(once).toEqual({ a: "[cleared]", b: "" });
  });
  it("clears an address that is not a PR's", () => {
    expect(clearedText({ url: "https://acme.slack.com/archives/C1/p1", prUrl: "https://evil.example/pull/1" })).toEqual({ url: "[cleared]", prUrl: "[cleared]" });
  });
});
