// The board's merge routes: POST /tasks/:id/merge and /unmerge.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { type Pipeline, StubStages } from "@hardness/application/pipeline";
import { freshTestDatabase } from "@hardness/testing/database";
import { createApp } from "../../../app.ts";
import { Bus } from "../../../bus.ts";

let db: DataSource;
const stubs = new StubStages();
let pipeline: Pipeline;

beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks cascade");
  stubs.reset();
  pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, hasConfig: () => true });
});

const gh = { kind: "github", repo: "o/a", number: 1, url: "https://github.com/o/a/issues/1" } as const;
const slack = { kind: "slack", channel: "C1", ts: "1.2", permalink: "https://example.slack.com/archives/C1/p12" } as const;
const ghDup = { kind: "github", repo: "o/a", number: 2, url: "https://github.com/o/a/issues/2" } as const;
const pair = async () => {
  const kept = await pipeline.createTask({ title: "Secret roadmap item", source: gh, repoPath: "/r/a", reporter: { id: "alice", channel: "github" } });
  const dup = await pipeline.createTask({ title: "Checkout broken", description: "it fails", source: slack, sources: [ghDup], repoPath: "/r/a", reporter: { id: "U2", channel: "slack" } });
  return { kept, dup };
};

describe("the board's merge routes", () => {
  const app = () => createApp({ db, pipeline, bus: new Bus() });
  const post = (path: string, body: unknown) => app().request(path, { method: "POST", body: JSON.stringify(body), headers: { "content-type": "application/json" } });
  it("POST /tasks/:id/merge and /unmerge", async () => {
    const { kept, dup } = await pair();
    expect((await post(`/tasks/${dup.id}/merge`, { into: kept.id })).status).toBe(200);
    expect((await post(`/tasks/${dup.id}/merge`, { into: kept.id })).status).toBe(409);
    expect((await post(`/tasks/${dup.id}/merge`, {})).status).toBe(400);
    const undone = await post(`/tasks/${dup.id}/unmerge`, {});
    expect(undone.status).toBe(200);
    expect(((await undone.json()) as { title: string }).title).toBe("Checkout broken");
  });
});
