import type { DataSource } from "typeorm";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";
import { DropSlack1796400000000 } from "../migrations/1796400000000-DropSlack.ts";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});

const slackTables = async () => ((await db.query("select table_name from information_schema.tables where table_schema = current_schema() and table_name like 'slack\\_%' order by table_name")) as Array<{ table_name: string }>).map((r) => r.table_name);
const count = async (table: string, where: string) => Number(((await db.query(`select count(*) as n from ${table} where ${where}`)) as Array<{ n: string }>)[0]!.n);

describe("DropSlack", () => {
  it("drops the seven Slack tables and only the Slack rows of the other tables, and goes down and up again", async () => {
    const runner = db.createQueryRunner();
    const migration = new DropSlack1796400000000();
    expect(await slackTables()).toEqual([]);
    await migration.down(runner);
    expect(await slackTables()).toEqual(["slack_cleared_cards", "slack_drafts", "slack_items", "slack_learned", "slack_triage_runs", "slack_watches", "slack_workspaces"]);

    for (const area of ["slack", "github"]) await db.query("insert into settings (area) values ($1)", [area]);
    for (const key of ["slack:C1:1.2", "task:t1"]) await db.query("insert into inbox_marks (key, episode) values ($1, 'e')", [key]);
    for (const id of ["slack|C1:1.2|reply", "pr|o/a#1"]) await db.query("insert into inbox_conditions (id, entered_at) values ($1, now())", [id]);
    for (const [kind, entity] of [["slack", "slack"], ["slack", "pr"], ["pr", "slack"], ["pr", "pr"]]) await db.query("insert into notices (kind, entity, ref_id, episode, at) values ($1, $2, 'r', 'e', now())", [kind, entity]);
    for (const source of ["slack", "github"]) await db.query("insert into inbox_baseline (source, at) values ($1, now())", [source]);
    for (const pack of ["slack_triage", "chat_triage", "conversation_assess", "conversation_relation", "conversation_reply", "worth_learning"]) await db.query("insert into pack_runs (pack, engine, started_at, ended_at) values ($1, 'claude:haiku', now(), now())", [pack]);

    await migration.up(runner);
    expect(await slackTables()).toEqual([]);
    expect(await count("settings", "area = 'slack'")).toBe(0);
    expect(await count("settings", "area = 'github'")).toBe(1);
    expect(await count("inbox_marks", "true")).toBe(1);
    expect(await count("inbox_conditions", "true")).toBe(1);
    expect(await count("notices", "true")).toBe(1);
    expect(await count("inbox_baseline", "source = 'github'")).toBe(1);
    expect(await count("inbox_baseline", "true")).toBe(1);
    expect(await count("pack_runs", "true")).toBe(1);

    await migration.down(runner);
    expect(await slackTables()).toHaveLength(7);
    await migration.up(runner);
    expect(await slackTables()).toEqual([]);
    await runner.release();
  });
});
