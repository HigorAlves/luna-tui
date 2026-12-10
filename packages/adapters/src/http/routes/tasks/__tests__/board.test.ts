// The board in the backend over HTTP and Postgres: batches, sessions (and a restart with one), moves, budgets, and the clocks.
import { TestPipeline } from "@hardness/testing/pipeline";
import { randomUUID } from "node:crypto";

import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { Pipeline } from "@hardness/application/pipeline";
import { Sessions } from "@hardness/application/tickets";
import type { TaskRow } from "@hardness/domain/tasks";
import { DEFAULT_POLICY } from "@hardness/domain/projects";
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

const S = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const S2 = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const take = (id: string, sessionId = S) => w.call("POST", `/tasks/${id}/session`, { sessionId, agent: "claude-code", client: "luna-notch" });
const held = async (body: object = {}) => {
  const t = await w.ticket(body);
  return (await take(t.id)).body as Awaited<ReturnType<typeof w.ticket>>;
};
const count = async () => Number(((await db.query("select count(*) as n from tasks")) as Array<{ n: string }>)[0]!.n);

describe("POST /tasks", () => {
  it("screens a Notch ticket, a session's ticket and a tracker source: a hold is 409 held_safety with no task, and an operator's own ticket is not screened", async () => {
    const screened: string[] = [];
    const screenText = async (t: { title: string }) => (screened.push(t.title), { verdict: "suspicious" as const });
    const world = ticketsWorld(db, { pipeline: { screenText } });
    const before = await count();
    for (const source of [{ kind: "notch", ref: "LUNA-1", id: "n1" }, { kind: "luna", by: "session" }, { kind: "github", repo: "o/r", number: 7, url: "https://github.com/o/r/issues/7", authorAssociation: "OWNER" }]) {
      expect(await world.call("POST", "/tasks", { title: "Ticket", source })).toMatchObject({ status: 409, body: { error: "held_safety" } });
      expect(await world.call("POST", "/tasks", { title: "Ticket", source }, world.key())).toMatchObject({ status: 409, body: { error: "held_safety" } });
    }
    expect(screened).toHaveLength(6);
    expect(await count()).toBe(before);
    expect((await world.call("POST", "/tasks", { title: "Mine", source: { kind: "luna", by: "person" } })).status).toBe(201);
    expect(screened).toHaveLength(6);
  });
});

describe("POST /tasks/batch", () => {
  const row = (ref: string, over: object = {}) => ({ ref, idempotencyKey: `key-${ref}`, title: `Ticket ${ref}`, source: { kind: "luna", by: "session" }, ...over });

  it("makes every ticket, numbered in order, each waiting for what it names", async () => {
    const p = await w.project();
    const [a, b] = [randomUUID(), randomUUID()];
    const made = await w.call("POST", "/tasks/batch", { tickets: [row("a", { id: a, projectId: p.id }), row("b", { id: b, projectId: p.id, dependsOnRefs: ["a"] }), row("c")] });
    expect(made).toMatchObject({ status: 201, body: { tickets: [{ ref: "a", id: a, number: 1, created: true, start: null }, { ref: "b", id: b, number: 2, created: true, start: null }, { ref: "c", number: null, created: true, start: null }] } });
    expect(await w.task(b)).toMatchObject({ dependsOn: [a], state: "draft", source: { kind: "luna", by: "session" } });
  });

  it("screens the text of each row: a held row answers 409 held_safety and makes none of them", async () => {
    const screened: string[] = [];
    const screenText = async (t: { title: string }) => (screened.push(t.title), { verdict: t.title === "Ticket b" ? ("unsafe" as const) : ("safe" as const) });
    const world = ticketsWorld(db, { pipeline: { screenText } });
    const before = await count();
    const answer = await world.call("POST", "/tasks/batch", { tickets: [row("a"), row("b")] });
    expect(answer).toMatchObject({ status: 409, body: { error: "held_safety" } });
    expect(screened).toEqual(["Ticket a", "Ticket b"]);
    expect(await count()).toBe(before);
    // An operator's own ticket is not screened.
    screened.length = 0;
    expect((await world.call("POST", "/tasks/batch", { tickets: [row("c", { title: "Ticket b", source: { kind: "luna", by: "person" } })] })).status).toBe(201);
    expect(screened).toEqual([]);
  });

  it("is all or none", async () => {
    const taken = (await w.ticket()).id;
    const before = await count();
    const p = await w.project();
    expect(await w.call("POST", "/tasks/batch", { tickets: [row("a", { projectId: p.id }), row("b", { id: taken })] })).toMatchObject({ status: 409, body: { error: "id_taken", ref: "b", message: expect.stringContaining("b:") } });
    expect(await w.call("POST", "/tasks/batch", { tickets: [row("a"), row("b", { dependsOnRefs: ["nope"] })] })).toMatchObject({ status: 400, body: { error: "unknown_ref", message: expect.stringContaining("nope") } });
    expect(await w.call("POST", "/tasks/batch", { tickets: [row("a"), row("b", { projectId: randomUUID() })] })).toMatchObject({ status: 400, body: { error: "unknown_project" } });
    expect(await w.call("POST", "/tasks/batch", { tickets: [row("a", { dependsOnRefs: ["b"] }), row("b", { dependsOnRefs: ["a"] })] })).toMatchObject({ status: 400, body: { message: expect.stringContaining("circle") } });
    expect((await w.call("POST", "/tasks/batch", { tickets: [row("a"), row("a")] })).status).toBe(400);
    expect((await w.call("POST", "/tasks/batch", { tickets: Array.from({ length: 51 }, (_, i) => row(`r${i}`)) })).status).toBe(400);
    expect(await count()).toBe(before);
    // No number was spent on what was not made.
    expect((await w.ticket({ projectId: p.id })).number).toBe(1);
  });

  it("is safe to send again, whole or with fewer rows, and names the row that conflicts", async () => {
    const p = await w.project();
    const tickets = [row("a", { projectId: p.id }), row("b", { projectId: p.id, dependsOnRefs: ["a"] })];
    const first = (await w.call("POST", "/tasks/batch", { tickets })).body.tickets;
    const again = (await w.call("POST", "/tasks/batch", { tickets })).body.tickets;
    expect(again.map((t: { id: string; created: boolean; number: number }) => [t.id, t.created, t.number])).toEqual(first.map((t: { id: string; number: number }) => [t.id, false, t.number]));
    // `a` was made: its row is dropped, and its key is the reference.
    const rest = (await w.call("POST", "/tasks/batch", { tickets: [row("c", { dependsOnRefs: ["key-a"] })] })).body.tickets;
    expect((await w.task(rest[0].id)).dependsOn).toEqual([first[0].id]);
    // A row that was made is answered without its references being looked up again.
    expect((await w.call("POST", "/tasks/batch", { tickets: [tickets[1]] })).body.tickets[0]).toMatchObject({ id: first[1].id, created: false });
    expect(await w.call("POST", "/tasks/batch", { tickets: [row("d"), { ...tickets[0], title: "Other" }] })).toMatchObject({ status: 409, body: { error: "idempotency_conflict", ref: "a", taskId: first[0].id } });
    expect(await count()).toBe(3);
  });

  it("makes the tickets once when the same batch is sent at the same time", async () => {
    const p = await w.project();
    const q = await w.project("APP");
    const tickets = [row("a", { projectId: p.id }), row("b", { projectId: q.id, dependsOnRefs: ["a"] }), row("c", { projectId: p.id })];
    const reversed = [...tickets].reverse();
    const answers = await Promise.all(Array.from({ length: 6 }, (_, i) => w.call("POST", "/tasks/batch", { tickets: i % 2 ? tickets : reversed })));
    expect(answers.map((a) => a.status)).toEqual(Array(6).fill(201));
    const idOf = (ref: string) => new Set(answers.map((a) => a.body.tickets.find((t: { ref: string }) => t.ref === ref).id));
    for (const ref of ["a", "b", "c"]) expect(idOf(ref).size).toBe(1);
    expect(await count()).toBe(3);
    expect((await w.task([...idOf("b")][0] as string)).dependsOn).toEqual([...idOf("a")]);
    const numbers = ((await db.query("select number from tasks t join task_plan p on p.task_id = t.id where p.project_id = $1 order by number", [p.id])) as Array<{ number: number }>).map((r) => r.number);
    expect(numbers).toEqual([1, 2]);
  });

  it("never waits for another batch that names the same projects in another order", async () => {
    const [p, q] = [await w.project(), await w.project("APP")];
    const batch = (n: number) => {
      const rows = [row(`p${n}`, { projectId: p.id }), row(`q${n}`, { projectId: q.id })];
      return w.call("POST", "/tasks/batch", { tickets: n % 2 ? rows : rows.reverse() });
    };
    const answers = await Promise.all(Array.from({ length: 10 }, (_, n) => batch(n)));
    expect(answers.map((a) => a.status)).toEqual(Array(10).fill(201));
    const numbers = async (id: string) => ((await db.query("select number from tasks t join task_plan p on p.task_id = t.id where p.project_id = $1 order by number", [id])) as Array<{ number: number }>).map((r) => r.number);
    expect(await numbers(p.id)).toEqual(Array.from({ length: 10 }, (_, i) => i + 1));
    expect(await numbers(q.id)).toEqual(Array.from({ length: 10 }, (_, i) => i + 1));
  });

  it("is the same row POST /tasks takes under the same key", async () => {
    const { ref: _ref, idempotencyKey, ...order } = row("a");
    const alone = await w.call("POST", "/tasks", order, { "idempotency-key": idempotencyKey });
    expect((await w.call("POST", "/tasks/batch", { tickets: [row("a", { start: false, dependsOnRefs: [] })] })).body.tickets[0]).toMatchObject({ id: alone.body.id, created: false });
    const made = (await w.call("POST", "/tasks/batch", { tickets: [row("b")] })).body.tickets[0];
    const { ref: _r, idempotencyKey: key, ...b } = row("b");
    expect(await w.call("POST", "/tasks", b, { "idempotency-key": key })).toMatchObject({ status: 200, body: { id: made.id } });
  });

  it("starts after the create, with one outcome a row", async () => {
    const tickets = [
      row("a", { start: true }),
      row("b", { start: true, dependsOnRefs: ["a"] }),
      row("none", { start: true, repo: "github.com/acme/unknown" }),
      row("found", { start: true, repo: "github.com/acme/app" }),
      row("quiet"),
    ];
    const out = (await w.call("POST", "/tasks/batch", { tickets })).body.tickets;
    expect(out.map((t: { start: unknown }) => t.start)).toEqual([
      { ok: true, state: "awaiting_approval" },
      { ok: true, state: "draft" },
      { ok: false, error: "no_checkout", message: expect.stringContaining("acme/unknown") },
      { ok: true, state: "awaiting_approval" },
      null,
    ]);
    expect(await w.task(out[3].id)).toMatchObject({ repo: "github.com/acme/app", repoPath: "/repos/app" });
    expect(await w.task(out[2].id)).toMatchObject({ state: "draft", repo: "github.com/acme/unknown", repoPath: null });
    // Again: what is past draft is started.
    expect((await w.call("POST", "/tasks/batch", { tickets: [tickets[0]] })).body.tickets[0]).toMatchObject({ created: false, start: { ok: true, state: "awaiting_approval" } });
  });
});

describe("a repository's address", () => {
  it("is found for a checkout, and the checkout for an address", async () => {
    expect(await w.ticket({ repoPath: "/repos/app" })).toMatchObject({ repo: "github.com/acme/app", repoPath: "/repos/app" });
    expect(await w.ticket({ repo: "github.com/acme/app" })).toMatchObject({ repo: "github.com/acme/app", repoPath: "/repos/app" });
    expect((await w.call("POST", "/tasks", { title: "x", repo: "/Users/me/app" })).status).toBe(400);
    const t = await w.ticket();
    expect((await w.call("PATCH", `/tasks/${t.id}`, { repo: "github.com/acme/app" })).body).toMatchObject({ repo: "github.com/acme/app", repoPath: "/repos/app" });
  });

  it("is refused at start when there is no checkout, and the ticket is there", async () => {
    const order = { title: "x", repo: "github.com/acme/unknown", start: true };
    const refused = await w.call("POST", "/tasks", order, { "idempotency-key": "k" });
    expect(refused).toMatchObject({ status: 409, body: { error: "no_checkout", taskId: expect.any(String) } });
    expect((await w.task(refused.body.taskId)).state).toBe("draft");
  });

  it("is given once to the rows from before", async () => {
    await db.query("insert into tasks (title, state, retries, repo_path) values ('old', 'draft', '{}', '/repos/app')");
    expect(await w.stores.tasks.unaddressedRepos()).toEqual(["/repos/app"]);
    await w.stores.tasks.addressRepo("/repos/app", "github.com/acme/app");
    expect(await w.stores.tasks.unaddressedRepos()).toEqual([]);
  });
});

describe("a session", () => {
  it("takes a draft once, and the ticket says where it is", async () => {
    const t = await w.ticket();
    const taken = await take(t.id);
    expect(taken).toMatchObject({ status: 201, body: { state: "in_session", column: "Build", execution: "session", waitingOnYou: false, running: false, queued: false, worktreePath: null, session: { sessionId: S, agent: "claude-code", client: "luna-notch", stage: null, status: "working" } } });
    expect((await take(t.id)).status).toBe(200);
    expect(await take(t.id, S2)).toMatchObject({ status: 409, body: { error: "session_held" } });
    const report = await w.call("PATCH", `/tasks/${t.id}/session`, { sessionId: S, reportKey: "1", stage: "Verify", checks: { state: "passing", passed: 3, total: 4 }, costUsd: 1.2 });
    expect(report).toMatchObject({ status: 200, body: { state: "in_session", column: "Verify", session: { stage: "Verify", checks: { passed: 3 }, costUsd: 1.2 } } });
    expect((await w.call("PATCH", `/tasks/${t.id}/session`, { sessionId: S, reportKey: "1", stage: "Ship" })).body.column).toBe("Verify");
    expect(await w.call("PATCH", `/tasks/${t.id}/session`, { sessionId: S2, reportKey: "2" })).toMatchObject({ status: 409, body: { error: "session_mismatch" } });
    expect((await w.call("DELETE", `/tasks/${t.id}/session`, { sessionId: S2 })).body.error).toBe("session_mismatch");
    expect((await w.call("DELETE", `/tasks/${t.id}/session`, { sessionId: S })).status).toBe(204);
    expect(await w.task(t.id)).toMatchObject({ state: "draft", execution: "pipeline", session: null });
    expect((await w.call("PATCH", `/tasks/${t.id}/session`, { sessionId: S, reportKey: "late" })).body.error).toBe("session_mismatch");
  });

  it("is one of the sessions that race for a ticket, and never one that the pipeline is starting", async () => {
    const t = await w.ticket();
    const answers = await Promise.all([S, S2, randomUUID(), randomUUID()].map((id) => take(t.id, id)));
    expect(answers.map((a) => a.status).sort()).toEqual([201, 409, 409, 409]);
    const u = await w.ticket();
    const [session, start] = await Promise.all([take(u.id), w.call("POST", `/tasks/${u.id}/start`)]);
    const after = await w.task(u.id);
    if (session.status === 201) expect([start.status, start.body.error, after.state]).toEqual([409, "local_session", "in_session"]);
    else expect([session.status, session.body.error, after.execution, after.session]).toEqual([409, "invalid_transition", "pipeline", null]);
  });

  it("is refused a ticket that has started", async () => {
    const t = await w.ticket({ start: true });
    expect(await take(t.id)).toMatchObject({ status: 409, body: { error: "invalid_transition" } });
    expect((await take(randomUUID())).status).toBe(404);
  });

  it("holds off everything that would reach the ticket behind it", async () => {
    const t = await held();
    const other = await w.ticket();
    const refused = async (method: string, path: string, body: unknown, code: string) => expect(await w.call(method, `/tasks/${t.id}${path}`, body), `${method} ${path}`).toMatchObject({ status: 409, body: { error: code } });
    await refused("POST", "/start", undefined, "local_session");
    await refused("POST", "/archive", { reason: "rejected" }, "local_session");
    await refused("DELETE", "", undefined, "local_session");
    await refused("POST", "/merge", { into: other.id }, "local_session");
    await refused("POST", "/abort", undefined, "invalid_transition");
    await refused("POST", "/resume", undefined, "invalid_transition");
    await refused("POST", "/answers", { answers: {} }, "invalid_transition");
    await refused("POST", "/decision", { decision: "approved" }, "invalid_transition");
    await refused("POST", "/decision", { decision: "rejected", gate: randomUUID() }, "invalid_transition");
    await refused("POST", "/rewatch", undefined, "invalid_transition");
    expect(await w.task(t.id)).toMatchObject({ state: "in_session", session: { sessionId: S } });
    // Another ticket may be merged into it, and its text, plan and engines may change.
    expect((await w.call("POST", `/tasks/${other.id}/merge`, { into: t.id })).status).toBe(200);
    expect((await w.call("PATCH", `/tasks/${t.id}`, { title: "New" })).status).toBe(200);
    expect((await w.call("PATCH", `/tasks/${t.id}/plan-fields`, { day: "2026-12-02" }, w.at((await w.task(t.id)).seq))).status).toBe(200);
    expect((await w.call("PATCH", `/tasks/${t.id}/stages`, { stages: { implementing: null } })).status).toBe(200);
  });

  it("survives a restart of the backend, and no pass of the supervisor looks at it", async () => {
    const t = await held();
    await db.query("update tasks set updated_at = now() - interval '3 days', state_since = now() - interval '3 days' where id = $1", [t.id]);
    const before = await w.task(t.id);
    const restarted = w.rebuild();
    expect(await restarted.recover()).toBe(0);
    await restarted.tick();
    expect(await w.task(t.id)).toEqual(before);
    expect(restarted.activeCount()).toBe(0);
    // No stage was ever run for it, so it took neither a stage slot nor one of the run slots its container would.
    expect(await w.pipeline.stageRuns(t.id)).toEqual([]);
    expect(restarted.slots).toMatchObject({ active: 0 });
    expect((await w.call("PATCH", `/tasks/${t.id}/session`, { sessionId: S, reportKey: "after", stage: "Ship" })).body.column).toBe("Ship");
  });

  it("takes no slot, and is counted as its own in the metrics", async () => {
    const one = ticketsWorld(db, { pipeline: { maxConcurrentTasks: 1, maxPerRepo: 1 } });
    const t = await one.ticket({ repoPath: "/repos/app" });
    await one.call("POST", `/tasks/${t.id}/session`, { sessionId: S, agent: "codex", client: "luna-notch" });
    expect(await one.ticket({ repoPath: "/repos/app", start: true })).toMatchObject({ state: "awaiting_approval" });
    const { tasks, cycleTimeMs } = (await one.call("GET", "/metrics")).body;
    expect(tasks).toMatchObject({ open: 2, waitingOnYou: 1, running: 0, queued: 0, inSession: 1 });
    expect(await one.pipeline.stageRuns(t.id)).toEqual([]);
    expect(tasks.waitingOnYou + tasks.running + tasks.queued + tasks.inSession).toBe(tasks.open);
    expect(cycleTimeMs.perStage.in_session).toBeUndefined();
  });

  it("once it took a ticket that waits for another, nothing starts it on release but a click", async () => {
    const batch = (await w.call("POST", "/tasks/batch", { tickets: [{ ref: "first", idempotencyKey: "f", title: "First" }, { ref: "next", idempotencyKey: "n", title: "Next", dependsOnRefs: ["first"], start: true }] })).body.tickets;
    const [first, next] = [batch[0].id, batch[1].id];
    expect(await w.task(next)).toMatchObject({ state: "draft", startWhenReady: true });
    const taken = (await take(next)).body;
    expect(taken.startWhenReady).toBeUndefined();
    expect(taken.dependsOn).toEqual([first]);
    // What it waited for is done, and while it is held no pass starts it.
    await db.query("update tasks set state = 'closed' where id = $1", [first]);
    await w.pipeline.releaseHeld();
    expect((await w.task(next)).state).toBe("in_session");
    expect((await w.call("DELETE", `/tasks/${next}/session`, { sessionId: S })).status).toBe(204);
    await w.pipeline.releaseHeld();
    await w.pipeline.tick();
    expect((await w.task(next)).state).toBe("draft");
    expect((await w.call("POST", `/tasks/${next}/start`)).body.state).toBe("awaiting_approval");
  });

  it("nor when a stale write of its card put the flag back while it was held", async () => {
    const t = await held();
    const first = (await w.ticket()).id;
    await db.query("update tasks set state = 'closed' where id = $1", [first]);
    await db.query("update tasks set card = card || $2::jsonb where id = $1", [t.id, JSON.stringify({ startWhenReady: true, dependsOn: [first] })]);
    await w.call("DELETE", `/tasks/${t.id}/session`, { force: true });
    await w.pipeline.tick();
    expect(await w.task(t.id)).toMatchObject({ state: "draft", dependsOn: [first] });
  });

  it("hands off in one go: the pipeline starts it with what the session left", async () => {
    const t = await held();
    const given = await w.call("POST", `/tasks/${t.id}/handoff`, { sessionId: S, branch: "luna/14", note: "half done" });
    expect(given).toMatchObject({ status: 200, body: { state: "awaiting_approval", execution: "pipeline", session: null } });
    const [row] = (await db.query("select handoff from tasks where id = $1", [t.id])) as unknown[];
    expect(row).toMatchObject({ handoff: { branch: "luna/14", note: "half done", pending: false } });
    expect(await w.call("POST", `/tasks/${t.id}/handoff`, { sessionId: S })).toMatchObject({ status: 409, body: { error: "session_mismatch" } });
  });

  it("is kept when the pipeline has no checkout to start in", async () => {
    const t = await w.ticket({ repo: "github.com/acme/unknown" });
    await take(t.id);
    expect(await w.call("POST", `/tasks/${t.id}/handoff`, { sessionId: S })).toMatchObject({ status: 409, body: { error: "no_checkout" } });
    expect(await w.task(t.id)).toMatchObject({ state: "in_session", session: { sessionId: S } });
  });

  it("a hand-off cut off before its start is started by the next pass, and no session takes it meanwhile", async () => {
    const t = await held();
    // As a machine that stopped after the release committed leaves it.
    await w.pipeline.sessionEvent(t.id, { type: "session_released" }, async () => ({ execution: "pipeline", session: null, handoff: { branch: null, note: "n", at: "x", pending: true } }));
    expect((await take(t.id)).status).toBe(409);
    await w.rebuild().tick();
    expect(await w.task(t.id)).toMatchObject({ state: "awaiting_approval" });
  });

  it("one pull request is one ticket's, though two sessions name it at the same moment", async () => {
    for (let round = 0; round < 5; round++) {
      const [a, b] = [await w.ticket({ repo: "github.com/acme/app" }), await w.ticket({ repo: "github.com/acme/app" })];
      await take(a.id, S);
      await take(b.id, S2);
      const pr = { repo: round % 2 ? "github.com/Acme/app" : "github.com/acme/app", number: 40 + round };
      const said = await Promise.all([
        w.call("PATCH", `/tasks/${a.id}/session`, { sessionId: S, reportKey: `a${round}`, branch: "luna/14", pr }),
        w.call("PATCH", `/tasks/${b.id}/session`, { sessionId: S2, reportKey: `b${round}`, branch: "luna/14", pr: { ...pr, repo: "github.com/acme/app" } }),
      ]);
      expect(said.map((r) => r.status).sort()).toEqual([200, 409]);
      expect(said.find((r) => r.status === 409)!.body).toMatchObject({ error: "pr_mismatch" });
      const holders = [await w.task(a.id), await w.task(b.id)].filter((t) => t.session?.pr?.number === pr.number);
      expect(holders).toHaveLength(1);
    }
  });

  it("a merge the backend saw closes it, and frees what waited for it", async () => {
    const t = await held({ repo: "github.com/acme/app" });
    const waits = (await w.call("POST", "/tasks/batch", { tickets: [{ ref: "a", idempotencyKey: "a", title: "after", dependsOnRefs: ["held"], start: true }] })).status;
    expect(waits).toBe(400); // the held ticket had no key
    await w.call("PATCH", `/tasks/${t.id}/session`, { sessionId: S, reportKey: "1", branch: "luna/14", pr: { repo: "github.com/acme/app", number: 12, state: "merged" } });
    expect(await w.task(t.id)).toMatchObject({ state: "in_session", session: { pr: { state: "open" } } });
    await w.area.sessions.prRead(t.id, { repo: "github.com/acme/app", number: 12, state: "merged" });
    const closed = await w.task(t.id);
    expect(closed).toMatchObject({ state: "closed", column: "Done", reason: "the PR was merged", execution: "session", session: { pr: { state: "merged" } } });
    expect(closed.completedAt).not.toBeNull();
    expect((await w.call("PATCH", `/tasks/${t.id}/session`, { sessionId: S, reportKey: "2" })).body.error).toBe("session_mismatch");
  });
});

describe("the clocks and a ticket a session wrote", () => {
  const autoApprove = { for: async () => ({ ...DEFAULT_POLICY, autoApprovePlanMinutes: 5 }) };
  const planned = async (by: "person" | "session") => {
    const a = ticketsWorld(db, { pipeline: { policies: autoApprove } });
    a.stubs.plan("test_design", { outcome: "pass", detail: { verdicts: { coverage: "proceed", plan: "proceed", risk: "proceed" } } });
    const t = await a.ticket({ source: { kind: "luna", by }, start: true });
    expect(t.state).toBe("awaiting_approval");
    await db.query("update approvals set created_at = now() - interval '1 hour' where task_id = $1", [t.id]);
    await a.pipeline.tick();
    return a.task(t.id);
  };

  it("no clock approves its plan; a person's is approved as the repository says", async () => {
    expect((await planned("session")).state).toBe("awaiting_approval");
    expect((await planned("person")).state).not.toBe("awaiting_approval");
  });

  it("no clock answers its escalation", async () => {
    for (const [by, answered] of [["session", false], ["person", true]] as const) {
      const a = ticketsWorld(db);
      a.stubs.plan("triage", { outcome: "escalated", detail: { escalation: "flaky_tests", reason: "flaky" } });
      const t = await a.ticket({ source: { kind: "luna", by }, start: true });
      expect(t.state).toBe("escalated");
      const gate = t.gate!.requested as { auto: unknown };
      expect(gate.auto !== null && gate.auto !== undefined, by).toBe(answered);
      expect(await a.pipeline.answerEscalations(new Date(Date.now() + 30 * 86_400_000))).toBe(answered ? 1 : 0);
      await emptyPlanner(db);
    }
  });
});

describe("a ticket made in Luna Notch", () => {
  it("is the operator's own for the duplicate check, as one typed in the TUI, and a held ticket is a candidate", async () => {
    const asked: string[][] = [];
    const a = ticketsWorld(db, { pipeline: { dedup: { decide: async (context) => (asked.push(context.candidates.map((c) => c.title)), { answer: {} as never }) } } });
    const open = await a.ticket({ title: "Cart totals show the wrong price", repoPath: "/repos/app" });
    await a.call("POST", `/tasks/${open.id}/session`, { sessionId: S, agent: "codex", client: "luna-notch" });
    await a.ticket({ title: "Cart totals show the wrong price again", repoPath: "/repos/app", start: true });
    expect(asked).toEqual([["Cart totals show the wrong price"]]);
  });
});

describe("POST /tasks/{id}/move", () => {
  const move = (t: { id: string; seq: number }, body: object, headers: Record<string, string> = {}) => w.call("POST", `/tasks/${t.id}/move`, body, { ...w.at(t.seq), ...headers });
  const CANCEL = "This cancels the ticket: it is archived and stays in Done.";

  it("starts a draft, and says why another column is not a move", async () => {
    const t = await w.ticket();
    expect(t.moves.find((m) => m.to === "Triage")).toEqual({ to: "Triage", allowed: true, reason: null, confirm: null });
    const refused = await move(t, { to: "Build" });
    expect(refused).toMatchObject({ status: 409, body: { error: "illegal_move", message: t.moves.find((m) => m.to === "Build")!.reason, current: { id: t.id, state: "draft" } } });
    expect((await move(t, { to: "Nowhere" })).status).toBe(400);
    expect((await w.call("POST", `/tasks/${t.id}/move`, { to: "Triage" })).status).toBe(428);
    expect(await move(t, { to: "Triage" })).toMatchObject({ status: 200, body: { state: "awaiting_approval", column: "Plan" } });
  });

  it("cancels a draft moved to Done, once its sentence was confirmed: archived as cancelled, and in Done", async () => {
    const t = await w.ticket();
    expect(t.moves.find((m) => m.to === "Done")).toEqual({ to: "Done", allowed: true, reason: null, confirm: CANCEL });
    expect(await move(t, { to: "Done" })).toMatchObject({ status: 428, body: { error: "precondition_required", message: CANCEL } });
    expect((await w.task(t.id)).state).toBe("draft");
    const cancelled = await move(t, { to: "Done", confirm: true });
    expect(cancelled).toMatchObject({ status: 200, body: { state: "archived", archiveReason: "cancelled", column: "Done" } });
    expect(cancelled.body.moves.filter((m: { allowed: boolean }) => m.allowed)).toEqual([]);
    expect(await move(cancelled.body, { to: "Intake", confirm: true })).toMatchObject({ status: 409, body: { error: "illegal_move", message: "The ticket has ended." } });
  });

  it("cancels only a draft: a started ticket's Done is refused with the reason", async () => {
    const t = await w.ticket({ start: true });
    expect(t.state).toBe("awaiting_approval");
    expect(await move(t, { to: "Done", confirm: true })).toMatchObject({ status: 409, body: { error: "illegal_move", message: "Moves happen in Intake only. Approve or send it back in the ticket.", current: { state: "awaiting_approval" } } });
    expect((await w.task(t.id)).state).toBe("awaiting_approval");
  });

  it("answers a repeated cancel with the same Idempotency-Key as the first, and another body under it is a conflict", async () => {
    const t = await w.ticket();
    const key = { "idempotency-key": `cancel-${t.id}` };
    const first = await move(t, { to: "Done", confirm: true }, key);
    expect(first).toMatchObject({ status: 200, body: { state: "archived", archiveReason: "cancelled" } });
    expect(await move(t, { to: "Done", confirm: true }, key)).toEqual(first);
    expect(await move(t, { to: "Triage" }, key)).toMatchObject({ status: 409, body: { error: "idempotency_conflict" } });
    // Without a key the same request is answered as it is now.
    expect(await move(t, { to: "Done", confirm: true })).toMatchObject({ status: 409, body: { error: "stale_seq" } });
  });

  it("does not cancel a draft that waits for a slot, or whose hand-off is pending: the reason is the move's", async () => {
    const queued = await w.ticket();
    await db.query("update tasks set queued = true where id = $1", [queued.id]);
    const q = await w.task(queued.id);
    expect(q.moves.filter((m) => m.allowed)).toEqual([]);
    expect(await move(q, { to: "Done", confirm: true })).toMatchObject({ status: 409, body: { error: "illegal_move", message: "The ticket waits for a free slot." } });
    expect((await w.task(queued.id)).state).toBe("draft");
    const t = await held();
    await w.pipeline.sessionEvent(t.id, { type: "session_released" }, async () => ({ execution: "pipeline", session: null, handoff: { branch: null, note: "n", at: "x", pending: true } }));
    const pending = await w.task(t.id);
    expect(pending.moves.filter((m) => m.allowed)).toEqual([]);
    expect(await move(pending, { to: "Done", confirm: true })).toMatchObject({ status: 409, body: { error: "illegal_move", message: "The ticket is being handed to the pipeline." } });
    expect((await w.task(t.id)).state).toBe("draft");
    // The next pass still starts the hand-off.
    await w.rebuild().tick();
    expect(await w.task(t.id)).toMatchObject({ state: "awaiting_approval" });
  });

  it("decides no gate: approve and send back are the ticket's actions", async () => {
    const t = await w.ticket({ start: true });
    expect(t.moves.filter((m) => m.allowed)).toEqual([]);
    expect(await move(t, { to: "Build" })).toMatchObject({ status: 409, body: { error: "illegal_move", message: "Moves happen in Intake only. Approve or send it back in the ticket." } });
    // A move carries no gate, note or approver: those are the decision route's.
    expect((await move(t, { to: "Build", gate: t.gate!.id })).status).toBe(400);
    expect(t.actions.find((a) => a.id === "approve")).toMatchObject({ allowed: true });
    expect(t.actions.find((a) => a.id === "request_changes")).toMatchObject({ allowed: true });
  });

  it("ends no session's hold: release, hand-off and finish are the ticket's actions", async () => {
    const t = await held();
    expect(t.moves.filter((m) => m.allowed)).toEqual([]);
    for (const to of ["Intake", "Triage", "Done"]) expect(await move(t, { to, confirm: true })).toMatchObject({ status: 409, body: { error: "illegal_move", message: "Moves happen in Intake only. Release, hand off or finish the session in the ticket." } });
    for (const id of ["end_session", "handoff", "finish_session"]) expect(t.actions.find((a) => a.id === id), id).toMatchObject({ allowed: true });
    expect((await w.task(t.id)).state).toBe("in_session");
  });
});

describe("POST /tasks/{id}/session/finish", () => {
  it("closes a session's ticket, by its holder or by a person's click, and keeps the session on the card", async () => {
    const t = await held();
    expect(await w.call("POST", `/tasks/${t.id}/session/finish`, { sessionId: S2 })).toMatchObject({ status: 409, body: { error: "session_mismatch" } });
    expect(await w.call("POST", `/tasks/${t.id}/session/finish`, { sessionId: S })).toMatchObject({ status: 200, body: { state: "closed", column: "Done", session: { sessionId: S } } });
    const u = await held();
    expect(await w.call("POST", `/tasks/${u.id}/session/finish`, { force: true })).toMatchObject({ status: 200, body: { state: "closed" } });
    expect((await w.call("POST", `/tasks/${u.id}/session/finish`, { force: true })).body.error).toBe("session_mismatch");
    expect((await w.call("POST", `/tasks/${u.id}/session/finish`, { force: false })).status).toBe(400);
  });
});

describe("budgets", () => {
  const budget = async (scope: string, id: string) => (await w.call("GET", "/budgets")).body.budgets.find((b: { scope: string; id: string }) => b.scope === scope && b.id === id);

  it("leave today's ceilings as they are where nothing is stored", async () => {
    w = ticketsWorld(db, { pipeline: { budget: { taskUsd: 2, dailyUsd: 100 } } });
    const t = await w.ticket();
    await w.spend(t.id, 2);
    expect((await w.call("POST", `/tasks/${t.id}/start`)).body).toMatchObject({ state: "escalated", reason: "budget: task spent $2.00 of $2.00", hold: { kind: "budget", scope: "ticket", spentUsd: 2, limitUsd: 2 } });
    expect(await budget("day", "today")).toEqual({ scope: "day", id: "today", limitUsd: 100, spentUsd: 2, window: "day", rev: 0 });
    // The machine's ceiling is in force for it, so it has a row.
    expect(await budget("ticket", t.id)).toEqual({ scope: "ticket", id: t.id, limitUsd: 2, spentUsd: 2, window: "total", exempt: false, grantedUsd: 0, rev: null });
  });

  it("a ticket's is its card's own: an approve at its gate grants one more ceiling, and the hold goes with it", async () => {
    w = ticketsWorld(db, { pipeline: { budget: { taskUsd: 2 } } });
    const t = await w.ticket();
    await w.spend(t.id, 2.5);
    const held = (await w.call("POST", `/tasks/${t.id}/start`)).body;
    const action = (id: string) => held.actions.find((a: { id: string }) => a.id === id);
    expect(action("approve")).toMatchObject({ allowed: true, confirm: expect.stringContaining("ceiling") });
    expect(action("raise")).toMatchObject({ allowed: false, reason: expect.stringContaining("gate") });
    expect(await w.call("POST", `/tasks/${t.id}/decision`, { decision: "approved", gate: randomUUID() })).toMatchObject({ status: 409, body: { error: "stale_gate" } });
    expect((await w.task(t.id)).budget).toMatchObject({ ceilingUsd: 2, grantedUsd: 0 });
    const approved = (await w.call("POST", `/tasks/${t.id}/decision`, { decision: "approved", gate: held.gate.id })).body;
    expect(approved).toMatchObject({ state: "awaiting_approval", hold: null });
    expect(await budget("ticket", t.id)).toEqual({ scope: "ticket", id: t.id, limitUsd: 4, spentUsd: 2.5, window: "total", exempt: false, grantedUsd: 2, rev: null });
  });

  it("has one writer of a ticket's: POST /tasks/{id}/budget, and none here", async () => {
    w = ticketsWorld(db, { pipeline: { budget: { taskUsd: 1 } } });
    const t = await w.ticket();
    await w.spend(t.id, 1);
    const held = (await w.call("POST", `/tasks/${t.id}/start`)).body;
    expect(held.hold).toMatchObject({ scope: "ticket", limitUsd: 1 });
    for (const answer of [await w.call("POST", `/budgets/ticket/${t.id}/raise`, { limitUsd: 5 }), await w.call("PUT", `/budgets/ticket/${t.id}`, { limitUsd: 5 }, w.at(0))]) expect(answer).toMatchObject({ status: 400, body: { message: expect.stringContaining("/tasks/{id}/budget") } });
    const set = await w.call("POST", `/tasks/${t.id}/budget`, { ceilingUsd: 5 });
    // A ceiling does not open the gate: the ticket is held there, as the gate says, until a person approves.
    expect(set).toMatchObject({ status: 200, body: { state: "escalated", budget: { ceilingUsd: 5 }, hold: { scope: "ticket", spentUsd: 1, limitUsd: 1 }, gate: { id: held.gate.id } } });
    expect(await budget("ticket", t.id)).toMatchObject({ limitUsd: 5, spentUsd: 1 });
    // ... and that approve grants one more ceiling's worth as well.
    expect((await w.call("POST", `/tasks/${t.id}/decision`, { decision: "approved", gate: held.gate.id })).body).toMatchObject({ state: "awaiting_approval", hold: null, budget: { ceilingUsd: 10, grantedUsd: 5 } });
    await w.call("POST", `/tasks/${t.id}/budget`, { exempt: true });
    expect(await budget("ticket", t.id)).toMatchObject({ limitUsd: null, exempt: true });
  });

  it("a ticket that stopped for another reason is not held for money, whatever it spent", async () => {
    w = ticketsWorld(db, { pipeline: { budget: { taskUsd: 5 } } });
    w.stubs.plan("triage", { outcome: "escalated", detail: { escalation: "other", reason: "a person decides" } });
    const t = await w.ticket({ start: true });
    expect(t.state).toBe("escalated");
    await w.spend(t.id, 9);
    expect((await w.task(t.id)).hold).toBeNull();
  });

  it("a held ticket's ceiling may be set, and reaches no session", async () => {
    const t = await held();
    expect(await w.call("POST", `/tasks/${t.id}/budget`, { ceilingUsd: 5 })).toMatchObject({ status: 200, body: { state: "in_session", session: { sessionId: S } } });
  });

  it("a project's holds its tickets in the queue for the month, and a raise lets them go", async () => {
    const p = await w.project();
    const other = await w.ticket({ projectId: p.id });
    await w.spend(other.id, 10);
    await w.spend(other.id, 50, new Date(Date.now() - 40 * 86_400_000));
    expect(await w.call("PUT", `/budgets/project/${p.id}`, { limitUsd: 10 }, w.at(0))).toMatchObject({ status: 200, body: { limitUsd: 10, spentUsd: 10, window: "month", rev: 1 } });
    expect((await w.call("GET", "/planner/project")).body.items[0].budgetUsd).toBe(10);
    const t = await w.ticket({ projectId: p.id, start: true });
    expect(t).toMatchObject({ queued: true, running: false, hold: { kind: "budget", scope: "project", spentUsd: 10, limitUsd: 10 } });
    expect(t.actions.find((a) => a.id === "raise")).toMatchObject({ allowed: true });
    // Nothing but the project's own tickets waits.
    expect((await w.ticket({ start: true })).queued).toBe(false);
    await w.pipeline.tick();
    expect((await w.task(t.id)).queued).toBe(true);
    expect(await w.call("POST", `/budgets/project/${p.id}/raise`, { limitUsd: 9 })).toMatchObject({ status: 409, body: { error: "limit_too_low" } });
    expect(await w.call("POST", `/budgets/project/${p.id}/raise`, { limitUsd: 20 })).toMatchObject({ status: 200, body: { budget: { limitUsd: 20, rev: 2 } } });
    expect((await w.call("POST", `/budgets/project/${p.id}/raise`, { limitUsd: 30, gate: "g" })).status).toBe(400);
    expect(await w.task(t.id)).toMatchObject({ queued: false, hold: null, state: "awaiting_approval" });
  });

  it("the day's: a person's wins over the environment's, and clearing it gives that back", async () => {
    w = ticketsWorld(db, { pipeline: { budget: { dailyUsd: 100 } } });
    const t = await w.ticket();
    await w.spend(t.id, 5);
    expect((await w.call("PUT", "/budgets/day/today", { limitUsd: 5 }, w.at(0))).body).toMatchObject({ limitUsd: 5, rev: 1 });
    const queued = (await w.call("POST", `/tasks/${t.id}/start`)).body;
    expect(queued).toMatchObject({ queued: true, hold: { scope: "day", limitUsd: 5 } });
    expect((await w.call("PUT", "/budgets/day/today", { limitUsd: null }, w.at(1))).body).toMatchObject({ limitUsd: 100, rev: 2 });
    expect(await w.task(t.id)).toMatchObject({ queued: false, hold: null });
  });

  it("take If-Match, and are refused where they are not a person's to set", async () => {
    const p = await w.project();
    expect((await w.call("PUT", `/budgets/project/${p.id}`, { limitUsd: 5 })).status).toBe(428);
    await w.call("PUT", `/budgets/project/${p.id}`, { limitUsd: 5 }, w.at(0));
    expect(await w.call("PUT", `/budgets/project/${p.id}`, { limitUsd: 6 }, w.at(0))).toMatchObject({ status: 409, body: { error: "stale_rev", current: { limitUsd: 5, rev: 1 } } });
    expect((await w.call("PUT", "/budgets/repo/github.com%2Facme%2Fapp", { limitUsd: 6 }, w.at(0))).status).toBe(400);
    expect((await w.call("PUT", `/budgets/project/${randomUUID()}`, { limitUsd: 6 }, w.at(0))).status).toBe(404);
    expect((await w.call("PUT", "/budgets/day/tomorrow", { limitUsd: 6 }, w.at(0))).status).toBe(404);
    expect((await w.call("PUT", "/budgets/nope/x", { limitUsd: 6 }, w.at(0))).status).toBe(400);
    expect((await w.call("PATCH", `/planner/project/${p.id}`, { budgetUsd: 9 }, w.at(1e14))).status).toBe(400);
    const racing = await Promise.all([1, 2, 3, 4].map((limitUsd) => w.call("PUT", "/budgets/day/today", { limitUsd }, w.at(0))));
    expect(racing.map((a) => a.status).sort()).toEqual([200, 409, 409, 409]);
  });

  it("a repository's is read from its luna.yaml", async () => {
    w = ticketsWorld(db, { pipeline: { policies: { for: async (path: string | null) => ({ ...DEFAULT_POLICY, monthlyBudgetUsd: path === "/repos/app" ? 50 : null }) } }, repos: async () => [{ path: "/repos/app", repo: "github.com/acme/app" }] });
    expect(await budget("repo", "github.com/acme/app")).toMatchObject({ limitUsd: 50, spentUsd: 0, window: "month", rev: null });
  });

  it("a session's own cost holds nothing", async () => {
    w = ticketsWorld(db, { pipeline: { budget: { taskUsd: 1, dailyUsd: 1 } } });
    const t = await w.ticket();
    await take(t.id);
    expect((await w.call("PATCH", `/tasks/${t.id}/session`, { sessionId: S, reportKey: "1", costUsd: 50 })).body).toMatchObject({ state: "in_session", hold: null });
    expect((await w.ticket({ start: true })).state).toBe("awaiting_approval");
  });
});

describe("a ticket's recipe", () => {
  it("is its own, else its project's", async () => {
    const recipe = async (name: string, start: string, model: string | null = null) => (await w.call("POST", "/planner/recipe", { name, start, model }, w.key())).body;
    const own = await recipe("own", "Own {{task.id}} {{task.title}}", "claude:haiku");
    const shared = await recipe("shared", "Shared");
    const p = await w.project("LUNA", { recipeId: shared.id });
    const t = await w.ticket({ projectId: p.id });
    expect(await w.stores.pipelineOptions.recipes.of(t.id)).toMatchObject({ name: "shared", project: { prefix: "LUNA" }, number: 1 });
    await w.call("PATCH", `/tasks/${t.id}/plan-fields`, { recipeId: own.id }, w.at(t.seq));
    expect(await w.stores.pipelineOptions.recipes.of(t.id)).toMatchObject({ name: "own", model: "claude:haiku" });
    await w.call("DELETE", `/planner/recipe/${own.id}`);
    expect(await w.stores.pipelineOptions.recipes.of(t.id)).toMatchObject({ name: "shared" });
  });
});

describe("what a stage is handed", () => {
  it("is the ticket with its recipe's text and engine under the ticket's own, and what a session left", async () => {
    const seen = new Map<string, TaskRow>();
    w = ticketsWorld(db);
    const runnerFor = w.stubs.runnerFor;
    const spied = new TestPipeline(db, (stage) => async (context) => (seen.set(stage, context.task), runnerFor(stage)(context)), { inline: true, policies: { for: async () => DEFAULT_POLICY }, hasConfig: () => true, ...w.stores.pipelineOptions });
    const recipe = (await w.call("POST", "/planner/recipe", { name: "own", start: "Do {{task.title}}", model: "claude:opus" }, w.key())).body;
    const t = await w.ticket({ recipeId: recipe.id });
    await take(t.id);
    await new Sessions(spied).handoff(t.id, { sessionId: S, branch: "luna/14", note: "half done" });
    expect(seen.get("triage")).toMatchObject({ recipe: { name: "own", text: "Do Fix the cart" }, handoff: { branch: "luna/14", note: "half done" }, stages: { implementing: "claude:opus" } });
    // Put on what the stage reads, never stored.
    expect((await w.task(t.id)).stages).toEqual({});
  });
});

describe("the day's turn, over Postgres", () => {
  it("rolls open tickets once, in the client's zone, and never their updatedAt", async () => {
    w = ticketsWorld(db, { settings: { timeZone: "America/New_York" }, now: () => new Date("2026-03-08T12:00:00Z") });
    const open = await w.ticket({ day: "2026-03-07", startMinute: 60 });
    const closed = await w.ticket({ day: "2026-03-07" });
    await db.query("update tasks set state = 'closed' where id = $1", [closed.id]);
    const held = await w.ticket({ day: "2026-03-07" });
    await take(held.id);
    await Promise.all([w.area.clock.pass(), w.area.clock.pass()]);
    expect(await w.task(open.id)).toMatchObject({ day: "2026-03-08", startMinute: null, rolledCount: 1, lastRoll: { from: "2026-03-07", onto: "2026-03-08" }, updatedAt: open.updatedAt });
    expect((await w.task(closed.id)).day).toBe("2026-03-07");
    expect(await w.task(held.id)).toMatchObject({ day: "2026-03-08", state: "in_session" });
  });

  it("leaves a ticket that was moved or rolled since the pass read it", async () => {
    const [a, b] = [await w.ticket({ day: "2026-03-07" }), await w.ticket({ day: "2026-03-07" })];
    const roll = (id: string) => ({ id, day: "2026-03-08", dayOrder: 1, startMinute: null, rolledCount: 1, lastRoll: { from: "2026-03-07", onto: "2026-03-08" } });
    await w.call("PATCH", `/tasks/${b.id}/plan-fields`, { day: "2026-03-20" }, w.at(b.seq));
    expect(await w.stores.planner.roll([roll(a.id), roll(b.id)])).toEqual([a.id]);
    expect(await w.stores.planner.roll([roll(a.id)])).toEqual([]);
    expect((await w.task(b.id)).day).toBe("2026-03-20");
  });

  it("makes a recurrence's copies once, whoever makes them at the same time, and not again after one is deleted", async () => {
    const now = () => new Date("2026-03-08T12:00:00Z");
    w = ticketsWorld(db, { settings: { timeZone: "America/New_York" }, now });
    const other = ticketsWorld(db, { settings: { timeZone: "America/New_York" }, now });
    const p = await w.project();
    const template = (await w.call("POST", "/planner/template", { title: "Stand-up", subtasks: ["one"], projectId: p.id }, w.key())).body;
    const r = (await w.call("POST", "/planner/recurrence", { rule: { kind: "daily" }, startDay: "2026-03-01", atMinute: 540, templateId: template.id }, w.key())).body;
    await Promise.all([w.area.clock.pass(), other.area.clock.pass()]);
    const made = (await w.call("GET", "/tasks")).body as Array<{ id: string; day: string; number: number; recurrenceId: string }>;
    expect(made.map((t) => [t.day, t.number, t.recurrenceId]).sort()).toEqual([["2026-03-08", 1, r.id], ["2026-03-09", 2, r.id]]);
    for (const t of made) expect((await w.call("GET", `/tasks/${t.id}/subtasks`)).body.subtasks).toHaveLength(1);
    await w.call("DELETE", `/tasks/${made[0]!.id}`);
    await w.area.clock.pass();
    expect((await w.call("GET", "/tasks")).body).toHaveLength(1);
  });
});
