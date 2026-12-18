import { TestPipeline } from "@hardness/testing/pipeline";
import type { Task, TaskSla } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { oneSite } from "@hardness/application/jira";
import { JiraTasks } from "@hardness/application/jira";
import { Pipeline } from "@hardness/application/pipeline";
import { StubStages } from "@hardness/application/pipeline";
import { freshTestDatabase } from "@hardness/testing/database";
import { PREVIEW_ON } from "@hardness/testing/policies";
import { type FakeJira, SITE, fakeJira } from "@hardness/testing/jira";
import { createApp } from "../../../app.ts";
import { Bus } from "../../../bus.ts";

let db: DataSource;
let pipeline: Pipeline;
let jira: FakeJira;
let bus: Bus;

beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks cascade");
  pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true, jiraSite: SITE, policies: { for: async () => ({ ...PREVIEW_ON, jira: { project: "PLAT", intake: null, on: {}, comments: "milestones", fields: {}, branch: "{type}/{key}" } }) } });
  jira = fakeJira({ issues: [{ key: "PLAT-123", summary: "Login page", status: "In Progress", issueType: "Bug", priority: "High", dueAt: "2026-10-31" }, { key: "PLAT-7", summary: "Login button colour", status: "To Do" }] });
  bus = new Bus();
});

const NOW = new Date("2026-10-28T12:00:00Z");
const sla: TaskSla = { gate: null, stage: null, cycle: { dueAt: "2026-10-31T12:00:00.000Z", overdue: false, targetSecs: 259_200, since: "2026-10-28T12:00:00.000Z" }, jiraDue: null };
const app = (over: { jira?: boolean; token?: boolean } = {}) =>
  createApp({
    db,
    pipeline,
    bus,
    ...(over.jira === false ? {} : { jira: new JiraTasks({ sites: over.token === false ? oneSite(null, jira) : oneSite(SITE, jira), pipeline, now: () => NOW }) }),
    sla: async () => sla,
  });
const json = async (response: Response) => (await response.json()) as Record<string, unknown>;
const post = (path: string, body?: unknown) => app().request(path, { method: "POST", headers: { "content-type": "application/json" }, ...(body === undefined ? {} : { body: JSON.stringify(body) }) });

describe("the Jira routes", () => {
  it("reports status and answers a search: a key is that issue, text is your issues first then everyone's", async () => {
    expect(await json(await app().request("/jira/status"))).toMatchObject({ configured: true, site: SITE, tokenExpiresAt: null, error: null });
    const dated = createApp({ db, pipeline, bus, jira: new JiraTasks({ sites: oneSite(SITE, jira, "2027-01-31"), pipeline }) });
    expect(await json(await dated.request("/jira/status"))).toMatchObject({ tokenExpiresAt: "2027-01-31" });
    expect(await json(await app().request("/jira/search?q=plat-123"))).toEqual([{ key: "PLAT-123", summary: "Login page", status: "In Progress", issueType: "Bug", url: `${SITE}/browse/PLAT-123`, site: "acme.atlassian.net" }]);
    expect(await (await app().request("/jira/search?q=PLAT-999")).json()).toEqual([]);
    jira.searchHits = ["PLAT-7"];
    const hits = (await (await app().request("/jira/search?q=login")).json()) as Array<{ key: string }>;
    expect(hits.map((h) => h.key)).toEqual(["PLAT-7", "PLAT-123"]);
    expect(jira.searches).toEqual(['text ~ "login" AND assignee = currentUser() AND statusCategory != Done ORDER BY updated DESC', 'text ~ "login" ORDER BY updated DESC']);
    expect(await (await app().request("/jira/search?q=")).json()).toEqual([]);
  });

  it("links a ticket to an issue Jira has (and publishes the task), refuses one it has not, and unlinks", async () => {
    const task = await pipeline.createTask({ title: "Login page" });
    const seen: Task[] = [];
    bus.subscribe((m) => m.type === "task.updated" && seen.push(m.task));
    const linked = (await json(await post(`/tasks/${task.id}/jira`, { key: "PLAT-123" }))) as unknown as Task;
    expect(linked.jira).toEqual({ key: "PLAT-123", url: `${SITE}/browse/PLAT-123`, issueType: "Bug", status: "In Progress", priority: "High", dueAt: "2026-10-31", syncedAt: NOW.toISOString(), blocked: null, linkedAt: NOW.toISOString(), timeZone: null, site: "acme.atlassian.net" });
    expect(linked.sla).toEqual(sla);
    expect(seen).toHaveLength(1);
    expect((await pipeline.events(task.id)).map((e) => [e.kind, e.payload])).toContainEqual(["jira.linked", { key: "PLAT-123", url: `${SITE}/browse/PLAT-123`, site: "acme.atlassian.net" }]);

    const missing = await post(`/tasks/${task.id}/jira`, { key: "PLAT-999" });
    expect(missing.status).toBe(404);
    expect(await json(missing)).toMatchObject({ error: "no_issue" });
    const bad = await post(`/tasks/${task.id}/jira`, { key: "nope" });
    expect(bad.status).toBe(400);

    const unlinked = (await json(await app().request(`/tasks/${task.id}/jira`, { method: "DELETE" }))) as unknown as Task;
    expect(unlinked.jira).toBeNull();
    expect((await pipeline.events(task.id)).map((e) => e.kind)).toContain("jira.unlinked");
  });

  it("creates an issue from the ticket in the repo's project (or the one given), links it, and refuses a second one", async () => {
    const task = await pipeline.createTask({ title: "Login page", description: "Users sign in.", criteria: ["bad password errors", "/login renders"], repoPath: "/r/a" });
    const created = await post(`/tasks/${task.id}/jira/create`, {});
    expect(created.status).toBe(201);
    const body = (await json(created)) as unknown as Task;
    expect(body.jira).toMatchObject({ key: "PLAT-500", url: `${SITE}/browse/PLAT-500`, issueType: "Task" });
    expect(jira.writes).toEqual([["createIssue", "PLAT", "Task", "Login page", "Users sign in.\n\n## Criteria\n- [ ] bad password errors\n- [ ] /login renders"]]);
    const again = await post(`/tasks/${task.id}/jira/create`, {});
    expect(again.status).toBe(409);
    expect(await json(again)).toMatchObject({ error: "already_linked" });

    const other = await pipeline.createTask({ title: "Other" });
    const chosen = await post(`/tasks/${other.id}/jira/create`, { project: "OPS", issueType: "Bug" });
    expect(chosen.status).toBe(201);
    expect(jira.writes.at(-1)).toEqual(["createIssue", "OPS", "Bug", "Other", ""]);
  });

  it("refuses to link an issue another open task holds (409 already_linked_elsewhere) until that task closes", async () => {
    const first = await pipeline.createTask({ title: "a" });
    const second = await pipeline.createTask({ title: "b" });
    expect((await post(`/tasks/${first.id}/jira`, { key: "PLAT-123" })).status).toBe(200);
    const refused = await post(`/tasks/${second.id}/jira`, { key: "PLAT-123" });
    expect(refused.status).toBe(409);
    expect(await json(refused)).toMatchObject({ error: "already_linked_elsewhere", message: expect.stringContaining(first.id.slice(0, 8)) });
    // Linking the same task to its own issue again is a refresh, not a conflict.
    expect((await post(`/tasks/${first.id}/jira`, { key: "PLAT-123" })).status).toBe(200);
    await pipeline.start(first.id);
    for (let i = 0; i < 2; i++) await pipeline.decide(first.id, "approved");
    expect((await pipeline.get(first.id)).state).toBe("closed");
    expect((await post(`/tasks/${second.id}/jira`, { key: "PLAT-123" })).status).toBe(200);
  });

  it("refuses to unlink or relink a ticket that already works on a branch (409 has_worktree), with a message the board can show", async () => {
    const task = await pipeline.createTask({ title: "PLAT-123 login", repoPath: "/r/a", branch: "bug/PLAT-123", worktreePath: "/wt/a/bug-PLAT-123" });
    const unlink = await app().request(`/tasks/${task.id}/jira`, { method: "DELETE" });
    expect(unlink.status).toBe(409);
    const body = (await json(unlink)) as { error: string; message: string };
    expect(body.error).toBe("has_worktree");
    expect(body.message).toContain(task.id);
    expect(body.message).toContain("bug/PLAT-123");
    expect(body.message).toContain("PLAT-123");
    const relink = await post(`/tasks/${task.id}/jira`, { key: "PLAT-7" });
    expect(relink.status).toBe(409);
    expect(await json(relink)).toMatchObject({ error: "has_worktree" });
    // The same issue again only refreshes what the link shows.
    expect((await post(`/tasks/${task.id}/jira`, { key: "PLAT-123" })).status).toBe(200);
    expect((await pipeline.get(task.id)).jira?.status).toBe("In Progress");
    // An unlinked ticket with a worktree may still take an issue: its task/ branch does not move.
    const plain = await pipeline.createTask({ title: "x", repoPath: "/r/a", branch: "task/abc-x", worktreePath: "/wt/a/task-abc-x" });
    expect((await post(`/tasks/${plain.id}/jira`, { key: "PLAT-7" })).status).toBe(200);
  });

  it("answers 409 no_project without a project, 409 no_token when Jira is unconfigured, and has no routes at all without the port", async () => {
    pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true });
    const task = await pipeline.createTask({ title: "x" });
    const none = await post(`/tasks/${task.id}/jira/create`, {});
    expect(none.status).toBe(409);
    expect(await json(none)).toMatchObject({ error: "no_project" });
    const noToken = await app({ token: false }).request(`/tasks/${task.id}/jira`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ key: "PLAT-1" }) });
    expect(noToken.status).toBe(409);
    expect(await json(noToken)).toMatchObject({ error: "no_token" });
    expect((await app({ token: false }).request("/jira/status")).status).toBe(200);
    expect((await app({ jira: false }).request("/jira/status")).status).toBe(404);
    expect((await app({ jira: false }).request(`/tasks/${task.id}/jira`, { method: "DELETE" })).status).toBe(404);
  });

  it("serializes every task with the clocks the sla dependency computes", async () => {
    const task = await pipeline.createTask({ title: "x" });
    const list = (await (await app().request("/tasks")).json()) as Task[];
    expect(list[0]!.sla).toEqual(sla);
    const one = (await json(await app().request(`/tasks/${task.id}`))) as { task: Task };
    expect(one.task.sla).toEqual(sla);
    expect(one.task.jira).toBeNull();
    const bare = (await (await createApp({ db, pipeline, bus }).request("/tasks")).json()) as Task[];
    expect(bare[0]!.sla).toBeNull();
  });
});
