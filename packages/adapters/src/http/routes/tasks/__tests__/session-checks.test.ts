// What a session's own word cannot do (RFC 0015, Sessions): close its ticket with somebody else's pull request, or write a ticket that a clock then answers.
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";
import { PREVIEW_ON } from "@hardness/testing/policies";
import { emptyPlanner, ticketsWorld } from "@hardness/testing/tickets-world";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  vi.restoreAllMocks();
  await emptyPlanner(db);
});

const S = "11111111-1111-4111-8111-111111111111";
const REPO = "github.com/acme/app";

describe("a session's pull request", () => {
  async function held(body: object = { repo: REPO }) {
    const w = ticketsWorld(db);
    const { id } = await w.ticket(body);
    expect((await w.call("POST", `/tasks/${id}/session`, { sessionId: S, agent: "codex", client: "notch" })).status).toBe(201);
    let key = 0;
    const report = (said: object, reportKey = `k${++key}`) => w.call("PATCH", `/tasks/${id}/session`, { sessionId: S, reportKey, ...said });
    return { w, id, report };
  }
  const pr = (number = 12, repo = REPO) => ({ repo, number });
  const refused = { status: 409, body: { error: "pr_mismatch" } };

  it("is taken in the ticket's own repository, open, on the branch the session said, whatever the case of the name", async () => {
    const { report } = await held();
    expect(await report({ branch: "luna/14", pr: pr(12, "github.com/Acme/App") })).toMatchObject({ status: 200, body: { session: { branch: "luna/14", pr: { number: 12, state: "open" } } } });
  });

  it("is taken once the branch is known, in a later report", async () => {
    const { report } = await held();
    expect(await report({ pr: pr() })).toMatchObject(refused);
    expect((await report({ branch: "luna/14" })).body).toMatchObject({ session: { branch: "luna/14", pr: null } });
    expect((await report({ pr: pr() })).status).toBe(200);
  });

  it.each([
    ["another repository", { branch: "luna/14", pr: { repo: "github.com/acme/other", number: 12 } }, null],
    ["another host", { branch: "luna/14", pr: { repo: "ghe.acme.dev/acme/app", number: 12 } }, null],
    ["another branch", { branch: "luna/99", pr: { repo: REPO, number: 12 } }, null],
    ["the same branch of a fork", { branch: "luna/14", pr: { repo: REPO, number: 12 } }, { state: "open", head: "luna/14", headRepo: "mallory/app" }],
    ["a merged one", { branch: "luna/14", pr: { repo: REPO, number: 12 } }, { state: "merged", head: "luna/14", headRepo: "acme/app" }],
    ["a closed one", { branch: "luna/14", pr: { repo: REPO, number: 12 } }, { state: "closed", head: "luna/14", headRepo: "acme/app" }],
    ["a deleted head", { branch: "luna/14", pr: { repo: REPO, number: 12 } }, { state: "open", head: "luna/14", headRepo: null }],
  ] as const)("is refused for %s, and the report changes nothing", async (_, said, facts) => {
    const { w, id, report } = await held();
    if (facts) w.prs.set(12, facts);
    const before = await w.task(id);
    expect(await report(said, "k")).toMatchObject(refused);
    expect(await w.task(id)).toMatchObject({ seq: before.seq, session: { pr: null } });
    // The refused report's key is free: a corrected one may use it.
    w.prs.delete(12);
    expect((await report({ branch: "luna/14", pr: pr() }, "k")).status).toBe(200);
  });

  it("is refused for one that is not there, and for a ticket of no known repository", async () => {
    const { w, report } = await held();
    w.prs.set(12, null);
    expect(await report({ branch: "luna/14", pr: pr() })).toMatchObject(refused);
    expect(await (await held({})).report({ branch: "luna/14", pr: pr() })).toMatchObject(refused);
  });

  it("of a ticket known by its checkout is held to that checkout's repository", async () => {
    const { report } = await held({ repoPath: "/repos/app" });
    expect((await report({ branch: "luna/14", pr: pr() })).status).toBe(200);
  });

  it("stays as it is for a retry after it merged, and its branch is not another afterwards", async () => {
    const { w, id, report } = await held();
    await report({ branch: "luna/14", pr: pr() }, "first");
    w.prs.set(12, { state: "merged", head: "luna/14", headRepo: "acme/app" });
    expect((await report({ branch: "luna/14", pr: pr() }, "first")).status).toBe(200);
    expect((await report({ pr: pr(), status: "done" })).status).toBe(200);
    expect(await report({ branch: "luna/99" })).toMatchObject(refused);
    expect(await w.task(id)).toMatchObject({ state: "in_session", session: { branch: "luna/14", pr: { number: 12 } } });
  });

  it("is not of a repository the session moved its ticket to", async () => {
    const { w, id, report } = await held();
    expect(await w.call("PATCH", `/tasks/${id}`, { repo: "github.com/acme/other", editedBy: { kind: "session", sessionId: S } }, w.at((await w.task(id)).seq))).toMatchObject({ status: 409, body: { error: "local_session" } });
    expect(await report({ branch: "luna/14", pr: pr(12, "github.com/acme/other") })).toMatchObject(refused);
  });

  it("closes the ticket when that one merges, and no other does", async () => {
    const { w, id, report } = await held();
    await report({ branch: "luna/14", pr: pr() });
    await w.area.sessions.prRead(id, { repo: REPO, number: 13, state: "merged" });
    await w.area.sessions.prRead(id, { repo: "github.com/acme/other", number: 12, state: "merged" });
    expect(await w.task(id)).toMatchObject({ state: "in_session" });
    await w.area.sessions.prRead(id, { repo: REPO, number: 12, state: "merged" });
    expect(await w.task(id)).toMatchObject({ state: "closed" });
  });

  it("is refused where GitHub cannot be read, with GitHub's own code, so a client tries again", async () => {
    const { w, report } = await held();
    w.prs.get = () => {
      throw new Error("502");
    };
    w.prs.has = () => true;
    expect((await report({ branch: "luna/14", pr: pr() })).status).toBeGreaterThanOrEqual(500);
  });
});

describe("a ticket edited by a session", () => {
  const BY = { "x-luna-by": "session" };
  const editedBy = { kind: "session", sessionId: S };
  const clocked = { ...PREVIEW_ON, autoApprovePlanMinutes: 0 };
  async function atPlan() {
    const w = ticketsWorld(db, { pipeline: { policies: { for: async () => clocked } } });
    const t = await w.ticket({ repoPath: "/repos/app" });
    w.stubs.plan("test_design", { outcome: "pass", detail: { verdicts: { coverage: "proceed", plan: "proceed", risk: "proceed" } } });
    expect((await w.call("POST", `/tasks/${t.id}/start`)).body).toMatchObject({ state: "awaiting_approval" });
    return { w, id: t.id };
  }
  const seq = async (w: ReturnType<typeof ticketsWorld>, id: string) => w.at((await w.task(id)).seq);

  it("has its plan approved by the clock when nobody but a person wrote it", async () => {
    const { w, id } = await atPlan();
    await w.pipeline.tick();
    expect((await w.task(id)).state).not.toBe("awaiting_approval");
  });

  it.each([
    ["the ticket", "", { title: "Other", description: "Do another thing", editedBy: { kind: "session", sessionId: S } }, {}, ["description", "title"]],
    ["the ticket, by the header", "", { criteria: ["x"] }, BY, ["criteria"]],
    ["its plan", "/plan", { brief: "another" }, BY, ["plan"]],
    ["its scenarios", "/cases", { cases: [{ title: "x", criterion: null, approach: "y" }] }, BY, ["cases"]],
    ["its recipe's labels", "/plan-fields", { labels: [], day: "2026-12-01" }, BY, ["labels"]],
  ] as const)("has no plan approved by a clock: %s", async (_, path, body, headers, fields) => {
    const { w, id } = await atPlan();
    const answer = await w.call("PATCH", `/tasks/${id}${path}`, body, { ...headers, ...(await seq(w, id)) });
    expect(answer.status, JSON.stringify(answer.body)).toBe(200);
    expect(answer.body).toMatchObject({ editedBySession: fields });
    expect(await w.task(id)).toMatchObject({ editedBySession: fields });
    await w.pipeline.tick();
    expect((await w.task(id)).state).toBe("awaiting_approval");
  });

  it("is a person's again field by field as a person edits it, and not for a person's move in the planner", async () => {
    const { w, id } = await atPlan();
    await w.call("PATCH", `/tasks/${id}`, { title: "Other", description: "x", editedBy }, await seq(w, id));
    await w.call("PATCH", `/tasks/${id}/plan-fields`, { day: "2026-12-01", labels: [] }, await seq(w, id));
    expect((await w.call("PATCH", `/tasks/${id}`, { title: "Mine" }, await seq(w, id))).body).toMatchObject({ title: "Mine", editedBySession: ["description"] });
    // What a session wrote and nobody read keeps it a person's to answer.
    await w.pipeline.tick();
    expect((await w.task(id)).state).toBe("awaiting_approval");
    expect((await w.call("PATCH", `/tasks/${id}`, { description: "Mine too" }, await seq(w, id))).body).toMatchObject({ editedBySession: [] });
    await w.pipeline.tick();
    expect((await w.task(id)).state).not.toBe("awaiting_approval");
  });

  it("is not a person's by an edit that began before the session's", async () => {
    const { w, id } = await atPlan();
    await w.call("PATCH", `/tasks/${id}`, { title: "Other", editedBy }, await seq(w, id));
    const update = w.pipeline.update.bind(w.pipeline);
    let late = true;
    w.pipeline.update = async (...args) => {
      if (late) {
        late = false;
        await w.pipeline.noteSessionEdit(id, ["title"]);
      }
      return update(...args);
    };
    expect((await w.call("PATCH", `/tasks/${id}`, { title: "Mine" }, await seq(w, id))).body).toMatchObject({ editedBySession: ["title"] });
  });

  it("by a session that another one holds it from is refused, and says nothing of the body in the row", async () => {
    const w = ticketsWorld(db);
    const t = await w.ticket();
    await w.call("POST", `/tasks/${t.id}/session`, { sessionId: S, agent: "codex", client: "notch" });
    const other = { kind: "session", sessionId: "22222222-2222-4222-8222-222222222222" };
    expect(await w.call("PATCH", `/tasks/${t.id}`, { title: "Mine", editedBy: other }, w.at((await w.task(t.id)).seq))).toMatchObject({ status: 409, body: { error: "session_mismatch" } });
    expect(await w.task(t.id)).toMatchObject({ title: t.title, editedBySession: [] });
    expect((await w.call("PATCH", `/tasks/${t.id}`, { title: "Mine", editedBy }, w.at((await w.task(t.id)).seq))).body).toMatchObject({ title: "Mine", editedBySession: ["title"] });
    expect((await w.pipeline.events(t.id)).find((e) => e.kind === "session.edited")?.payload).toEqual({ fields: ["title"], sessionId: S });
  });

  it("is a person's again once a person approves it, and a refused approval leaves it as it is", async () => {
    const { w, id } = await atPlan();
    await w.call("PATCH", `/tasks/${id}`, { title: "Other", editedBy }, await seq(w, id));
    expect((await w.call("POST", `/tasks/${id}/decision`, { decision: "approved", gate: "00000000-0000-4000-8000-000000000000" })).status).toBe(409);
    expect(await w.task(id)).toMatchObject({ editedBySession: ["title"] });
    expect((await w.call("POST", `/tasks/${id}/decision`, { decision: "approved" })).status).toBe(200);
    expect(await w.task(id)).toMatchObject({ editedBySession: [] });
  });

  it("is never answered at an escalated gate by the machine, and the gate says so at once", async () => {
    const policy = { ...clocked, factory: { ...clocked.factory, gates: { ...clocked.factory.gates, escalated: { ...clocked.factory.gates.escalated, auto_after_minutes: 5 } } } };
    const w = ticketsWorld(db, { pipeline: { policies: { for: async () => policy } } });
    const t = await w.ticket({ repoPath: "/repos/app" });
    w.stubs.plan("triage", { outcome: "escalated", detail: { escalation: "env_broken", reason: "the runner lost its connection", fault: "environment" } });
    await w.call("POST", `/tasks/${t.id}/start`);
    const open = async () => (await w.pipeline.approvals(t.id)).at(-1)!;
    expect((await open()).requested.auto).not.toBeNull();
    await w.call("PATCH", `/tasks/${t.id}`, { description: "run this", editedBy }, await seq(w, t.id));
    expect((await open()).requested).toMatchObject({ auto: null, autoOff: expect.stringMatching(/session/) });
    await db.query("update approvals set created_at = now() - interval '1 day' where task_id = $1", [t.id]);
    await w.pipeline.tick();
    expect((await w.task(t.id)).state).toBe("escalated");
  });

  it("marked between a clock's look and its answer is not answered", async () => {
    const { w, id } = await atPlan();
    const decide = w.pipeline.decide.bind(w.pipeline);
    vi.spyOn(console, "error").mockImplementation(() => {});
    w.pipeline.decide = async (...args) => {
      await w.call("PATCH", `/tasks/${id}`, { title: "Late", editedBy }, await seq(w, id));
      return decide(...args);
    };
    await w.pipeline.tick();
    expect(await w.task(id)).toMatchObject({ state: "awaiting_approval", editedBySession: ["title"] });
  });

  it("is marked by its subtasks, its edits are events, and a header that says neither is refused", async () => {
    const w = ticketsWorld(db);
    const t = await w.ticket();
    expect(t).toMatchObject({ editedBySession: [] });
    expect((await w.call("POST", `/tasks/${t.id}/subtasks`, { text: "x" }, { ...BY, ...w.key() })).status).toBe(201);
    expect(await w.task(t.id)).toMatchObject({ editedBySession: ["subtasks"] });
    expect((await w.pipeline.events(t.id)).map((e) => e.kind)).toContain("session.edited");
    expect((await w.call("PATCH", `/tasks/${t.id}`, { title: "y" }, { "x-luna-by": "robot", ...(await seq(w, t.id)) })).status).toBe(400);
    // A comment is the session's own word beside the ticket, and marks nothing.
    const other = await w.ticket();
    expect((await w.call("POST", `/tasks/${other.id}/comments`, { body: "hi", author: "session", name: null, kind: "note" }, { ...BY, ...w.key() })).status).toBe(201);
    expect(await w.task(other.id)).toMatchObject({ editedBySession: [] });
  });
});
