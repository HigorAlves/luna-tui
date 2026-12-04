import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { AddGitHubPicks1795400000000 } from "../../migrations/1795400000000-AddGitHubPicks.ts";
import { freshTestDatabase } from "@hardness/testing/database";
import { PgGitHubPicks } from "../github-picks.ts";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate github_picks");
});

describe("PgGitHubPicks", () => {
  it("keeps the owner's default and the repository's pick apart, without regard to case", async () => {
    const picks = new PgGitHubPicks(db);
    expect(await picks.all()).toEqual({ owners: {}, repos: {} });
    await picks.setOwner("github.com", "Acme", "a");
    await picks.setRepo("github.com", "Acme", "Web", "b");
    expect(await picks.all()).toEqual({ owners: { "github.com/acme": "a" }, repos: { "github.com/acme/web": "b" } });
  });

  it("replaces a pick, and null clears it", async () => {
    const picks = new PgGitHubPicks(db);
    await picks.setRepo("github.com", "o", "a", "a");
    await picks.setRepo("github.com", "O", "A", "b");
    expect((await picks.all()).repos).toEqual({ "github.com/o/a": "b" });
    await picks.setRepo("github.com", "o", "a", null);
    await picks.setRepo("github.com", "o", "a", null);
    expect((await picks.all()).repos).toEqual({});
  });

  it("forgets every choice of one account, and no other's", async () => {
    const picks = new PgGitHubPicks(db);
    await picks.setOwner("github.com", "a", "x");
    await picks.setRepo("github.com", "b", "c", "x");
    await picks.setRepo("github.com", "b", "d", "y");
    await picks.forget("x");
    expect(await picks.all()).toEqual({ owners: {}, repos: { "github.com/b/d": "y" } });
  });

  it("reverts and runs again", async () => {
    const runner = db.createQueryRunner();
    const migration = new AddGitHubPicks1795400000000();
    try {
      await migration.down(runner);
      await expect(db.query("select 1 from github_picks")).rejects.toThrow(/github_picks/);
      await migration.up(runner);
    } finally {
      await runner.release();
    }
    expect(await new PgGitHubPicks(db).all()).toEqual({ owners: {}, repos: {} });
  });
});
