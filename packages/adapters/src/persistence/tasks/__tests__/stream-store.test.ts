// The stream's storage (RFC 0015): planner entities share the tasks' sequence and lock, the replay
// merges tasks, tombstones and entities in commit order from one snapshot, and what a prune removed
// is remembered, so a cursor older than it is told to start over.
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";
import { labelTable, putLabel } from "@hardness/testing/entities";
import { pruneTombstones } from "../../prune.ts";
import { streamPosition } from "../stream-store.ts";
import { PgTaskStore } from "../task-store.ts";

let db: DataSource;
let store: PgTaskStore;

beforeAll(async () => {
  db = await freshTestDatabase();
  store = new PgTaskStore(db);
  await labelTable(db);
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks, task_tombstones, changes, test_labels cascade");
  await db.query("update stream_state set pruned_seq = 0");
});

const newTask = (title: string) => store.createTask({ title, description: "", criteria: [], repoPath: null, source: null });
const said = (changes: Awaited<ReturnType<PgTaskStore["changesSince"]>>) =>
  changes.map((c) => ("task" in c ? c.task.title : "entity" in c ? `${c.entity} ${c.id}${c.value ? ` ${String(c.value.name)}` : " gone"}` : `deleted ${c.deleted}`));
const age = (days: number) =>
  Promise.all([
    db.query("update task_tombstones set deleted_at = now() - make_interval(days => $1)", [days]),
    db.query("update changes set at = now() - make_interval(days => $1)", [days]),
  ]);

describe("entities on the tasks' sequence", () => {
  it("merges tasks, tombstones, entities and entity deletions in one order, each once as it is now", async () => {
    const since = await store.lastSeq();
    const a = await newTask("a");
    await putLabel(db, "l1", "bug");
    const b = await newTask("b");
    await putLabel(db, "l2", "ui");
    await putLabel(db, "l1", "Bug");
    await store.deleteTask(a.id);
    await db.query("delete from test_labels where id = 'l2'");
    const changes = await store.changesSince(since);
    expect(said(changes)).toEqual(["b", "label l1 Bug", `deleted ${a.id}`, "label l2 gone"]);
    const seqs = changes.map((c) => c.seq);
    expect(seqs).toEqual([...seqs].sort((x, y) => x - y));
    expect(new Set(seqs).size).toBe(seqs.length);
    expect(await store.lastSeq()).toBe(seqs.at(-1));
    void b;
  });

  it("gives an entity's row the number its change has, and none for an update that changes nothing", async () => {
    await putLabel(db, "l1", "bug");
    const [first] = await db.query("select seq from test_labels");
    expect(Number(first.seq)).toBe(await store.lastSeq());
    await putLabel(db, "l1", "bug");
    const [second] = await db.query("select seq from test_labels");
    expect(second.seq).toBe(first.seq);
  });

  it("keeps the number each field last changed at, and a touch stamps with no field", async () => {
    await putLabel(db, "l1", "bug");
    await db.query("update test_labels set hue = 3 where id = 'l1'");
    const [one] = await db.query("select seq, field_seq from test_labels");
    expect(one.field_seq).toEqual({ hue: Number(one.seq) });
    await db.query("update test_labels set seq = -1 where id = 'l1'");
    const [two] = await db.query("select seq, field_seq from test_labels");
    expect(Number(two.seq)).toBeGreaterThan(Number(one.seq));
    expect(two.field_seq).toEqual(one.field_seq);
  });

  it("passes entities whatever source the tasks are filtered to", async () => {
    await newTask("a");
    await putLabel(db, "l1", "bug");
    expect(said(await store.changesSince(0, "notch"))).toEqual(["label l1 bug"]);
  });

  it("leaves out an entity with no reader rather than send a row it cannot say", async () => {
    await db.query("insert into changes (seq, entity, id, op) values (nextval('task_seq'), 'recipe', 'r1', 'update')");
    expect(await store.changesSince(0)).toEqual([]);
  });

  it("numbers in commit order under concurrent writers of both kinds: a reader that saw N never finds a later change below N", async () => {
    const tasks = await Promise.all(Array.from({ length: 4 }, (_, i) => newTask(`t${i}`)));
    let cursor = await store.lastSeq();
    const seen: number[] = [];
    let writing = true;
    const reader = (async () => {
      for (;;) {
        const last = !writing;
        for (const change of await store.changesSince(cursor)) {
          expect(change.seq).toBeGreaterThan(cursor);
          seen.push((cursor = change.seq));
        }
        if (last) return;
      }
    })();
    const writer = async (w: number) => {
      for (let i = 0; i < 12; i++) {
        if ((w + i) % 2 === 0) await store.updateTask(tasks[w]!.id, { title: `t${w}.${i}` });
        else {
          // Held open a moment: a later writer must wait for it, or its number would be passed.
          await db.transaction(async (tx) => {
            await tx.query("insert into test_labels (id, name) values ($1, $2) on conflict (id) do update set name = excluded.name", [`l${w}`, `${i}`]);
            await tx.query("select pg_sleep(0.005)");
          });
        }
      }
    };
    await Promise.all([0, 1, 2, 3].map(writer)).finally(() => {
      writing = false;
    });
    await reader;
    expect(seen).toEqual([...seen].sort((x, y) => x - y));
    // Nothing was jumped over: what the reader ended on is every row as it is now.
    const [{ n }] = await db.query("select count(*)::int as n from (select seq from tasks union all select seq from changes) s where seq > $1 and not (seq = any($2::bigint[]))", [seen[0]! - 1, seen]);
    expect(n).toBe(0);
    expect(await store.changesSince(0)).toHaveLength(8);
  });
});

describe("what a prune removed", () => {
  it("is remembered, so the last number never falls", async () => {
    await putLabel(db, "l1", "bug");
    const a = await newTask("a");
    const gone = await store.deleteTask(a.id);
    await db.query("delete from test_labels where id = 'l1'");
    const last = await store.lastSeq();
    expect(last).toBeGreaterThan(gone);
    await age(31);
    expect(await pruneTombstones(db)).toBe(2);
    expect(await store.changesSince(0)).toEqual([]);
    expect(await store.lastSeq()).toBe(last);
    expect(await streamPosition(db)).toEqual({ last, pruned: last });
  });

  it("never counts a live entity's row, and never lowers", async () => {
    await putLabel(db, "keep", "kept");
    const a = await newTask("a");
    await store.deleteTask(a.id);
    await age(31);
    await pruneTombstones(db);
    const { pruned } = await streamPosition(db);
    expect(said(await store.changesSince(0))).toEqual(["label keep kept"]);
    await pruneTombstones(db);
    expect((await streamPosition(db)).pruned).toBe(pruned);
  });
});

describe("a card's facts on the replay", () => {
  it("moves the task's place when a stage says what its card shows, so a client resuming from before hears it; any other event moves nothing", async () => {
    const task = await newTask("a");
    const since = await store.lastSeq();
    await store.recordEvent({ taskId: task.id, kind: "stage.note", payload: { note: "a note" }, stageRunId: null });
    expect(said(await store.changesSince(since))).toEqual([]);
    for (const kind of ["stage.ship_waiting", "stage.activity", "stage.slice.committed"]) {
      const before = await store.lastSeq();
      await store.recordEvent({ taskId: task.id, kind, payload: {}, stageRunId: null });
      expect(said(await store.changesSince(before)), kind).toEqual(["a"]);
    }
    // Inside a transaction too: the row and the move go together.
    const before = await store.lastSeq();
    await store.withTaskLock(task.id, (_task, tx) => tx.recordEvent({ taskId: task.id, kind: "stage.activity", payload: { label: "Rebasing" }, stageRunId: null }));
    expect(said(await store.changesSince(before))).toEqual(["a"]);
  });
});
