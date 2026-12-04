// The stream's migrations go back as they came: with rows in place, what was there before works as it did,
// and they can be applied again.
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, expect, it } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});

const MINE = /^(AddStream|AddTaskFieldSeq|AddRunNotices|AddIdempotencyKeys)17952/;
const BEFORE = "AddStreamState1795110000000";
/** Every function, trigger, table and column of the schema, so a leftover of any kind shows. */
const schema = async () =>
  (await db.query(`
    select 'f ' || proname || ' ' || md5(prosrc) as x from pg_proc where pronamespace = 'public'::regnamespace
    union all select 't ' || tgrelid::regclass || ' ' || tgname from pg_trigger where not tgisinternal
    union all select 'c ' || table_name || '.' || column_name || ' ' || data_type || coalesce(column_default, '') from information_schema.columns where table_schema = 'public'
    union all select 'i ' || indexname from pg_indexes where schemaname = 'public' order by 1`)).map((r: { x: string }) => r.x) as string[];
const last = async () => ((await db.query("select name from migrations order by id desc limit 1")) as Array<{ name: string }>)[0]!.name;
const makeAndRename = async () => {
  const [task] = await db.query("insert into tasks (title, state, retries) values ('a', 'draft', '{}') returning id, seq");
  await db.query("update tasks set title = 'b' where id = $1", [task.id]);
  const [after] = await db.query("select seq from tasks where id = $1", [task.id]);
  expect(Number(after.seq)).toBeGreaterThan(Number(task.seq));
  await db.query("insert into approvals (task_id, kind, requested) values ($1, 'awaiting_approval', '{}')", [task.id]);
  await db.query("insert into stage_runs (task_id, stage, attempt, status, started_at) values ($1, 'triage', 1, 'running', now())", [task.id]);
  await db.query("delete from tasks where id = $1", [task.id]);
  expect(await db.query("select id from task_tombstones where id = $1", [task.id])).toHaveLength(1);
};

it("go down one by one to the schema before them, where a ticket works, and up again to the same schema", async () => {
  const after = await schema();
  await makeAndRename();
  // A ticket with every kind of row the migrations touch, kept across.
  const [kept] = await db.query("insert into tasks (title, state, retries) values ('kept', 'draft', '{}') returning id");
  await db.query("update tasks set title = 'kept 2' where id = $1", [kept.id]);
  // The areas' migrations that came after go first: theirs stand on these.
  let undone = 0;
  for (let name = await last(); name !== BEFORE; name = await last()) {
    if (MINE.test(name)) undone++;
    await db.undoLastMigration();
    await makeAndRename();
  }
  expect(undone).toBe(4);
  const before = await schema();
  expect(before.filter((x) => /field_seq|task_touch|approval_touch|run_notice|entity_seq|changes|idempotency_keys/.test(x))).toEqual([]);
  await db.runMigrations();
  expect(await schema()).toEqual(after);
  const [row] = await db.query("select title, field_seq from tasks where id = $1", [kept.id]);
  expect(row).toEqual({ title: "kept 2", field_seq: {} });
  await makeAndRename();
});
