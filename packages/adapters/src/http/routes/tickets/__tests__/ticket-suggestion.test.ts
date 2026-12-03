// Triage's suggested hours and labels: accept and dismiss over HTTP and Postgres. Nothing here ever happens by itself.
import { randomUUID } from "node:crypto";

import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";
import { emptyPlanner, ticketsWorld } from "@hardness/testing/tickets-world";

let db: DataSource;
let w: ReturnType<typeof ticketsWorld>;

beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await emptyPlanner(db);
  w = ticketsWorld(db);
});

const record = (suggestion?: object) => ({ source: "luna", kind: "bug", goal: "g", size: "S", urgency: "P2", risk: "low", signals: {}, qa: [], decision: "plan", reason: "r", at: "2026-12-02T00:00:00.000Z", model: "m", version: 1, ...(suggestion ? { suggestion } : {}) });
const suggested = async (suggestion: object | undefined, plan: object = {}) => {
  const t = await w.ticket(plan);
  await db.query("update tasks set record = $2 where id = $1", [t.id, JSON.stringify(record(suggestion))]);
  return t;
};
const label = async (name = "Backend") => ((await w.call("POST", "/planner/label", { name }, w.key())).body as { id: string }).id;
const accept = async (id: string, body: object) => w.call("POST", `/tasks/${id}/suggestion/accept`, body, w.at(Number((await w.task(id)).seq)));

describe("POST /tasks/{id}/suggestion/accept", () => {
  it("writes the chosen suggested values through the planner and marks them accepted; the rest stays pending", async () => {
    const l = await label();
    const t = await suggested({ estimateMinutes: 90, labels: [l], at: "x", model: "m", version: 1 });
    const done = await accept(t.id, { estimateMinutes: true });
    expect(done.status).toBe(200);
    expect(done.body).toMatchObject({ estimateMinutes: 90, labels: [], record: { suggestion: { accepted: ["estimateMinutes"] } } });
    const both = await accept(t.id, { estimateMinutes: true, labels: true });
    expect(both.body).toMatchObject({ estimateMinutes: 90, labels: [l], record: { suggestion: { accepted: ["estimateMinutes", "labels"] } } });
    const events = (await w.call("GET", `/tasks/${t.id}`)).body.events.filter((e: { kind: string }) => e.kind === "record.suggestion_accepted");
    expect(events).toHaveLength(2);
  });

  it("is idempotent: the same accept again changes and logs nothing", async () => {
    const t = await suggested({ estimateMinutes: 90, at: "x", model: "m", version: 1 });
    await accept(t.id, { estimateMinutes: true });
    const again = await accept(t.id, { estimateMinutes: true });
    expect(again.status).toBe(200);
    expect(again.body).toMatchObject({ estimateMinutes: 90 });
    expect((await w.call("GET", `/tasks/${t.id}`)).body.events.filter((e: { kind: string }) => e.kind === "record.suggestion_accepted")).toHaveLength(1);
  });

  it("never overwrites a value a person set, and refuses what was not suggested or a stale If-Match", async () => {
    const t = await suggested({ estimateMinutes: 90, at: "x", model: "m", version: 1 }, { estimateMinutes: 30 });
    expect(await accept(t.id, { estimateMinutes: true })).toMatchObject({ status: 409, body: { error: "already_set" } });
    expect((await w.task(t.id)).estimateMinutes).toBe(30);
    expect(await accept(t.id, { labels: true })).toMatchObject({ status: 409, body: { error: "not_suggested" } });
    expect(await accept(t.id, {})).toMatchObject({ status: 400 });
    const fresh = await suggested({ estimateMinutes: 90, at: "x", model: "m", version: 1 });
    expect((await w.call("POST", `/tasks/${fresh.id}/suggestion/accept`, { estimateMinutes: true })).status).toBe(428);
  });

  it("answers 404 when there is no suggestion and 409 once it is dismissed", async () => {
    const none = await suggested(undefined);
    expect(await accept(none.id, { estimateMinutes: true })).toMatchObject({ status: 404, body: { error: "no_suggestion" } });
    const t = await suggested({ estimateMinutes: 90, at: "x", model: "m", version: 1, dismissedAt: "2026-12-02T01:00:00.000Z" });
    expect(await accept(t.id, { estimateMinutes: true })).toMatchObject({ status: 409, body: { error: "suggestion_dismissed" } });
    expect((await w.call("POST", `/tasks/${randomUUID()}/suggestion/accept`, { estimateMinutes: true }, w.at(1))).status).toBe(404);
  });
});

describe("POST /tasks/{id}/suggestion/dismiss", () => {
  it("hides the suggestion but keeps it in the record, once: a second dismiss answers the same and logs nothing", async () => {
    const t = await suggested({ estimateMinutes: 90, at: "x", model: "m", version: 1 });
    const first = await w.call("POST", `/tasks/${t.id}/suggestion/dismiss`);
    expect(first).toMatchObject({ status: 200, body: { estimateMinutes: null, record: { suggestion: { estimateMinutes: 90 } } } });
    const dismissedAt = first.body.record.suggestion.dismissedAt;
    expect(typeof dismissedAt).toBe("string");
    const second = await w.call("POST", `/tasks/${t.id}/suggestion/dismiss`);
    expect(second.body.record.suggestion.dismissedAt).toBe(dismissedAt);
    expect((await w.call("GET", `/tasks/${t.id}`)).body.events.filter((e: { kind: string }) => e.kind === "record.suggestion_dismissed")).toHaveLength(1);
    expect(await w.call("POST", `/tasks/${(await suggested(undefined)).id}/suggestion/dismiss`)).toMatchObject({ status: 404 });
  });
});
