// A repository's settings in Postgres, and the planner's one project per repository.
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";
import { memoryProjectSettings, type ProjectSettingsStore } from "@hardness/application/projects";
import { AddProjectSettings1795900000000 } from "../../migrations/1795900000000-AddProjectSettings.ts";
import { PgPlannerStore } from "../../tickets/planner-store.ts";
import { pgProjectSettings } from "../project-settings-store.ts";
import { instanceIdOf } from "../settings-store.ts";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate project_settings");
  await db.query("delete from planner_items");
});

const NOW = "2026-12-02T10:00:00.000Z";

describe.each<[string, () => ProjectSettingsStore]>([
  ["postgres", () => pgProjectSettings(db)],
  ["memory", () => memoryProjectSettings()],
])("project settings in %s", (_, make) => {
  it("makes a row once at rev 1; a second create answers the row that is there", async () => {
    const store = make();
    expect(await store.get("github.com/acme/app")).toBeNull();
    const first = await store.create("github.com/Acme/App", { values: { policy: { qa: "none" } }, source: "imported", importedAt: NOW });
    expect(first).toEqual({ made: true, row: { repo: "github.com/acme/app", values: { policy: { qa: "none" } }, rev: 1, source: "imported", importedAt: NOW } });
    const again = await store.create("github.com/acme/app", { values: {}, source: "setup", importedAt: null });
    expect(again).toEqual({ made: false, row: first.row });
    expect(await store.list()).toEqual([first.row]);
  });

  it("writes only at the rev it was read at", async () => {
    const store = make();
    await store.create("github.com/acme/app", { values: {}, source: "imported", importedAt: NOW });
    const written = await store.write("github.com/acme/app", 1, { values: { checks: [] }, source: "person", importedAt: NOW });
    expect(written).toMatchObject({ rev: 2, source: "person", values: { checks: [] }, importedAt: NOW });
    expect(await store.write("github.com/acme/app", 1, { values: {}, source: "person", importedAt: null })).toBeNull();
    expect(await store.write("github.com/acme/none", 0, { values: {}, source: "person", importedAt: null })).toBeNull();
    expect((await store.get("GITHUB.COM/acme/app"))?.rev).toBe(2);
  });
});

describe("the planner's projects", () => {
  const project = (id: string, repo: string | null, at: string) =>
    db.query(`insert into planner_items (entity, id, value, created_at) values ('project', $1, $2, $3)`, [id, JSON.stringify({ name: id, prefix: id.replace(/[^a-z0-9]/gi, "").toUpperCase(), hue: 0, repo, recipeId: null, archived: false, budgetUsd: null }), at]);

  it("hold one live, unarchived project per repository, whatever the case; an archived one and an empty repo are free", async () => {
    await project("aaa-1", "github.com/acme/app", NOW);
    await expect(project("bbb-1", "github.com/Acme/App", NOW)).rejects.toMatchObject({ code: "23505" });
    await db.query(`insert into planner_items (entity, id, value) values ('project', 'arc-1', $1)`, [JSON.stringify({ name: "arc", prefix: "ARC", repo: "github.com/acme/app", archived: true })]);
    await project("emp-1", "", NOW);
    await project("emp-2", "", NOW);
    await project("ccc-1", null, NOW);
    await project("ddd-1", null, NOW);
  });

  it("say a repository another project has as a 409 repo_taken", async () => {
    const store = new PgPlannerStore(db);
    const once = (key: string) => ({ route: "POST /planner/project", key, hash: key, answer: (row: object) => row as Record<string, unknown> });
    const value = (prefix: string) => ({ name: prefix, prefix, hue: 0, repo: "github.com/acme/app", recipeId: null, archived: false, budgetUsd: null });
    await store.create("project", "11111111-1111-4111-8111-111111111111", value("ONE"), once("a"));
    await expect(store.create("project", "22222222-2222-4222-8222-222222222222", value("TWO"), once("b"))).rejects.toMatchObject({ status: 409, code: "repo_taken" });
  });

  it("hold one live board order per project and column, the machine's own and each project's, and say a duplicate as a 409 board_order_taken", async () => {
    const store = new PgPlannerStore(db);
    const once = (key: string) => ({ route: "POST /planner/board_order", key, hash: key, answer: (row: object) => row as Record<string, unknown> });
    const P = "11111111-1111-4111-8111-111111111111";
    const id = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
    await store.create("board_order", id(1), { projectId: null, column: "Build", ids: [] }, once("a"));
    await expect(store.create("board_order", id(2), { projectId: null, column: "Build", ids: [] }, once("b"))).rejects.toMatchObject({ status: 409, code: "board_order_taken" });
    await store.create("board_order", id(3), { projectId: null, column: "Plan", ids: [] }, once("c"));
    await store.create("board_order", id(4), { projectId: P, column: "Build", ids: [] }, once("d"));
    await expect(store.create("board_order", id(5), { projectId: P, column: "Build", ids: [] }, once("e"))).rejects.toMatchObject({ status: 409, code: "board_order_taken" });
    await expect(store.patch("board_order", id(3), { column: "Build" }, null)).rejects.toMatchObject({ status: 409, code: "board_order_taken" });
    await store.remove("board_order", id(1));
    await store.create("board_order", id(6), { projectId: null, column: "Build", ids: [] }, once("f"));
  });

  it("keep the oldest of the projects that named one repository before, free the others' repo and name each in the log; archived projects and empty repos are left alone", async () => {
    const migration = new AddProjectSettings1795900000000();
    const runner = db.createQueryRunner();
    const logged: string[] = [];
    const log = vi.spyOn(console, "log").mockImplementation((line: unknown) => void logged.push(String(line)));
    try {
      await migration.down(runner);
      await project("old-1", "github.com/acme/app", "2026-01-01T00:00:00Z");
      await project("new-1", "github.com/acme/APP", "2026-02-01T00:00:00Z");
      await db.query(`insert into planner_items (entity, id, value, created_at) values ('project', 'arc-1', $1, '2026-03-01T00:00:00Z')`, [JSON.stringify({ name: "arc", prefix: "ARC", repo: "github.com/acme/app", archived: true })]);
      await project("emp-1", "", "2026-03-01T00:00:00Z");
      await project("emp-2", "", "2026-03-02T00:00:00Z");
      await migration.up(runner);
    } finally {
      log.mockRestore();
      await runner.release();
    }
    expect(logged.join("\n")).toMatch(/new-1/);
    expect(logged.join("\n")).toMatch(/github\.com\/acme\/APP/);
    expect(logged.join("\n")).not.toMatch(/arc-1|emp-/);
    const rows = (await db.query(`select id, value->>'repo' as repo from planner_items where entity = 'project' and id in ('old-1', 'new-1', 'arc-1') order by id`)) as Array<{ id: string; repo: string | null }>;
    expect(rows).toEqual([
      { id: "arc-1", repo: "github.com/acme/app" },
      { id: "new-1", repo: null },
      { id: "old-1", repo: "github.com/acme/app" },
    ]);
  });
});

describe("the database's identity", () => {
  it("is one id that stays the same between reads, and is read from the stream's state", async () => {
    const id = await instanceIdOf(db);
    expect(id).toMatch(/^[0-9a-f-]{36}$/);
    expect(await instanceIdOf(db)).toBe(id);
    expect(await instanceIdOf(db)).toBe(((await db.query("select instance_id from stream_state")) as Array<{ instance_id: string }>)[0]!.instance_id);
  });
});
