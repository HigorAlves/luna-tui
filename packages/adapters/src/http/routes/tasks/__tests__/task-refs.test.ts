// What a task carries for the board's rows: its identifier, its project and labels as references, its comment and subtask counts, and the card's facts (criteria met, Build's phase, the Evidence Pack).
// Read-only projections: the list answers them with a fixed number of queries, however many tasks it lists.
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { PgTaskStore } from "@adapters/persistence/tasks/task-store.ts";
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

/** Rows the machine would have written: a plan gate that maps criteria to cases, a Verify run's verdicts, Build's slices, an Evidence Pack. */
const plan = (id: string, requested: object) => db.query("insert into approvals (task_id, kind, requested) values ($1, 'awaiting_approval', $2)", [id, JSON.stringify(requested)]);
const run = (id: string, stage: string, cases: object | null = null) => db.query("insert into stage_runs (task_id, stage, attempt, status, cases, started_at, ended_at) values ($1, $2, 1, 'passed', $3, now(), now())", [id, stage, cases === null ? null : JSON.stringify(cases)]);
/** The card is in Build: only then does it show Build's phase. */
const building = (id: string) => db.query("update tasks set state = 'implementing' where id = $1", [id]);
const event = (id: string, kind: string, payload: object) => db.query("insert into events (task_id, kind, payload) values ($1, $2, $3)", [id, kind, JSON.stringify(payload)]);
const pack = (id: string, commitSha: string, media: number) => db.query("update tasks set evidence = $2 where id = $1", [id, JSON.stringify({ summary: "s", format: "captures", scenarios: [], findings: [], outOfMap: [], risk: "low", rollback: "revert", howToVerify: "run it", at: new Date().toISOString(), commitSha, media: Array.from({ length: media }, (_, i) => ({ kind: "screenshot", label: `m${i}`, url: `/m${i}` })) })]);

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

  it("count the criteria the Verify run passed, by the rule criteriaStatus uses", async () => {
    const t = await w.ticket({ criteria: ["c1", "c2", "c3"] });
    await plan(t.id, { brief: "b", criteria: ["c1", "c2"], cases: [{ title: "t1", criterion: "c1" }, { title: "t2", criterion: "c2" }, { title: "t3", criterion: "c2" }] });
    await run(t.id, "verifying", [{ title: "t1", ok: true }, { title: "t2", ok: true }, { title: "t3", ok: false }]);
    const detail = (await w.call("GET", `/tasks/${t.id}`)).body;
    const listed = (await w.call("GET", "/tasks")).body.find((row: { id: string }) => row.id === t.id);
    for (const task of [detail.task, listed]) expect(task).toMatchObject({ criteriaDone: 1, criteriaTotal: 3 });
    expect(detail.criteriaStatus.filter((c: { verdict: string }) => c.verdict === "pass")).toHaveLength(1);
  });

  it("count none done once a newer build has started, on the card as in the detail", async () => {
    const t = await w.ticket({ criteria: ["c1"] });
    await plan(t.id, { brief: "b", criteria: ["c1"], cases: [{ title: "t1", criterion: "c1" }] });
    await run(t.id, "implementing");
    await run(t.id, "verifying", [{ title: "t1", ok: true }]);
    expect(await w.task(t.id)).toMatchObject({ criteriaDone: 1 });
    await run(t.id, "implementing");
    const detail = (await w.call("GET", `/tasks/${t.id}`)).body;
    const listed = (await w.call("GET", "/tasks")).body.find((row: { id: string }) => row.id === t.id);
    for (const task of [detail.task, listed]) expect(task).toMatchObject({ criteriaDone: 0, criteriaTotal: 1 });
    expect(detail.tests.totals).toEqual({ passed: 0, failed: 0, pending: 1 });
  });

  it("count the ticket's own criteria with none done before any plan", async () => {
    const t = await w.ticket({ criteria: ["a", "b"] });
    expect((await w.task(t.id))).toMatchObject({ criteriaDone: 0, criteriaTotal: 2, buildPhase: null, evidenceSummary: null });
  });

  it("name Build's phase: the slices it committed of the plan's steps, and the slice it is on", async () => {
    const t = await w.ticket();
    expect((await w.task(t.id)).buildPhase).toBeNull();
    await plan(t.id, { brief: "b", plan: { steps: [{ description: "Parse" }, { description: "Render" }, { description: "Ship" }] } });
    expect((await w.task(t.id)).buildPhase).toBeNull();
    await run(t.id, "implementing");
    await building(t.id);
    expect((await w.task(t.id)).buildPhase).toEqual({ n: 0, of: 3, name: "Parse" });
    await event(t.id, "stage.slice.red", { id: 1, title: "Parse" });
    await event(t.id, "stage.slice.committed", { id: 1, title: "Parse", commit: "abc1234" });
    await event(t.id, "stage.slice.green", { id: 2, title: "Render" });
    const listed = (await w.call("GET", "/tasks")).body.find((row: { id: string }) => row.id === t.id);
    expect(listed.buildPhase).toEqual({ n: 1, of: 3, name: "Render" });
    expect(await w.task(t.id)).toMatchObject({ buildPhase: { n: 1, of: 3, name: "Render" } });
    // Past Build there is no phase to show: the card's Build is done.
    await db.query("update tasks set state = 'awaiting_ship' where id = $1", [t.id]);
    expect((await w.task(t.id)).buildPhase).toBeNull();
  });

  it("count the Evidence Pack's media, and say it is seen once the person gave feedback on that pack", async () => {
    const t = await w.ticket();
    expect((await w.task(t.id)).evidenceSummary).toBeNull();
    await pack(t.id, "abcdef1234", 3);
    expect((await w.task(t.id)).evidenceSummary).toEqual({ count: 3, seen: false });
    expect((await w.call("POST", `/tasks/${t.id}/evidence/feedback`, { useful: true })).status).toBe(200);
    expect((await w.task(t.id)).evidenceSummary).toEqual({ count: 3, seen: true });
    await pack(t.id, "fedcba9876", 4);
    expect((await w.call("GET", "/tasks")).body.find((row: { id: string }) => row.id === t.id).evidenceSummary).toEqual({ count: 4, seen: false });
  });

  it("show up to three thumbnails of the latest pack's media by the evidence route, never a path", async () => {
    const t = await w.ticket();
    expect((await w.task(t.id)).evidenceThumbs).toEqual([]);
    const media = [
      { kind: "har", label: "network", url: "/runs/a/files/n.har" },
      { kind: "cover", label: "Cover", url: "/runs/a/files/cover.png" },
      { kind: "screenshot", label: "Before", url: "relative/b.png", localPath: "/runs/a/files/b.png" },
      { kind: "video", label: "Walkthrough", url: "http://x/v.mp4", localPath: "/runs/a/files/v.mp4" },
      { kind: "screenshot", label: "After", url: "/runs/a/files/after.png" },
      { kind: "screenshot", label: "Remote only", url: "https://cdn/x.png" },
    ];
    await db.query("update tasks set evidence = $2 where id = $1", [t.id, JSON.stringify({ summary: "s", format: "captures", scenarios: [], findings: [], outOfMap: [], risk: "low", rollback: "r", howToVerify: "h", at: new Date().toISOString(), commitSha: "abcdef1234", media })]);
    const listed = (await w.call("GET", "/tasks")).body.find((row: { id: string }) => row.id === t.id);
    // The pictures first (the video only when there is room), in the pack's order; the index is the file's place in the pack, which the evidence route serves.
    expect(listed.evidenceThumbs).toEqual([
      { href: `/tasks/${t.id}/evidence/abcdef1234/1`, kind: "cover", label: "Cover" },
      { href: `/tasks/${t.id}/evidence/abcdef1234/2`, kind: "screenshot", label: "Before" },
      { href: `/tasks/${t.id}/evidence/abcdef1234/4`, kind: "screenshot", label: "After" },
    ]);
    expect(JSON.stringify(listed.evidenceThumbs)).not.toContain("/runs/");
    expect((await w.task(t.id)).evidenceThumbs).toEqual(listed.evidenceThumbs);
  });

  it("name the first failing check of the latest CI watch, and none once a later watch passed", async () => {
    const t = await w.ticket();
    expect((await w.task(t.id)).failedCheck).toBeNull();
    const watch = (checks: object[]) => event(t.id, "stage.finished", { stage: "ci_watch", status: "failed", detail: { checks } });
    await watch([{ name: "lint", state: "SUCCESS" }, { name: "unit tests", state: "FAILURE" }, { name: "e2e", state: "FAILURE" }]);
    expect((await w.call("GET", "/tasks")).body.find((row: { id: string }) => row.id === t.id).failedCheck).toBe("unit tests");
    expect((await w.task(t.id)).failedCheck).toBe("unit tests");
    await watch([{ name: "lint", state: "SUCCESS" }, { name: "unit tests", state: "SUCCESS" }]);
    expect((await w.task(t.id)).failedCheck).toBeNull();
    // A watch that kept no names (counts only) says nothing, and a failing run of another stage is not a check.
    await watch([]);
    await event(t.id, "stage.finished", { stage: "implementing", status: "failed", detail: { checks: [{ name: "x", state: "FAILURE" }] } });
    expect((await w.task(t.id)).failedCheck).toBeNull();
  });

  it("say what the running stage does now: its newest line since it started, and nothing once it cleared the line or no stage runs", async () => {
    const t = await w.ticket();
    const activity = async () => {
      const listed = (await w.call("GET", "/tasks")).body.find((row: { id: string }) => row.id === t.id).activity;
      expect((await w.task(t.id)).activity).toEqual(listed);
      return listed;
    };
    expect(await activity()).toBeNull();
    // A line an earlier run said, before the running one started, is not what it does now.
    await db.query("insert into events (task_id, kind, payload, at) values ($1, 'stage.activity', $2, now() - interval '2 minutes')", [t.id, JSON.stringify({ label: "Rebasing onto main" })]);
    await db.query("insert into stage_runs (task_id, stage, attempt, status, started_at) values ($1, 'awaiting_ship', 1, 'running', now() - interval '1 minute')", [t.id]);
    expect(await activity()).toBeNull();
    await event(t.id, "stage.activity", { label: "Merging main: lint on the merged tree (1 of 3)" });
    expect(await activity()).toEqual({ label: "Merging main: lint on the merged tree (1 of 3)", at: expect.stringMatching(/^\d{4}-\d\d-\d\dT/) });
    await event(t.id, "stage.activity", { label: null });
    expect(await activity()).toBeNull();
    await event(t.id, "stage.activity", { label: "Fixing CI: unit tests" });
    expect((await activity()).label).toBe("Fixing CI: unit tests");
    await db.query("update stage_runs set status = 'passed', ended_at = now() where task_id = $1", [t.id]);
    expect(await activity()).toBeNull();
  });

  it("say what the Ship watch waits for, only while the card is in Ship and the running watch said it", async () => {
    const t = await w.ticket();
    const wait = async () => {
      const listed = (await w.call("GET", "/tasks")).body.find((row: { id: string }) => row.id === t.id).shipWait;
      expect((await w.task(t.id)).shipWait).toEqual(listed);
      return listed;
    };
    await db.query("update tasks set state = 'awaiting_ship' where id = $1", [t.id]);
    await db.query("insert into stage_runs (task_id, stage, attempt, status, started_at) values ($1, 'awaiting_ship', 1, 'running', now() - interval '1 minute')", [t.id]);
    expect(await wait()).toBeNull();
    await event(t.id, "stage.ship_waiting", { ready: false, why: "CI is pending" });
    expect(await wait()).toMatchObject({ ready: false, why: "CI is pending" });
    await event(t.id, "stage.ship_waiting", { ready: true, why: "ready; auto-merge is off, so a person merges it" });
    expect(await wait()).toMatchObject({ ready: true, why: "ready; auto-merge is off, so a person merges it" });
    await db.query("update tasks set state = 'shipping' where id = $1", [t.id]);
    expect(await wait()).toBeNull();
  });

  it("answer the list with the same queries for 1 task as for 50, card facts included", async () => {
    const make = async () => {
      const t = await w.ticket({ criteria: ["c1"] });
      await plan(t.id, { brief: "b", criteria: ["c1"], cases: [{ title: "t1", criterion: "c1" }], plan: { steps: [{ description: "Parse" }] } });
      await run(t.id, "implementing");
      await run(t.id, "verifying", [{ title: "t1", ok: true }]);
      await building(t.id);
      await event(t.id, "stage.slice.committed", { id: 1, title: "Parse" });
      await pack(t.id, "abcdef1234", 2);
      await event(t.id, "evidence.feedback", { useful: true, format: "text", sha: "abcdef1" });
      await event(t.id, "stage.finished", { stage: "ci_watch", status: "failed", detail: { checks: [{ name: "unit tests", state: "FAILURE" }] } });
    };
    await make();
    const one = await queriesDuring(async () => expect((await w.call("GET", "/tasks")).body).toHaveLength(1));
    for (let i = 0; i < 49; i++) await make();
    const fifty = await queriesDuring(async () => {
      const body = (await w.call("GET", "/tasks")).body;
      expect(body).toHaveLength(50);
      expect(body.every((row: { criteriaDone: number; buildPhase: unknown; evidenceSummary: unknown; evidenceThumbs: unknown[]; failedCheck: string | null }) => row.criteriaDone === 1 && row.buildPhase !== null && row.evidenceSummary !== null && row.evidenceThumbs.length === 2 && row.failedCheck === "unit tests")).toBe(true);
    });
    expect(fifty).toBe(one);
  });

  it("leave the ui-designer's slices out of Build's phase, as the Build report does", async () => {
    const t = await w.ticket();
    await plan(t.id, { brief: "b", plan: { steps: [{ description: "Parse" }, { description: "Render" }] } });
    await run(t.id, "implementing");
    await building(t.id);
    await event(t.id, "stage.slice.committed", { id: 1, title: "Design", by: "ui-designer" });
    await event(t.id, "stage.slice.green", { id: 2, title: "Render" });
    await event(t.id, "stage.slice.red", { id: 3, title: "Styled", by: "ui-designer" });
    expect((await w.task(t.id)).buildPhase).toEqual({ n: 0, of: 2, name: "Render" });
  });

  it("start Build's phase again from a new plan", async () => {
    const t = await w.ticket();
    await plan(t.id, { brief: "b", plan: { steps: [{ description: "Parse" }] } });
    await run(t.id, "implementing");
    await building(t.id);
    await event(t.id, "stage.slice.committed", { id: 1, title: "Parse" });
    expect((await w.task(t.id)).buildPhase).toEqual({ n: 1, of: 1, name: "Parse" });
    await plan(t.id, { brief: "b2", plan: { steps: [{ description: "One" }, { description: "Two" }] } });
    expect((await w.task(t.id)).buildPhase).toEqual({ n: 0, of: 2, name: "One" });
  });

  it("read each task's latest gates only, and no correlated subquery over its events", async () => {
    const t = await w.ticket();
    for (const brief of ["a", "b", "c"]) await plan(t.id, { brief, criteria: ["x"], cases: [{ title: "t", criterion: "x" }] });
    await event(t.id, "stage.slice.committed", { id: 1, title: "Parse" });
    const asked: Array<{ sql: string; params: unknown[] }> = [];
    const logger = db.logger;
    (db as { logger: unknown }).logger = { ...logger, logQuery: (sql: string, params?: unknown[]) => void asked.push({ sql, params: params ?? [] }), logQueryError: () => {}, logQuerySlow: () => {}, logSchemaBuild: () => {}, logMigration: () => {}, log: () => {} };
    let rows: Awaited<ReturnType<PgTaskStore["cardRows"]>>;
    try {
      rows = await new PgTaskStore(db).cardRows([t.id]);
    } finally {
      (db as { logger: unknown }).logger = logger;
    }
    expect(rows.approvals).toHaveLength(1);
    const overEvents = asked.filter((q) => /from events/i.test(q.sql));
    expect(overEvents.length).toBeGreaterThan(0);
    for (const q of overEvents) {
      const plan = ((await db.query(`explain ${q.sql}`, q.params)) as Array<Record<string, string>>).map((r) => r["QUERY PLAN"]).join("\n");
      expect(plan, q.sql).not.toMatch(/SubPlan/);
    }
  });
});
