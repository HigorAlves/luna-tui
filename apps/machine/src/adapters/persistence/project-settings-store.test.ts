// A repository's settings in Postgres, and the planner's one project per repository.
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { freshTestDatabase } from "../../test/database.ts";
import { memoryProjectSettings, type ProjectSettingsStore } from "../../application/project-settings.ts";
import { AddProjectSettings1795900000000 } from "./migrations/1795900000000-AddProjectSettings.ts";
import { PgPlannerStore } from "./planner-store.ts";
import { pgProjectSettings } from "./project-settings-store.ts";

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
    db.query(`insert into planner_items (entity, id, value, created_at) values ('project', $1, $2, $3)`, [id, JSON.stringify({ name: id, prefix: id.slice(0, 3).toUpperCase(), hue: 0, repo, recipeId: null, archived: false, budgetUsd: null }), at]);

  it("hold one live project per repository, whatever the case", async () => {
    await project("aaa-1", "github.com/acme/app", NOW);
    await expect(project("bbb-1", "github.com/Acme/App", NOW)).rejects.toMatchObject({ code: "23505" });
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

  it("keep the oldest of the projects that named one repository before, and free the others' repo", async () => {
    const migration = new AddProjectSettings1795900000000();
    const runner = db.createQueryRunner();
    try {
      await migration.down(runner);
      await project("old-1", "github.com/acme/app", "2026-01-01T00:00:00Z");
      await project("new-1", "github.com/acme/APP", "2026-02-01T00:00:00Z");
      await migration.up(runner);
    } finally {
      await runner.release();
    }
    const rows = (await db.query(`select id, value->>'repo' as repo from planner_items where entity = 'project' order by id`)) as Array<{ id: string; repo: string | null }>;
    expect(rows).toEqual([
      { id: "new-1", repo: null },
      { id: "old-1", repo: "github.com/acme/app" },
    ]);
  });
});
