import { TestPipeline } from "@hardness/testing/pipeline";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { Pipeline } from "@hardness/application/pipeline";
import { StubStages } from "@hardness/application/pipeline";
import { freshTestDatabase } from "@hardness/testing/database";
import { previewOn } from "@hardness/testing/policies";
import { createApp } from "../../../app.ts";
import { Bus } from "../../../bus.ts";

let db: DataSource;
const stubs = new StubStages();
let pipeline: Pipeline;
const asked: unknown[] = [];
const seeded: string[] = [];
let open = true;

beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await pipeline?.shutdown();
  await db.destroy();
});
beforeEach(async () => {
  // The last test's pipeline runs its stages in the background: a stage still writing when the next test truncates deadlocks with it.
  await pipeline?.shutdown();
  await db.query("truncate tasks cascade");
  stubs.reset();
  asked.length = 0;
  seeded.length = 0;
  open = true;
  pipeline = new TestPipeline(db, stubs.runnerFor, {
    inline: false,
    policies: previewOn,
    hasConfig: () => true,
    restoreCard: {
      prOpen: async (pr) => (asked.push(pr), open),
      seed: async (task) => (seeded.push(task.branch!), { path: `/wt/${task.branch!.replaceAll("/", "-")}`, branch: task.branch! }),
    },
  });
});

const call = async (path: string) => {
  const response = await createApp({ db, pipeline, bus: new Bus() }).request(path, { method: "POST" });
  return { status: response.status, body: (await response.json()) as Record<string, unknown> };
};

/** A feature card that delivered PR #2384 and was archived as `pr_closed`, its workspace gone. */
async function archivedCard(reason = "pr_closed") {
  const task = await pipeline.createTask({ title: "Evaluation lambda", repoPath: "/r/discover" });
  const [run] = (await db.query("insert into stage_runs (id, task_id, stage, attempt, status, started_at, ended_at) values (gen_random_uuid(), $1, 'delivering', 1, 'passed', now(), now()) returning id", [task.id])) as Array<{ id: string }>;
  await db.query("insert into events (task_id, stage_run_id, kind, payload, at) values ($1, $2, 'stage.finished', $3, now())", [task.id, run!.id, JSON.stringify({ stage: "delivering", detail: { prNumber: 2384 } })]);
  await db.query("update tasks set state = 'archived', \"archiveReason\" = $2, branch = 'story/DISC-53', worktree_path = null where id = $1", [task.id, reason]);
  return task;
}

describe("POST /tasks/:id/restore", () => {
  it("brings back a card archived as closed whose PR GitHub says is open: its workspace made again at the PR's head, at its ship watch", async () => {
    const task = await archivedCard();
    const done = await call(`/tasks/${task.id}/restore`);
    expect(done.status).toBe(200);
    expect(done.body).toMatchObject({ state: "awaiting_ship", worktreePath: "/wt/story-DISC-53" });
    expect(asked).toEqual([{ repoPath: "/r/discover", number: 2384 }]);
    expect(seeded).toEqual(["story/DISC-53"]);
  });

  it("refuses, and leaves the card archived with no workspace made, when GitHub does not say the PR is open", async () => {
    const task = await archivedCard();
    open = false;
    const refused = await call(`/tasks/${task.id}/restore`);
    expect(refused).toMatchObject({ status: 409, body: { error: "not_restorable" } });
    expect(seeded).toEqual([]);
    expect((await pipeline.get(task.id)).state).toBe("archived");
  });

  it("refuses a card archived for another reason, and one that is not archived", async () => {
    const rejected = await archivedCard("rejected");
    expect(await call(`/tasks/${rejected.id}/restore`)).toMatchObject({ status: 409, body: { error: "not_restorable" } });
    const running = await pipeline.createTask({ title: "Login page" });
    expect(await call(`/tasks/${running.id}/restore`)).toMatchObject({ status: 409, body: { error: "not_restorable" } });
    expect(asked).toEqual([]);
  });
});
