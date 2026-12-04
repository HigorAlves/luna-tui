// A ticket's id, number and plan; the planner's entities; comments and subtasks: over HTTP and Postgres.
import { randomUUID } from "node:crypto";

import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { PgPlannerStore } from "@adapters/persistence/tickets/planner-store.ts";
import { streamChangeLog } from "@adapters/persistence/tasks/stream-changes.ts";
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

describe("a client's id", () => {
  it("is the ticket's, and is never given again: not while it is used, not after it is deleted", async () => {
    const id = randomUUID();
    expect((await w.ticket({ id })).id).toBe(id);
    expect(await w.call("POST", "/tasks", { id, title: "Other" })).toMatchObject({ status: 409, body: { error: "id_taken" } });
    expect((await w.call("DELETE", `/tasks/${id}`)).status).toBe(204);
    expect(await w.call("POST", "/tasks", { id, title: "Other" })).toMatchObject({ status: 409, body: { error: "id_taken" } });
    expect(await w.call("POST", "/tasks", { id: "LUNA-14", title: "Other" })).toMatchObject({ status: 400 });
  });

  it("is looked at after the key: a retry of the same order answers the ticket", async () => {
    const order = { id: randomUUID(), title: "Fix the cart", labels: [] as string[], estimateMinutes: 30 };
    const headers = { "idempotency-key": "k1" };
    expect(await w.call("POST", "/tasks", order, headers)).toMatchObject({ status: 201, body: { id: order.id, estimateMinutes: 30 } });
    expect(await w.call("POST", "/tasks", order, headers)).toMatchObject({ status: 200, body: { id: order.id } });
    // A field that was sent is part of the order.
    expect(await w.call("POST", "/tasks", { ...order, estimateMinutes: 45 }, headers)).toMatchObject({ status: 409, body: { error: "idempotency_conflict", taskId: order.id } });
    expect(await w.call("POST", "/tasks", order, { "idempotency-key": "k2" })).toMatchObject({ status: 409, body: { error: "id_taken" } });
  });

  it("makes one ticket of calls that race on one key and one id", async () => {
    const order = { id: randomUUID(), title: "Fix the cart" };
    const answers = await Promise.all(Array.from({ length: 8 }, () => w.call("POST", "/tasks", order, { "idempotency-key": "race" })));
    expect(answers.map((a) => a.status).sort()).toEqual([200, 200, 200, 200, 200, 200, 200, 201]);
    expect(new Set(answers.map((a) => a.body.id))).toEqual(new Set([order.id]));
  });
});

describe("a ticket's number", () => {
  it("is its project's next one, and null with none", async () => {
    const p = await w.project();
    expect((await w.ticket({ projectId: p.id })).number).toBe(1);
    expect((await w.ticket({ projectId: p.id })).number).toBe(2);
    expect((await w.ticket()).number).toBeNull();
    expect((await w.ticket({ projectId: (await w.project("APP")).id })).number).toBe(1);
  });

  it("is one each for tickets made at once, with none skipped", async () => {
    const p = await w.project();
    const made = await Promise.all(Array.from({ length: 25 }, () => w.ticket({ projectId: p.id })));
    expect(made.map((t) => t.number!).sort((a, b) => a - b)).toEqual(Array.from({ length: 25 }, (_, i) => i + 1));
  });

  it("is not spent by a create that fails, nor by calls that race on one key", async () => {
    const p = await w.project();
    const taken = (await w.ticket({ projectId: p.id })).id;
    expect((await w.call("POST", "/tasks", { id: taken, title: "x", projectId: p.id })).status).toBe(409);
    const order = { title: "x", projectId: p.id };
    await Promise.all(Array.from({ length: 5 }, () => w.call("POST", "/tasks", order, { "idempotency-key": "one" })));
    expect((await w.ticket({ projectId: p.id })).number).toBe(3);
  });

  it("is the new project's when it moves there, and its old one is never given again, even deleted", async () => {
    const [p, q] = [await w.project(), await w.project("APP")];
    const a = await w.ticket({ projectId: p.id });
    const moved = await w.call("PATCH", `/tasks/${a.id}/plan-fields`, { projectId: q.id }, w.at(a.seq));
    expect(moved).toMatchObject({ status: 200, body: { projectId: q.id, number: 1 } });
    const back = await w.call("PATCH", `/tasks/${a.id}/plan-fields`, { projectId: p.id }, w.at(moved.body.seq));
    expect(back.body.number).toBe(2);
    await w.call("DELETE", `/tasks/${a.id}`);
    expect((await w.ticket({ projectId: p.id })).number).toBe(3);
    const b = await w.ticket({ projectId: q.id });
    expect((await w.call("PATCH", `/tasks/${b.id}/plan-fields`, { projectId: null }, w.at(b.seq))).body).toMatchObject({ projectId: null, number: null });
    // The same project again is no change.
    const c = await w.ticket({ projectId: p.id });
    expect((await w.call("PATCH", `/tasks/${c.id}/plan-fields`, { projectId: p.id }, w.at(c.seq))).body.number).toBe(c.number);
  });

  it("is refused a project that is not there or is archived", async () => {
    expect(await w.call("POST", "/tasks", { title: "x", projectId: randomUUID() })).toMatchObject({ status: 400, body: { error: "unknown_project" } });
    const p = await w.project();
    await w.call("PATCH", `/planner/project/${p.id}`, { archived: true }, w.at(p.seq));
    expect(await w.call("POST", "/tasks", { title: "x", projectId: p.id })).toMatchObject({ status: 409, body: { error: "project_archived" } });
  });
});

describe("plan fields", () => {
  const edit = (t: { id: string; seq: number }, body: object, seq = t.seq) => w.call("PATCH", `/tasks/${t.id}/plan-fields`, body, w.at(seq));

  it("change the seq and never updatedAt, and a null clears one", async () => {
    const t = await w.ticket();
    const label = (await w.call("POST", "/planner/label", { name: "bug" }, w.key())).body;
    const set = await edit(t, { labels: [label.id], dueAt: "2026-12-24T18:00:00Z", manualPriority: "high", estimateMinutes: 30, day: "2026-12-02", dayOrder: 1.5, startMinute: 540, order: 2, eventRef: "ev" });
    expect(set).toMatchObject({ status: 200, body: { labels: [label.id], dueAt: "2026-12-24T18:00:00.000Z", manualPriority: "high", estimateMinutes: 30, day: "2026-12-02", dayOrder: 1.5, startMinute: 540, order: 2, eventRef: "ev", updatedAt: t.updatedAt } });
    expect(set.body.seq).toBeGreaterThan(t.seq);
    const cleared = await edit(set.body, { labels: null, dueAt: null, manualPriority: null, day: null });
    expect(cleared.body).toMatchObject({ labels: [], dueAt: null, manualPriority: "none", day: null, estimateMinutes: 30, updatedAt: t.updatedAt });
    expect((await w.pipeline.changesSince(t.seq)).map((c) => ("task" in c ? c.task.id : null))).toEqual([t.id]);
  });

  it("need If-Match, and conflict only on a field that changed since", async () => {
    const t = await w.ticket();
    expect(await w.call("PATCH", `/tasks/${t.id}/plan-fields`, { day: "2026-12-02" })).toMatchObject({ status: 428, body: { error: "precondition_required" } });
    expect((await w.call("PATCH", `/tasks/${t.id}/plan-fields`, { day: "2026-12-02" }, { "if-match": '"12"' })).status).toBe(400);
    const a = await edit(t, { day: "2026-12-02" });
    // Another field, on the old seq: no conflict.
    expect((await edit(t, { estimateMinutes: 10 })).status).toBe(200);
    const stale = await edit(t, { day: "2026-12-03", startMinute: 5 });
    expect(stale).toMatchObject({ status: 409, body: { error: "stale_seq", current: { id: t.id, day: "2026-12-02", estimateMinutes: 10, startMinute: null } } });
    expect(stale.body.message).toContain("day");
    expect((await edit(a.body, { day: "2026-12-03" })).status).toBe(200);
  });

  it("hold for PATCH /tasks, where If-Match is optional", async () => {
    const t = await w.ticket();
    expect((await w.call("PATCH", `/tasks/${t.id}`, { title: "New" })).status).toBe(200);
    expect(await w.call("PATCH", `/tasks/${t.id}`, { title: "Newer" }, w.at(t.seq))).toMatchObject({ status: 409, body: { error: "stale_seq", current: { title: "New" } } });
    expect((await w.call("PATCH", `/tasks/${t.id}`, { description: "d" }, w.at(t.seq))).status).toBe(200);
    // A plan edit does not conflict with a text edit.
    expect((await edit(t, { day: "2026-12-02" })).status).toBe(200);
  });

  it("refuse what is not a plan field", async () => {
    const t = await w.ticket();
    for (const body of [{ number: 3 }, { hold: null }, { dependsOn: [] }, { execution: "session" }, { session: null }, { day: "2026-02-30" }, { startMinute: 1440 }, { actualSeconds: 5 }]) expect((await edit(t, body)).status, JSON.stringify(body)).toBe(400);
    expect(await edit(t, { labels: [randomUUID()] })).toMatchObject({ status: 400, body: { error: "unknown_label" } });
    expect(await edit(t, { recipeId: randomUUID() })).toMatchObject({ status: 400, body: { error: "unknown_recipe" } });
    expect((await edit({ id: randomUUID(), seq: 1 }, { day: null })).status).toBe(404);
  });

  it("are there for a ticket made any other way, and go with it", async () => {
    const plain = await w.pipeline.createTask({ title: "by the pipeline" });
    expect(await w.task(plain.id)).toMatchObject({ labels: [], manualPriority: "none", number: null, execution: "pipeline", session: null, hold: null, completedAt: null, actualSeconds: 0 });
    await w.call("DELETE", `/tasks/${plain.id}`);
    expect(await db.query("select 1 from task_plan where task_id = $1", [plain.id])).toEqual([]);
  });

  it("an unchanged write keeps the seq", async () => {
    const t = await w.ticket({ day: "2026-12-02" });
    expect((await edit(t, { day: "2026-12-02" })).body.seq).toBe(t.seq);
  });
});

describe("a gate", () => {
  it("moves the seq when it opens and when it is edited", async () => {
    const t = await w.ticket();
    const started = (await w.call("POST", `/tasks/${t.id}/start`)).body;
    expect(started.state).toBe("awaiting_approval");
    const [open] = (await db.query("select id from approvals where task_id = $1 and decision is null", [t.id])) as Array<{ id: string }>;
    await db.query(`update approvals set requested = requested || '{"approvers":["ana"]}' where id = $1`, [open!.id]);
    const after = await w.task(t.id);
    expect(after.seq).toBeGreaterThan(started.seq);
    expect(after.updatedAt).toBe(started.updatedAt);
  });
});

describe("the planner's entities", () => {
  it("share the tickets' sequence, and a list says where it was read", async () => {
    const t = await w.ticket();
    const p = await w.project();
    expect(p.seq).toBeGreaterThan(t.seq);
    const list = (await w.call("GET", "/planner/project")).body;
    expect(list.items.map((i: { id: string }) => i.id)).toEqual([p.id]);
    expect(list.seq).toBe(p.seq);
    const later = await w.ticket();
    expect((await w.call("GET", "/planner/project")).body.seq).toBeGreaterThanOrEqual(later.seq);
    expect((await w.call("GET", "/planner/nope")).status).toBe(404);
    expect(w.changes).toEqual([{ entity: "project", id: p.id, op: "updated", seq: p.seq }]);
    expect(w.messages.filter((m) => (m.type as string) === "entity.updated")).toHaveLength(1);
  });

  it("need a key, answer a retry, and refuse the key with another body", async () => {
    expect(await w.call("POST", "/planner/label", { name: "bug" })).toMatchObject({ status: 428 });
    const headers = w.key();
    const first = await w.call("POST", "/planner/label", { name: "bug" }, headers);
    expect(await w.call("POST", "/planner/label", { name: "bug" }, headers)).toEqual(first);
    expect(await w.call("POST", "/planner/label", { name: "other" }, headers)).toMatchObject({ status: 409, body: { error: "idempotency_conflict" } });
    const racing = w.key();
    const answers = await Promise.all(Array.from({ length: 6 }, () => w.call("POST", "/planner/label", { name: "race" }, racing)));
    expect(new Set(answers.map((a) => a.body.id)).size).toBe(1);
    expect((await w.call("GET", "/planner/label")).body.items).toHaveLength(2);
  });

  it("a request that was refused leaves its key free", async () => {
    await w.project("LUNA");
    const headers = w.key();
    expect(await w.call("POST", "/planner/project", { name: "x", prefix: "luna" }, headers)).toMatchObject({ status: 409, body: { error: "prefix_taken" } });
    expect((await w.call("POST", "/planner/project", { name: "x", prefix: "other" }, headers)).status).toBe(201);
  });

  it("conflict per field, and never give a deleted id again", async () => {
    const p = await w.project();
    const edited = await w.call("PATCH", `/planner/project/${p.id}`, { name: "Luna" }, w.at(p.seq));
    expect(edited).toMatchObject({ status: 200, body: { name: "Luna", prefix: "LUNA" } });
    expect(await w.call("PATCH", `/planner/project/${p.id}`, { name: "Other" }, w.at(p.seq))).toMatchObject({ status: 409, body: { error: "stale_seq", current: { name: "Luna" } } });
    expect((await w.call("PATCH", `/planner/project/${p.id}`, { hue: 5 }, w.at(p.seq))).status).toBe(200);
    expect((await w.call("PATCH", `/planner/project/${p.id}`, { hue: 6 })).status).toBe(428);
    expect((await w.call("DELETE", `/planner/project/${p.id}`)).status).toBe(204);
    expect((await w.call("DELETE", `/planner/project/${p.id}`)).status).toBe(404);
    expect(await w.call("POST", "/planner/project", { id: p.id, name: "x", prefix: "X" }, w.key())).toMatchObject({ status: 409, body: { error: "id_taken" } });
    // Its prefix is free again, and an archived project's is too.
    const again = await w.project("LUNA");
    await w.call("PATCH", `/planner/project/${again.id}`, { archived: true }, w.at(again.seq));
    expect((await w.project("LUNA")).id).toBeDefined();
    expect(await w.call("PATCH", `/planner/project/${again.id}`, { archived: false }, w.at(Number.MAX_SAFE_INTEGER % 1e15))).toMatchObject({ status: 409, body: { error: "prefix_taken" } });
  });

  it("a deleted project or label is taken off its tickets in the same transaction; the number stays", async () => {
    const p = await w.project();
    const label = (await w.call("POST", "/planner/label", { name: "bug" }, w.key())).body;
    const keep = (await w.call("POST", "/planner/label", { name: "keep" }, w.key())).body;
    const t = await w.ticket({ projectId: p.id, labels: [label.id, keep.id] });
    const template = (await w.call("POST", "/planner/template", { title: "T", projectId: p.id, labels: [label.id] }, w.key())).body;
    await w.call("DELETE", `/planner/label/${label.id}`);
    await w.call("DELETE", `/planner/project/${p.id}`);
    const after = await w.task(t.id);
    expect(after).toMatchObject({ projectId: null, number: 1, labels: [keep.id], updatedAt: t.updatedAt });
    expect(after.seq).toBeGreaterThan(t.seq);
    expect((await w.call("GET", "/planner/template")).body.items[0]).toMatchObject({ id: template.id, projectId: null, labels: [] });
    expect(w.changes.filter((c) => c.op === "deleted").map((c) => c.entity)).toEqual(["label", "project"]);
  });

  it("the focus log adds up on its ticket", async () => {
    const t = await w.ticket();
    for (const seconds of [600, 900]) await w.call("POST", "/planner/focus", { taskId: t.id, day: "2026-12-01", seconds, at: "2026-12-01T10:00:00Z" }, w.key());
    expect(await w.task(t.id)).toMatchObject({ actualSeconds: 1500, updatedAt: t.updatedAt });
    expect(await w.call("POST", "/planner/focus", { taskId: randomUUID(), day: "2026-12-01", seconds: 1, at: "2026-12-01T10:00:00Z" }, w.key())).toMatchObject({ status: 404 });
  });
});

describe("comments and subtasks", () => {
  it("need a key, answer a retry, and are edited on their own seq", async () => {
    const t = await w.ticket();
    const path = `/tasks/${t.id}/comments`;
    expect((await w.call("POST", path, { body: "hello" })).status).toBe(428);
    const headers = w.key();
    const first = await w.call("POST", path, { body: "hello", author: "session", name: "Claude", kind: "summary" }, headers);
    expect(first).toMatchObject({ status: 201, body: { taskId: t.id, body: "hello", author: "session", kind: "summary" } });
    expect(await w.call("POST", path, { body: "hello", author: "session", name: "Claude", kind: "summary" }, headers)).toEqual(first);
    // The key is the ticket's own: the same key on another ticket is another body.
    expect(await w.call("POST", `/tasks/${(await w.ticket()).id}/comments`, { body: "hello" }, headers)).toMatchObject({ status: 409, body: { error: "idempotency_conflict" } });
    const edited = await w.call("PATCH", `${path}/${first.body.id}`, { body: "bye" }, w.at(first.body.seq));
    expect(edited.body).toMatchObject({ body: "bye" });
    expect(await w.call("PATCH", `${path}/${first.body.id}`, { body: "late" }, w.at(first.body.seq))).toMatchObject({ status: 409, body: { current: { body: "bye" } } });
    expect((await w.call("GET", path)).body.comments).toHaveLength(1);
    expect((await w.call("GET", `/planner/comment?taskId=${t.id}`)).body.items).toHaveLength(1);
    expect((await w.call("POST", "/planner/comment", { body: "x" }, w.key())).status).toBe(404);
    // Under its own ticket only.
    expect((await w.call("DELETE", `/tasks/${(await w.ticket()).id}/comments/${first.body.id}`)).status).toBe(404);
    expect((await w.call("DELETE", `${path}/${first.body.id}`)).status).toBe(204);
    expect((await w.call("GET", path)).body.comments).toEqual([]);
    expect((await w.task(t.id)).updatedAt).toBe(t.updatedAt);
  });

  it("subtasks keep an order, and a new one goes last", async () => {
    const t = await w.ticket();
    const path = `/tasks/${t.id}/subtasks`;
    const add = async (body: object) => (await w.call("POST", path, body, w.key())).body;
    const [one, two, zero] = [await add({ text: "one" }), await add({ text: "two" }), await add({ text: "zero", order: 0.5 })];
    expect((await w.call("GET", path)).body.subtasks.map((s: { text: string }) => s.text)).toEqual(["zero", "one", "two"]);
    expect((await w.call("PATCH", `${path}/${two.id}`, { done: true }, w.at(two.seq))).body).toMatchObject({ done: true, text: "two" });
    const parallel = await Promise.all([add({ text: "a" }), add({ text: "b" }), add({ text: "c" })]);
    expect(new Set(parallel.map((s) => s.order)).size).toBe(3);
    expect((await w.call("DELETE", `${path}/${zero.id}`)).status).toBe(204);
    expect((await w.call("POST", path, { id: one.id, text: "again" }, w.key())).body.error).toBe("id_taken");
    expect((await w.call("POST", `/tasks/${randomUUID()}/subtasks`, { text: "x" }, w.key())).status).toBe(404);
  });

  it("leave their own deletions when the ticket is deleted", async () => {
    const t = await w.ticket();
    const c = (await w.call("POST", `/tasks/${t.id}/comments`, { body: "x" }, w.key())).body;
    const s = (await w.call("POST", `/tasks/${t.id}/subtasks`, { text: "x" }, w.key())).body;
    await w.call("DELETE", `/tasks/${t.id}`);
    expect(w.changes.filter((x) => x.op === "deleted").map((x) => x.id).sort()).toEqual([c.id, s.id].sort());
  });
});

describe("the stream's log", () => {
  it("keeps one row per entity, its last change or its deletion, and reads its value in the replay's snapshot", async () => {
    // As the stream's own migration makes it (AddStream); here only until the two are merged.
    await db.query(`create table if not exists "changes" ("seq" bigint not null unique, "entity" text not null, "id" text not null, "op" text not null check ("op" in ('update', 'delete')), "at" timestamptz not null default now(), primary key ("entity", "id"))`);
    const store = new PgPlannerStore(db, streamChangeLog());
    const once = () => ({ route: "r", key: randomUUID(), hash: "h", answer: (row: { id: string }) => ({ id: row.id }) });
    const id = randomUUID();
    const made = await store.create("label", id, { name: "bug", hue: 0, excludedFromCapacity: false }, once());
    const edited = await store.patch("label", id, { hue: 3 }, made.row!.seq);
    const rows = () => db.query("select seq, entity, id, op from changes where id = $1", [id]);
    expect(await rows()).toEqual([{ seq: String(edited.seq), entity: "label", id, op: "update" }]);
    expect([...(await store.values(db.manager, "label", [id, randomUUID()])).entries()]).toEqual([[id, { id, seq: edited.seq, name: "bug", hue: 3, excludedFromCapacity: false }]]);
    const gone = await store.remove("label", id);
    expect(await rows()).toEqual([{ seq: String(gone.seq), entity: "label", id, op: "delete" }]);
    expect((await store.values(db.manager, "label", [id])).size).toBe(0);
    // Rolled back, nothing is noted.
    await expect(store.create("label", id, { name: "again" }, once())).rejects.toMatchObject({ code: "id_taken" });
    expect(await rows()).toHaveLength(1);
  });
});

describe("the lock order", () => {
  it("lets everything that touches one ticket and one project run at once", async () => {
    const p = await w.project();
    const label = (await w.call("POST", "/planner/label", { name: "bug" }, w.key())).body;
    const t = await w.ticket({ projectId: p.id });
    const jobs = Array.from({ length: 12 }, (_, i) => [
      w.call("POST", `/tasks/${t.id}/comments`, { body: `c${i}` }, w.key()),
      w.call("POST", "/planner/focus", { taskId: t.id, day: "2026-12-01", seconds: 1, at: "2026-12-01T10:00:00Z" }, w.key()),
      w.call("PATCH", `/tasks/${t.id}/plan-fields`, { order: i, labels: [label.id] }, w.at(1e14)),
      w.call("PATCH", `/tasks/${t.id}`, { description: `d${i}` }),
      w.call("POST", "/tasks", { title: `t${i}`, projectId: p.id, labels: [label.id] }),
      w.call("PUT", `/budgets/project/${p.id}`, { limitUsd: i + 1 }, w.at(0)),
    ]).flat();
    const answers = await Promise.all(jobs);
    expect(answers.filter((a) => a.status >= 500)).toEqual([]);
    await Promise.all([w.call("DELETE", `/planner/label/${label.id}`), w.call("DELETE", `/planner/project/${p.id}`), ...Array.from({ length: 6 }, (_, i) => w.call("PATCH", `/tasks/${t.id}`, { description: `e${i}` }))]);
    expect(await w.task(t.id)).toMatchObject({ projectId: null, labels: [], actualSeconds: 12 });
  });
});
