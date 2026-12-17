import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";
import { PgTaskStore } from "../task-store.ts";

let db: DataSource;
let store: PgTaskStore;

beforeAll(async () => {
  db = await freshTestDatabase();
  store = new PgTaskStore(db);
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks, task_tombstones cascade");
});

describe("PgTaskStore.findTaskBySource", () => {
  it("round-trips against the database", async () => {
    const source = { kind: "github" as const, repo: "o/a", number: 42, url: "https://github.com/o/a/issues/42" };
    expect(await store.findTaskBySource("o/a", 42, "github")).toBeNull();
    const task = await store.createTask({ title: "t", description: "", criteria: [], repoPath: null, source });
    expect((await store.findTaskBySource("o/a", 42, "github"))?.id).toBe(task.id);
    expect(await store.findTaskBySource("o/b", 42, "github")).toBeNull();
    expect(await store.findTaskBySource("o/a", 43, "github")).toBeNull();
  });
});
