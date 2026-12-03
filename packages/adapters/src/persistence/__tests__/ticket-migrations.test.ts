// The tickets area's migrations over a database that has tickets: each goes on and comes off.
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, expect, it } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";

let db: DataSource;
const ADDED = ["task_plan", "session_reports", "planner_items", "project_counters", "budgets"];
const tables = async () => ((await db.query("select table_name as name from information_schema.tables where table_schema = 'public'")) as Array<{ name: string }>).map((r) => r.name);
const columns = async () => ((await db.query("select column_name as name from information_schema.columns where table_name = 'tasks'")) as Array<{ name: string }>).map((r) => r.name);

beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});

it("come off and go on again, and give every ticket that was there a plan", async () => {
  expect(await tables()).toEqual(expect.arrayContaining(ADDED));
  // Later ones come off first, whoever made them.
  while ((await tables()).includes("task_plan")) await db.undoLastMigration();
  expect((await tables()).filter((name) => ADDED.includes(name))).toEqual([]);
  expect((await columns()).filter((name) => ["number", "repo", "session", "execution", "handoff", "plan_rev", "gate_rev"].includes(name))).toEqual([]);
  // The stream's own migration has this column too, and where it ran it goes with that one.
  const [streamed] = (await db.query("select to_regprocedure('task_touch(uuid,text[])') is not null as found")) as Array<{ found: boolean }>;
  expect((await columns()).includes("field_seq")).toBe(streamed!.found);
  // A ticket of before, and the sequence still works with every trigger gone.
  const [row] = (await db.query("insert into tasks (title, state, retries) values ('old', 'draft', '{}') returning id, seq")) as Array<{ id: string; seq: string }>;
  await db.runMigrations();
  expect(await db.query("select labels, manual_priority from task_plan where task_id = $1", [row!.id])).toEqual([{ labels: [], manual_priority: "none" }]);
  const [after] = (await db.query("select seq, execution, session, number from tasks where id = $1", [row!.id])) as Array<Record<string, unknown>>;
  expect(after).toEqual({ seq: row!.seq, execution: "pipeline", session: null, number: null });
});
