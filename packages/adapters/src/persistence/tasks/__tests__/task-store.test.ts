import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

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

describe("PgTaskStore: the time of a decision", () => {
  it("is the database's clock, as a run's start and end are: the pipeline compares them, and two clocks differ by milliseconds", async () => {
    const task = await store.createTask({ title: "t", description: "", criteria: [], repoPath: null, source: { kind: "github" as const, repo: "o/a", number: 7, url: "https://github.com/o/a/issues/7" } });
    // A process clock that is plainly wrong: a decision stamped by it would say 2001.
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2001-01-01T00:00:00Z"));
    try {
      await store.withTaskLock(task.id, async (_task, tx) => {
        await tx.insertApproval({ taskId: task.id, kind: "escalated", requested: {} });
        const open = await tx.findOpenApproval(task.id);
        await tx.decideApproval(open!, { decision: "approved", reason: null, response: null });
      });
    } finally {
      vi.useRealTimers();
    }
    const [approval] = await store.listApprovals(task.id);
    expect(approval!.decidedAt!.getFullYear()).toBeGreaterThan(2020);
  });
});
