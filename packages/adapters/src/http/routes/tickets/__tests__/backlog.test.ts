// The shared backlog's route over HTTP: what it refuses before the backlog sees it.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { PgBacklogStore } from "@adapters/persistence/tickets/backlog-store.ts";
import { Pipeline, StubStages } from "@hardness/application/pipeline";
import { Backlog } from "@hardness/application/tickets";
import { freshTestDatabase } from "@hardness/testing/database";
import { createApp } from "../../../app.ts";
import { Bus } from "../../../bus.ts";

let db: DataSource;
const stubs = new StubStages();
let pipeline: Pipeline;
let backlog: Backlog;

beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks cascade");
  await db.query("truncate backlog_items");
  stubs.reset();
  pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, hasConfig: () => true });
  backlog = new Backlog({ store: new PgBacklogStore(db), pipeline, staleDays: 14 });
});

const app = () => createApp({ db, pipeline, bus: new Bus(), backlog });
const call = async (method: string, path: string, body?: unknown) => {
  const response = await app().request(path, { method, ...(body === undefined ? {} : { body: JSON.stringify(body), headers: { "content-type": "application/json" } }) });
  return { status: response.status, body: (await response.json()) as any };
};
const top = { who: 3, what: 3, impact: 3, time: 3, demand: 1 };

describe("the backlog routes", () => {
  it("refuses a body that is not bounded", async () => {
    expect((await call("POST", "/backlog", { title: "", scores: top, size: "M" })).status).toBe(400);
    expect((await call("POST", "/backlog", { title: "x", scores: { ...top, who: 9 }, size: "M" })).status).toBe(400);
  });
});
