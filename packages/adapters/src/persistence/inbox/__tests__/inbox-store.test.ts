// The inbox's store: the same rules over Postgres and in memory, and what the Postgres one reads of the tickets.
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import type { InboxStore } from "@hardness/application/inbox";
import { freshTestDatabase } from "@hardness/testing/database";
import { memoryInboxStore } from "@hardness/testing/memory-inbox-store";
import { PgInboxStore, PgTicketFacts } from "../inbox-store.ts";
import { MIGRATIONS } from "../../migrations/index.ts";
import { AddInbox1795700000000 } from "../../migrations/1795700000000-AddInbox.ts";
import { PgTaskStore } from "../../tasks/task-store.ts";

let db: DataSource;
const migrate = async (way: "up" | "down") => {
  const runner = db.createQueryRunner();
  await new AddInbox1795700000000()[way](runner);
  await runner.release();
};
beforeAll(async () => {
  db = await freshTestDatabase();
  // Until the migration is in the list (the integration adds it).
  if (!MIGRATIONS.includes(AddInbox1795700000000)) await migrate("up");
});
afterAll(async () => {
  await db.destroy();
});

const AT = new Date("2026-10-28T10:00:00Z");
const later = (s: number) => new Date(AT.getTime() + s * 1000);
const mark = { episode: "e1", snoozedUntil: null, doneAt: AT, seenAt: null };

describe.each<[string, () => Promise<InboxStore>]>([
  ["Postgres", async () => (await db.query("truncate inbox_marks, inbox_conditions, notices, digest_seen, inbox_baseline"), new PgInboxStore(db))],
  ["memory", async () => memoryInboxStore()],
])("%s", (_, fresh) => {
  let store: InboxStore;
  beforeEach(async () => {
    store = await fresh();
  });

  it("writes a mark only on the rev it was made on", async () => {
    expect(await store.mark("k", mark, 1), "nothing stored").toBeNull();
    expect(await store.mark("k", mark, 0)).toEqual({ ...mark, rev: 1 });
    expect(await store.mark("k", mark, 0), "stored already").toBeNull();
    expect(await store.mark("k", { ...mark, doneAt: null, seenAt: AT }, 1)).toEqual({ ...mark, doneAt: null, seenAt: AT, rev: 2 });
    expect(await store.mark("k", mark, 1)).toBeNull();
    expect([...(await store.marks())]).toEqual([["k", { ...mark, doneAt: null, seenAt: AT, rev: 2 }]]);
  });

  it("keeps open conditions with when they were entered, and makes a notice once", async () => {
    const notice = { kind: "pr" as const, ref: { entity: "pr" as const, id: "acme/app#12" }, episode: "e" };
    expect(await store.settle({ entered: [{ id: "a", at: AT }, { id: "b", at: AT }], left: [], notices: [notice], at: AT })).toBe(1);
    expect(await store.settle({ entered: [{ id: "a", at: later(5) }], left: ["b"], notices: [notice, { ...notice, episode: "e2" }], at: later(5) }), "only the new episode").toBe(1);
    expect([...(await store.conditions())]).toEqual([["a", AT]]);
    expect(await store.settle({ entered: [], left: [], notices: [], at: AT })).toBe(0);
    const all = await store.notices(null, 10);
    expect(all.map((n) => [n.kind, n.ref, n.at, n.seenAt])).toEqual([["pr", notice.ref, AT.toISOString(), null], ["pr", notice.ref, later(5).toISOString(), null]]);
    expect(await store.notices({ at: AT, id: null }, 10)).toEqual([all[1]]);
    expect(await store.notices(null, 1)).toEqual([all[0]]);
    expect(await store.noticesSeen([all[0]!.id], later(9))).toBe(1);
    expect(await store.noticesSeen([all[0]!.id], later(20))).toBe(0);
    expect((await store.notices(null, 10))[0]!.seenAt).toBe(later(9).toISOString());
    await store.prune(later(31 * 86_400));
    expect(await store.notices(null, 10)).toEqual([]);
  });

  it("pages through notices made in one moment without skipping or repeating one", async () => {
    const many = Array.from({ length: 1200 }, (_, i) => ({ kind: "pr" as const, ref: { entity: "pr" as const, id: `acme/app#${i}` }, episode: "e" }));
    expect(await store.settle({ entered: [], left: [], notices: many, at: AT })).toBe(1200);
    const seen: string[] = [];
    let cursor: { at: Date; id: string } | null = null;
    for (let page = 0; page < 5; page++) {
      const got = await store.notices(cursor, 500);
      if (got.length === 0) break;
      seen.push(...got.map((n) => n.id));
      cursor = { at: new Date(got.at(-1)!.at), id: got.at(-1)!.id };
    }
    expect(seen).toHaveLength(1200);
    expect(new Set(seen).size).toBe(1200);
    expect(await store.notices({ at: AT, id: null }, 10), "with no id it is everything after that time").toEqual([]);
  });

  it("makes each batch later than the one before, whatever the clock says: a cursor never passes one", async () => {
    const one = (id: string) => [{ kind: "pr" as const, ref: { entity: "pr" as const, id }, episode: "e" }];
    for (const [id, at] of [["a", later(10)], ["b", later(10)], ["c", AT]] as const) await store.settle({ entered: [], left: [], notices: one(id), at });
    const all = await store.notices(null, 10);
    expect(all.map((n) => n.ref.id)).toEqual(["a", "b", "c"]);
    expect(new Set(all.map((n) => n.at)).size).toBe(3);
    expect((await store.notices({ at: new Date(all[1]!.at), id: all[1]!.id }, 10)).map((n) => n.ref.id)).toEqual(["c"]);
  });

  it("remembers which parts have been read once", async () => {
    expect(await store.baseline()).toEqual(new Set());
    await store.settle({ entered: [], left: [], notices: [], at: AT, baseline: ["tickets", "prs"] });
    await store.settle({ entered: [], left: [], notices: [], at: AT, baseline: ["tickets"] });
    expect(await store.baseline()).toEqual(new Set(["tickets", "prs"]));
  });

  it("remembers when the digest was last seen and never moves it back", async () => {
    expect(await store.digestSeenAt()).toBeNull();
    await store.digestSeen(later(10));
    await store.digestSeen(AT);
    expect(await store.digestSeenAt()).toEqual(later(10));
  });
});

describe("the facts of a ticket", () => {
  const facts = () => new PgTicketFacts(db);
  const task = async (over: Record<string, unknown> = {}) => {
    const store = new PgTaskStore(db);
    const { id } = await store.createTask({ title: "a", description: "", criteria: [], repoPath: "/r/shop", source: null });
    if (Object.keys(over).length > 0) await store.updateTask(id, over);
    return id;
  };
  const event = (id: string, kind: string, at: Date, payload: object = {}) => db.query("insert into events (task_id, kind, payload, at) values ($1, $2, $3, $4)", [id, kind, JSON.stringify(payload), at]);

  it("is its last event, which a write to the row does not move", async () => {
    const id = await task();
    const none = await task();
    await event(id, "stage.started", AT);
    await event(id, "stage.note", later(60));
    await new PgTaskStore(db).updateTask(id, { title: "renamed" });
    expect([...(await facts().lastEvents([id, none]))]).toEqual([[id, later(60)]]);
    expect((await facts().lastEvents([])).size).toBe(0);
  });

  it("is what holds it only while it is queued, and only since it was queued", async () => {
    const held = await task({ queued: true, queuedAt: AT });
    await event(held, "budget.held", later(1), { reason: "budget: $1.00 spent today of $1.00" });
    const slot = await task({ queued: true, queuedAt: later(3600) });
    await event(slot, "budget.held", later(1), { reason: "an older hold" });
    const running = await task({ queued: false });
    await event(running, "budget.held", later(1), { reason: "ran since" });
    expect([...(await facts().holds([held, slot, running]))]).toEqual([[held, { why: "budget: $1.00 spent today of $1.00", at: later(1) }]]);
    expect((await facts().holds([])).size).toBe(0);
  });

  it("have a signature that moves with a ticket made, changed or deleted and a gate, and with no event", async () => {
    let last = await facts().signature();
    const moved = async (what: string, change: () => Promise<unknown>, expected = true) => {
      await change();
      const next = await facts().signature();
      expect(next !== last, what).toBe(expected);
      last = next;
    };
    let id = "";
    await moved("made", async () => (id = await task()));
    await task();
    last = await facts().signature();
    await moved("changed", () => new PgTaskStore(db).updateTask(id, { title: "b" }));
    await moved("an event", () => event(id, "stage.note", AT), false);
    await moved("a gate opened", () => db.query("insert into approvals (task_id, kind, requested) values ($1, 'escalated', '{}')", [id]));
    await moved("a gate held", () => db.query("update approvals set requested = '{\"a\":1}' where task_id = $1", [id]));
    await moved("a gate answered", () => db.query("update approvals set decision = 'approved' where task_id = $1", [id]));
    await task();
    last = await facts().signature();
    await moved("deleted, with no gate and not the newest", () => db.query("delete from tasks where id = $1", [id]));
  });

  it("are the issues moved in Jira since a moment", async () => {
    const id = await task();
    await event(id, "jira.moved", AT, { key: "P-1", status: "Done" });
    await event(id, "jira.transitioned", later(5));
    expect((await facts().jiraMoves([id], later(-1))).map((m) => m.taskId)).toEqual([id]);
    expect(await facts().jiraMoves([id], AT)).toEqual([]);
    expect(await facts().jiraMoves([], later(-1))).toEqual([]);
  });
});

it("the migration goes back", async () => {
  await migrate("down");
  await migrate("up");
});
