// The detail holds only what the machine knows of a task's pull request and calls no GitHub; `GET /tasks/:id/pr` reads it live, lightly and within a time.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { PrDetail, PrFacts } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { Pipeline } from "@hardness/application/pipeline";
import type { PrDeskPort } from "@hardness/application/github";
import { StubStages } from "@hardness/application/pipeline";
import { freshTestDatabase } from "@hardness/testing/database";
import { createApp } from "../../../app.ts";
import { Bus } from "../../../bus.ts";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks cascade");
});

const facts = { url: "https://github.com/acme/app/pull/7", isDraft: false, headRef: "luna/14", baseRef: "main", reviewDecision: "APPROVED", mergeable: "MERGEABLE", checks: { state: "success", passed: 4, total: 4, failed: [], all: [] }, unresolvedThreads: 0 } as unknown as PrFacts;

/** A desk that counts every call, and answers (or not) as told. */
function spyDesk(light: PrDeskPort["light"]) {
  const calls: string[] = [];
  const desk = {
    detail: async () => (calls.push("detail"), {} as PrDetail),
    light: async (repo: string, number: number) => (calls.push("light"), light(repo, number)),
    lookup: async () => (calls.push("lookup"), null),
  } as unknown as PrDeskPort;
  return { desk, calls };
}

async function world(desk: PrDeskPort | undefined) {
  const pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true });
  const app = createApp({ db, pipeline, bus: new Bus(), ...(desk ? { prDesk: desk } : {}) });
  const task = await pipeline.createTask({ title: "Fix the cart", description: "", criteria: [], repoPath: null, source: { kind: "luna", by: "person" }, repo: "github.com/acme/app", branch: "luna/14" } as never);
  const json = async (path: string) => (await (await app.request(path)).json()) as Record<string, any>;
  const opened = (number: number) => db.query("insert into events (task_id, kind, payload) values ($1, 'stage.pr.opened', $2)", [task.id, { url: `https://github.com/acme/app/pull/${number}`, number }]);
  return { detail: () => json(`/tasks/${task.id}`), pr: () => json(`/tasks/${task.id}/pr`), opened };
}

describe("a task's pull request on its detail", () => {
  it("is what the machine holds locally, and makes no call to GitHub, whatever the task has", async () => {
    const { desk, calls } = spyDesk(async () => ({ state: "open", facts }));
    const w = await world(desk);
    expect((await w.detail()).pr).toBeNull();
    await w.opened(7);
    const detail = await w.detail();
    expect(detail.pr).toEqual({ repo: "acme/app", number: 7, url: "https://github.com/acme/app/pull/7", state: "open", headRef: "luna/14", baseRef: null });
    expect(detail.problems).toBeUndefined();
    expect(calls).toEqual([]);
  });

  it("is the same on a machine with no GitHub connection", async () => {
    const w = await world(undefined);
    await w.opened(7);
    expect((await w.detail()).pr).toMatchObject({ number: 7 });
  });
});

describe("GET /tasks/:id/pr", () => {
  it("reads the live facts, lightly: no thread, no review and no file, and a branch lookup only for a task with no pull request", async () => {
    const { desk, calls } = spyDesk(async () => ({ state: "merged", facts }));
    const w = await world(desk);
    expect(await w.pr()).toEqual({ pr: null, at: null, problems: [] });
    expect(calls).toEqual(["lookup"]);
    await w.opened(7);
    const answer = await w.pr();
    expect(answer.pr).toMatchObject({ repo: "acme/app", number: 7, state: "merged", checks: { state: "passing", passed: 4, total: 4 }, reviewDecision: "approved", mergeable: "mergeable" });
    expect(calls).toEqual(["lookup", "light"]);
    await w.pr();
    expect(calls).toEqual(["lookup", "light"]);
  });

  it("is null and a pr_unreadable problem when GitHub fails", async () => {
    const failing = await world(spyDesk(async () => Promise.reject(new Error("GitHub is down"))).desk);
    await failing.opened(7);
    expect(await failing.pr()).toEqual({ pr: null, at: null, problems: [{ code: "pr_unreadable", message: "the pull request could not be read: GitHub is down" }] });
  });

  it("is 404 for a task that is not there", async () => {
    const app = createApp({ db, pipeline: new TestPipeline(db, new StubStages().runnerFor, { inline: true }), bus: new Bus() });
    expect((await app.request("/tasks/11111111-1111-4111-8111-111111111111/pr")).status).toBe(404);
  });
});
