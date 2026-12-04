import { describe, expect, it } from "vitest";

import { slackActions } from "../slack-actions.ts";

const item = (over: object = {}) => ({ split: "needs_reply" as const, linked: { pr: null, taskId: null }, conversation: {} as never, ...over });
const reasons = (over: object = {}, ctx: object = {}) => Object.fromEntries(slackActions(item(over), { send: null, undo: false, ...ctx }).map((a) => [a.id, a.reason]));

describe("what a person may do with an item", () => {
  it("is each action once, allowed exactly when there is no reason against it", () => {
    const actions = slackActions(item(), { send: null, undo: false });
    expect(actions.map((a) => a.id)).toEqual(["reply", "nudge", "done", "reopen", "snooze", "unsnooze", "undo", "task", "priority", "kind", "relation"]);
    for (const a of actions) expect([a.allowed, a.confirm]).toEqual([a.reason === null, null]);
  });
  it("says why not, in the board's own words", () => {
    expect(reasons()).toMatchObject({ reply: null, nudge: "only while waiting on them", done: null, reopen: "not done", snooze: null, unsnooze: "not snoozed", undo: "nothing to undo", task: null, priority: null, kind: null, relation: null });
    expect(reasons({ split: "waiting_on_them" })).toMatchObject({ nudge: null });
    expect(reasons({ split: "done" }, { undo: true })).toMatchObject({ done: "already done", reopen: null, undo: null });
    expect(reasons({ split: "snoozed" })).toMatchObject({ unsnooze: null });
    expect(reasons({ linked: { pr: null, taskId: "t" }, conversation: null })).toMatchObject({ task: "already a ticket", kind: "not assessed yet", relation: "not assessed yet" });
  });
  it("turns off only the sends of a workspace that cannot send", () => {
    expect(reasons({ split: "waiting_on_them" }, { send: "no token" })).toMatchObject({ reply: "no token", nudge: "no token", done: null, task: null });
  });
});
