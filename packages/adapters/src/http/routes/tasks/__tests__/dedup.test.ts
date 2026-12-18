// POST /tasks/:id/dedup: a person's answer to the duplicate check that held a card at its gate.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { type ContextDeps, type Pipeline, StubStages } from "@hardness/application/pipeline";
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

const context: ContextDeps = { resolveRepo: async () => null, channelRepo: () => null, projectRepo: async () => null, configProject: async () => null, owners: async () => [], history: async () => [] };
/** 25 words that depend on the title's first word: cards about one thing share them, unrelated ones do not. */
const fill = (title: string) => Array.from({ length: 25 }, (_, i) => `${title.split(" ")[0]!.toLowerCase()}${i}`).join(" ");
const REPO = "/repos/a";

beforeEach(async () => {
  await db.query("truncate tasks cascade");
  stubs.reset();
  pipeline = new TestPipeline(db, stubs.runnerFor, {
    inline: true,
    hasConfig: () => true,
    contextSetup: context,
    publicBoardUrl: "https://board.example",
    truth: { learned: async () => true } as never,
    dedup: {
      // A "same" below the asking bar: the card waits at the dedup gate.
      decide: async () => ({ answer: { slot1: { choice: "same", confidence: 0.5 } }, recordId: "rec-1" }) as never,
      backlog: { list: async () => [], bump: async () => {}, unbump: async () => {} },
    },
  });
});

const make = (title: string) => pipeline.createTask({ title, description: fill(title), repoPath: REPO });

describe("POST /tasks/:id/dedup", () => {
  it("answers it; a body outside the listed ids is 400", async () => {
    const k = await make("Checkout fails when paying with card");
    const n = await make("Checkout fails when paying");
    await pipeline.start(n.id);
    const app = createApp({ db, pipeline, bus: new Bus() });
    const post = (body: unknown) => app.request(`/tasks/${n.id}/dedup`, { method: "POST", body: JSON.stringify(body), headers: { "content-type": "application/json" } });
    expect((await post({ choice: "bogus" })).status).toBe(400);
    expect((await post({ choice: "duplicate", of: ["00000000-0000-0000-0000-000000000000"] })).status).toBe(400);
    expect((await post({ choice: "duplicate", of: [k.id] })).status).toBe(200);
    expect((await post({ choice: "neither" })).status).toBe(409);
  });
});
