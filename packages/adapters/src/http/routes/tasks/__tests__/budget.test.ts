// `POST /tasks/:id/budget` (RFC 0014): a person exempts a card from the machine's ceiling, or gives it a ceiling of its own.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { previewOn } from "@hardness/testing/policies";

import { Pipeline } from "@hardness/application/pipeline";
import { StubStages } from "@hardness/application/pipeline";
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
  pipeline = new TestPipeline(db, stubs.runnerFor, { inline: true, policies: previewOn, hasConfig: () => true, budget: { taskUsd: 100 } });
});

const app = () => createApp({ db, pipeline, bus: new Bus() });
const post = async (id: string, body: unknown) => {
  const response = await app().request(`/tasks/${id}/budget`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
  return { status: response.status, body: (await response.json()) as Record<string, any> };
};

describe("POST /tasks/:id/budget", () => {
  it("sets the card's own ceiling and says the ceiling in force, on the card's JSON and in an event", async () => {
    const task = await pipeline.createTask({ title: "Login" });
    const set = await post(task.id, { ceilingUsd: 25 });
    expect(set.status).toBe(200);
    expect(set.body).toMatchObject({ ceiling: { ceilingUsd: 25 }, budget: { ceilingUsd: 25, exempt: false, grantedUsd: 0 } });
    expect((await pipeline.events(task.id)).find((e) => e.kind === "budget.set")?.payload).toMatchObject({ ceilingUsd: 25, exempt: false });
    // null takes the card's own ceiling away: the machine's applies again.
    expect((await post(task.id, { ceilingUsd: null })).body).toMatchObject({ budget: { ceilingUsd: 100, exempt: false } });
  });

  it("exempts a card and takes the exemption off again", async () => {
    const task = await pipeline.createTask({ title: "Login" });
    expect((await post(task.id, { exempt: true })).body).toMatchObject({ budget: { ceilingUsd: null, exempt: true }, ceiling: { exempt: true } });
    const back = await post(task.id, { exempt: false });
    expect(back.body).toMatchObject({ budget: { ceilingUsd: 100, exempt: false } });
    expect(back.body).not.toHaveProperty("ceiling");
  });

  it("refuses a body that is neither (400), a ceiling that is not a positive number (400) and a card that is not there (404)", async () => {
    const task = await pipeline.createTask({ title: "Login" });
    expect((await post(task.id, {})).status).toBe(400);
    expect((await post(task.id, { exempt: "yes" })).status).toBe(400);
    expect((await post(task.id, { ceilingUsd: -5 })).status).toBe(400);
    expect((await post(task.id, { ceilingUsd: 0 })).status).toBe(400);
    expect((await post(task.id, { exempt: true, ceilingUsd: 5 })).status).toBe(400);
    expect((await post("00000000-0000-4000-8000-000000000000", { exempt: true })).status).toBe(404);
  });

  it("shows the ceiling in force on every task the machine serialises", async () => {
    const task = await pipeline.createTask({ title: "Login" });
    const listed = await (await app().request("/tasks")).json();
    expect((listed as Array<Record<string, any>>).find((t) => t.id === task.id)?.budget).toEqual({ ceilingUsd: 100, exempt: false, grantedUsd: 0 });
  });
});
