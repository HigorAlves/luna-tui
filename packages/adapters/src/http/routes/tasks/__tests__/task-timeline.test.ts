// `GET /tasks/:id/timeline` over a real database: the journey of a task driven through its gates by the stub stages.
import type { DataSource } from "typeorm";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";
import { emptyPlanner, ticketsWorld } from "@hardness/testing/tickets-world";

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

// The messages the bus is still told of (each reads the task) are not left to run into the next test's truncate.
afterEach(async () => {
  for (let seen = -1, i = 0; i < 50 && seen !== w.messages.length; i++) {
    seen = w.messages.length;
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
});

type Entry = { id: string; kind: string; text: string; at: string };
type Stage = { stage: string; entries?: Entry[]; durationMs: number; current: boolean; start: string; end: string | null };
const timeline = async (id: string, query = "") => w.call("GET", `/tasks/${id}/timeline${query}`);
const entriesOf = (body: { stages: Stage[] }): Entry[] => body.stages.flatMap((s) => s.entries ?? []);

/** A task through triage and the plan gate, sent back once, approved, with a comment. */
async function journey() {
  const t = await w.ticket({ title: "Hook state", criteria: ["c1"] });
  await w.call("POST", `/tasks/${t.id}/start`);
  await w.call("POST", `/tasks/${t.id}/decision`, { decision: "sent_back", reason: "Cover SessionEnd too" });
  await w.call("POST", `/tasks/${t.id}/comments`, { body: "Looks right to me" }, w.key());
  await w.call("POST", `/tasks/${t.id}/decision`, { decision: "approved" });
  // The stub stages run on after the approval: the test goes on when they have reached the release question, so nothing writes into the next test's tables.
  for (let i = 0; i < 100 && (await w.task(t.id)).state !== "awaiting_ship"; i++) await new Promise((resolve) => setTimeout(resolve, 50));
  expect((await w.task(t.id)).state).toBe("awaiting_ship");
  // And what they log after the move has been logged.
  for (let seen = -1, i = 0; i < 100; i++) {
    const now = (await w.pipeline.events(t.id)).length;
    if (now === seen) break;
    seen = now;
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  return t.id;
}

describe("GET /tasks/:id/timeline", () => {
  it("spends the wall clock on four things that add up to it, and lists the stages in order", async () => {
    const id = await journey();
    const { status, body } = await timeline(id, "?view=everything");
    expect(status).toBe(200);
    const { agentsMs, onYouMs, waitingForStartMs, notTriagedMs, wallMs } = body.totals;
    expect(agentsMs + onYouMs + waitingForStartMs + notTriagedMs).toBe(wallMs);
    expect(wallMs).toBeGreaterThan(0);
    expect(body.stages[0]).toMatchObject({ stage: "Intake", by: { kind: "person", name: "you" } });
    const starts = body.stages.map((s: Stage) => Date.parse(s.start));
    expect([...starts].sort((a, b) => a - b)).toEqual(starts);
    expect(body.stages.at(-1)).toMatchObject({ current: true, end: null });
    expect(body.since).toBe((await w.task(id)).createdAt);
  });

  it("holds an entry for every event of the task, not the last 50, whatever its kind", async () => {
    const id = await journey();
    // More events than the detail's window.
    for (let i = 0; i < 60; i++) await db.query("insert into events (task_id, kind, payload) values ($1, $2, '{}')", [id, i === 0 ? "weird.kind" : "stage.note"]);
    const all = (await w.pipeline.events(id)).length;
    expect(all).toBeGreaterThan(60);
    const { body } = await timeline(id, "?view=everything&limit=200");
    const ids = new Set(entriesOf(body).map((e) => e.id));
    for (const event of await w.pipeline.events(id)) expect(ids.has(`e${event.id}`)).toBe(true);
    expect(entriesOf(body).find((e) => e.text === "Weird kind")).toMatchObject({ kind: "other" });
  });

  it("tells the plan sent back, the comment and the waits, in the machine's words", async () => {
    const id = await journey();
    const entries = entriesOf((await timeline(id, "?view=everything")).body);
    expect(entries.find((e) => e.kind === "sent_back")).toMatchObject({ text: "Sent the plan back", quote: "Cover SessionEnd too", tone: "back" });
    expect(entries.find((e) => e.kind === "comment")).toMatchObject({ quote: "Looks right to me" });
    expect(entries.find((e) => e.kind === "approved")).toMatchObject({ text: "Approved the plan" });
    expect(entries.filter((e) => e.kind === "plan_ready")).toHaveLength(2);
  });

  it("shows only the current stage's entries in the stages view", async () => {
    const id = await journey();
    const { body } = await timeline(id);
    expect(body.stages.slice(0, -1).every((s: Stage) => s.entries === undefined)).toBe(true);
    expect(body.stages.at(-1).entries).toBeDefined();
  });

  it("pages back with a cursor: each entry once, in the order of the whole, the same on every walk", async () => {
    const id = await journey();
    const whole = entriesOf((await timeline(id, "?view=everything&limit=200")).body).map((e) => e.id);
    expect(whole.length).toBeGreaterThan(6);
    const walk = async () => {
      const pages: string[][] = [];
      let before: string | null = null;
      do {
        const { body } = await timeline(id, `?view=everything&limit=4${before ? `&before=${before}` : ""}`);
        pages.unshift(entriesOf(body).map((e) => e.id));
        before = body.nextCursor;
      } while (before);
      return pages.flat();
    };
    const once = await walk();
    expect(once).toEqual(whole);
    expect(await walk()).toEqual(once);
  });

  it("answers 404 for a task that is not there and 400 for a cursor or limit it did not give", async () => {
    const id = await journey();
    expect((await timeline("11111111-1111-4111-8111-111111111111")).status).toBe(404);
    expect((await timeline(id, "?before=nonsense")).status).toBe(400);
    expect((await timeline(id, "?limit=201")).status).toBe(400);
    expect((await timeline(id, "?view=nothing")).status).toBe(400);
  });

  it("gives each stage its line and the phrase for how the card came in", async () => {
    const id = await journey();
    const { body } = await timeline(id);
    const stages = body.stages as Array<{ stage: string; summary: string | null; by: { name: string; how: string } }>;
    expect(stages[0]).toMatchObject({ stage: "Intake", by: { how: "created by you" } });
    expect(stages[0]!.summary).toMatch(/^Captured from /);
    expect(stages.every((s) => s.summary === null || typeof s.summary === "string")).toBe(true);
    expect(stages.map((s) => s.summary).join(" ")).toContain("plan sent back once");
    expect(stages.every((s) => s.by.how.length > 0)).toBe(true);
  });

  it("reads a draft a person cancelled by moving it to Done as the person's Cancel", async () => {
    const t = await w.ticket({ title: "Never mind" });
    expect((await w.call("POST", `/tasks/${t.id}/move`, { to: "Done", confirm: true }, w.at(t.seq))).status).toBe(200);
    expect((await timeline(t.id)).body.stages.at(-1)).toMatchObject({ stage: "Done", by: { kind: "person", name: "you", how: "your Cancel" } });
  });

  it("puts a waiting ticket's place in the line on its open wait for a slot, in the order the tickets joined", async () => {
    const [first, second] = [await w.ticket({ title: "first" }), await w.ticket({ title: "second" })];
    const ago = (minutes: number) => new Date(Date.now() - minutes * 60_000);
    await db.query("update tasks set state = 'triage', queued = true, created_at = $2, queued_at = $3 where id = $1", [first.id, ago(120), ago(100)]);
    await db.query("update tasks set state = 'triage', queued = true, created_at = $2, queued_at = $3 where id = $1", [second.id, ago(120), ago(90)]);
    const place = async (id: string) => entriesOf((await timeline(id, "?view=everything")).body).find((e) => e.kind === "waiting_for_start") as (Entry & { queuePosition: number | null }) | undefined;
    expect(await place(first.id)).toMatchObject({ queuePosition: 1 });
    expect(await place(second.id)).toMatchObject({ queuePosition: 2 });
    expect((await timeline(second.id)).body.stages.at(-1).summary).toMatch(/2nd in the queue/);
  });

  it("is a journey with only an Intake stage, and nothing lost, for a task never started", async () => {
    const t = await w.ticket({ title: "Idle" });
    const { body } = await timeline(t.id, "?view=everything");
    expect(body.stages).toHaveLength(1);
    expect(body.stages[0]).toMatchObject({ stage: "Intake", current: true });
    expect(body.totals.notTriagedMs).toBe(body.totals.wallMs);
    expect(body.next).toEqual({ stage: "Triage", when: "when the card is started" });
  });
});
