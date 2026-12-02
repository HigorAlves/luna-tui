// What a task carries for the board's rows: its identifier, its project and labels as references, and its comment and subtask counts.
// Read-only projections: the list answers them with a fixed number of queries, however many tasks it lists.
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { freshTestDatabase } from "../../test/database.ts";
import { emptyPlanner, ticketsWorld } from "../../test/tickets-world.ts";

let db: DataSource;
let w: ReturnType<typeof ticketsWorld>;

beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await emptyPlanner(db);
  w = ticketsWorld(db);
});

const label = async (name: string, hue: number) => (await w.call("POST", "/planner/label", { name, hue }, w.key())).body as { id: string };

/** Every query the database runs while `work` does. */
async function queriesDuring(work: () => Promise<unknown>): Promise<number> {
  let count = 0;
  const logger = db.logger;
  (db as { logger: unknown }).logger = { ...logger, logQuery: () => void count++, logQueryError: () => {}, logQuerySlow: () => {}, logSchemaBuild: () => {}, logMigration: () => {}, log: () => {} };
  try {
    await work();
  } finally {
    (db as { logger: unknown }).logger = logger;
  }
  return count;
}

describe("a task's references", () => {
  it("name its identifier, its project and its labels, and count its comments and subtasks", async () => {
    const p = await w.project("LUNA", { name: "luna-notch", hue: 210 });
    const bug = await label("bug", 10);
    const hooks = await label("hooks", 120);
    const t = await w.ticket({ projectId: p.id, labels: [bug.id, hooks.id] });
    await w.call("POST", `/tasks/${t.id}/comments`, { body: "first" }, w.key());
    await w.call("POST", `/tasks/${t.id}/comments`, { body: "second" }, w.key());
    const one = (await w.call("POST", `/tasks/${t.id}/subtasks`, { text: "a" }, w.key())).body as { id: string; seq: number };
    await w.call("POST", `/tasks/${t.id}/subtasks`, { text: "b" }, w.key());
    expect((await w.call("PATCH", `/tasks/${t.id}/subtasks/${one.id}`, { done: true }, w.at(one.seq))).status).toBe(200);

    const detail = (await w.call("GET", `/tasks/${t.id}`)).body.task;
    const listed = (await w.call("GET", "/tasks")).body.find((row: { id: string }) => row.id === t.id);
    for (const task of [detail, listed]) {
      expect(task).toMatchObject({
        identifier: "LUNA-1",
        projectId: p.id,
        projectRef: { id: p.id, name: "luna-notch", prefix: "LUNA", hue: 210 },
        commentCount: 2,
        subtaskCount: 2,
        subtasksDone: 1,
      });
      expect(task.labelRefs).toEqual(expect.arrayContaining([{ id: bug.id, name: "bug", hue: 10 }, { id: hooks.id, name: "hooks", hue: 120 }]));
      expect(task.labelRefs).toHaveLength(2);
      expect(task.labels).toEqual([bug.id, hooks.id]);
    }
  });

  it("keeps the order of the labels the task names, and leaves out a comment or subtask that was deleted", async () => {
    const a = await label("a", 1);
    const b = await label("b", 2);
    const t = await w.ticket({ labels: [b.id, a.id] });
    const comment = (await w.call("POST", `/tasks/${t.id}/comments`, { body: "x" }, w.key())).body as { id: string };
    expect((await w.call("DELETE", `/tasks/${t.id}/comments/${comment.id}`)).status).toBe(204);
    const task = (await w.call("GET", `/tasks/${t.id}`)).body.task;
    expect(task.labelRefs.map((l: { name: string }) => l.name)).toEqual(["b", "a"]);
    expect(task.commentCount).toBe(0);
  });

  it("are null and empty for a task with no project, no number and no labels", async () => {
    const t = await w.ticket();
    const task = (await w.call("GET", `/tasks/${t.id}`)).body.task;
    expect(task).toMatchObject({ identifier: null, projectRef: null, labelRefs: [], commentCount: 0, subtaskCount: 0, subtasksDone: 0 });
  });

  it("answer the list with the queries of one task however many it lists", async () => {
    const p = await w.project("LUNA");
    const l = await label("bug", 3);
    const make = async () => {
      const t = await w.ticket({ projectId: p.id, labels: [l.id] });
      await w.call("POST", `/tasks/${t.id}/comments`, { body: "c" }, w.key());
      await w.call("POST", `/tasks/${t.id}/subtasks`, { text: "s" }, w.key());
    };
    await make();
    const few = await queriesDuring(async () => expect((await w.call("GET", "/tasks")).body).toHaveLength(1));
    for (let i = 0; i < 9; i++) await make();
    const many = await queriesDuring(async () => expect((await w.call("GET", "/tasks")).body).toHaveLength(10));
    expect(many).toBe(few);
  });
});
