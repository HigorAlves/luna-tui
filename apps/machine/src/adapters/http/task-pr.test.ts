// `GET /tasks/:id` shows the task's pull request as GitHub says it now, merged and closed ones too; a read that fails is null and a problem, never an error.
import type { PrDetail } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { Pipeline } from "../../application/pipeline.ts";
import type { PrDeskPort } from "../../application/pr-desk.ts";
import { StubStages } from "../../application/stages/stubs.ts";
import { freshTestDatabase } from "../../test/database.ts";
import { createApp } from "./app.ts";
import { Bus } from "./bus.ts";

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

const detail = (state: PrDetail["state"]): PrDetail =>
  ({
    repo: "acme/app",
    number: 7,
    state,
    facts: { url: "https://github.com/acme/app/pull/7", isDraft: false, headRef: "luna/14", baseRef: "main", reviewDecision: "APPROVED", mergeable: "MERGEABLE", checks: { state: "success", passed: 4, total: 4, failed: [], all: [] }, unresolvedThreads: 0 },
    threads: [],
    reviews: [],
    files: [],
  }) as unknown as PrDetail;

async function world(desk: Partial<PrDeskPort> | undefined) {
  const pipeline = new Pipeline(db, new StubStages().runnerFor, { inline: true });
  const app = createApp({ db, pipeline, bus: new Bus(), ...(desk ? { prDesk: desk as PrDeskPort } : {}) });
  const task = await pipeline.createTask({ title: "Fix the cart", description: "", criteria: [], repoPath: null, source: { kind: "luna", by: "person" }, repo: "github.com/acme/app", branch: "luna/14" } as never);
  const get = async () => (await (await app.request(`/tasks/${task.id}`)).json()) as { pr: unknown; problems: unknown[] };
  const opened = (number: number) => db.query("insert into events (task_id, kind, payload) values ($1, 'stage.pr.opened', $2)", [task.id, { url: `https://github.com/acme/app/pull/${number}`, number }]);
  return { get, opened };
}

describe("a task's pull request on its detail", () => {
  it("is null, with no problem, when the task has none", async () => {
    const w = await world({ detail: async () => detail("open"), lookup: async () => null });
    expect(await w.get()).toMatchObject({ pr: null, problems: [] });
  });

  it("is still there once it merged", async () => {
    const asked: string[] = [];
    const w = await world({ detail: async (repo, number) => (asked.push(`${repo}#${number}`), detail("merged")), lookup: async () => null });
    await w.opened(7);
    expect(await w.get()).toMatchObject({ pr: { repo: "acme/app", number: 7, state: "merged", checks: { state: "passing", passed: 4, total: 4, failed: [] }, reviewDecision: "approved", mergeable: "mergeable", autoMerge: null, fixRounds: null }, problems: [] });
    expect(asked).toEqual(["acme/app#7"]);
  });

  it("is null and a problem when GitHub cannot be read, and the rest of the detail is answered", async () => {
    const w = await world({ detail: async () => Promise.reject(new Error("GitHub is down")), lookup: async () => null });
    await w.opened(7);
    const answer = await w.get();
    expect(answer.pr).toBeNull();
    expect(answer.problems).toEqual([{ code: "pr_unreadable", message: "the pull request could not be read: GitHub is down" }]);
  });

  it("is null and a problem on a machine with no GitHub connection that knows a pull request", async () => {
    const w = await world(undefined);
    await w.opened(7);
    expect(await w.get()).toMatchObject({ pr: null, problems: [{ code: "pr_unreadable" }] });
  });
});
