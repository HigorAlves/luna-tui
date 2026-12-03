import type { DataSource } from "typeorm";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";
import { AddRunEffortTokensError1796200000000 } from "../migrations/1796200000000-AddRunEffortTokensError.ts";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});

describe("AddRunEffortTokensError", () => {
  it("backfills a finished run's error from its finish event (its own, else its detail's, cut) and goes down and up again", async () => {
    const runner = db.createQueryRunner();
    const migration = new AddRunEffortTokensError1796200000000();
    await migration.down(runner);
    const [{ id: task }] = (await db.query("insert into tasks (title, description, criteria, retries, state) values ('t', '', '[]', '{}', 'draft') returning id")) as [{ id: string }];
    const run = async (attempt: number) => ((await db.query("insert into stage_runs (task_id, stage, attempt, status, started_at) values ($1, 'triage', $2, 'failed', now()) returning id", [task, attempt])) as [{ id: string }])[0].id;
    const [own, detail, both, none, long, twice] = [await run(1), await run(2), await run(3), await run(4), await run(5), await run(6)];
    const finish = (runId: string, payload: object) => db.query("insert into events (task_id, stage_run_id, kind, payload) values ($1, $2, 'stage.finished', $3)", [task, runId, JSON.stringify(payload)]);
    await finish(own, { error: "the container never started" });
    await finish(detail, { detail: { error: "tests did not run" } });
    await finish(both, { error: "own", detail: { error: "detail's" } });
    await finish(none, { status: "passed" });
    await finish(long, { error: "x".repeat(5000) });
    await finish(twice, { error: "first" });
    await finish(twice, { error: "second" });
    await migration.up(runner);
    const errors = new Map(((await db.query("select id, error from stage_runs")) as Array<{ id: string; error: string | null }>).map((r) => [r.id, r.error]));
    expect([own, detail, both, none].map((id) => errors.get(id))).toEqual(["the container never started", "tests did not run", "own", null]);
    expect(errors.get(long)).toHaveLength(2000);
    expect(errors.get(twice)).toBe("second");
    const columns = async () => ((await db.query("select column_name from information_schema.columns where table_name = 'stage_runs' and column_name in ('effort', 'tokens', 'error')")) as unknown[]).length;
    expect(await columns()).toBe(3);
    await migration.down(runner);
    expect(await columns()).toBe(0);
    await migration.up(runner);
    expect(await columns()).toBe(3);
    await runner.release();
  });
});
