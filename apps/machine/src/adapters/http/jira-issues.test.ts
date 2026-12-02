// The Jira routes as a client meets them, on a small app of their own: no database and no network.
import { JiraSettings, type JiraLink, type TaskState } from "@hardness/contracts";
import { describe, expect, it, vi } from "vitest";

import { JiraAuthError, JiraError, JiraFieldsError, JiraForbiddenError, JiraRateLimitError } from "../../application/jira.ts";
import { JiraIssues } from "../../application/jira-issues.ts";
import { JiraMapping } from "../../application/jira-mapping.ts";
import { memorySends } from "../../application/jira-sends.ts";
import { JiraTasks } from "../../application/jira-tasks.ts";
import { KeyedLock } from "../../application/keyed-lock.ts";
import type { NewTask } from "../../application/pipeline.ts";
import { DEFAULT_POLICY } from "../../domain/policy.ts";
import type { TaskRow } from "../../domain/task.ts";
import { ACME, BETA, type FakeJiraOptions, WORKFLOW, siteSet } from "../../test/jira.ts";
import { responseConformance, violations } from "./openapi/conformance.ts";
import { createOpenApiRouter } from "./openapi/router.ts";
import { jiraIssuesRoutes } from "./routes/jira-issues.routes.ts";
import { jiraRoutes } from "./routes/jira.routes.ts";
import { BadRequest, fail } from "./routes/kit.ts";
import { ZodError } from "zod";

const two = (): Record<string, FakeJiraOptions> => ({ [ACME]: { issues: [{ key: "PLAT-1" }], transitions: WORKFLOW }, [BETA]: { issues: [{ key: "PLAT-1" }], transitions: WORKFLOW } });

function wire(options = two()) {
  const set = siteSet(options);
  const policies = { for: async () => ({ ...DEFAULT_POLICY, jira: null }) };
  const mapping = new JiraMapping({ sites: set.sites, settings: () => JiraSettings.parse({}), repoOf: async () => null, policies });
  const rows = new Map<string, TaskRow>();
  let n = 0;
  const pipeline = {
    get: async (id: string) => rows.get(id)!,
    policyFor: policies.for,
    taskUsage: async () => null,
    list: async () => [...rows.values()],
    createTask: async (input: NewTask) => {
      const row = { id: `task-${++n}`, state: "draft" as TaskState, jira: null, ...input } as unknown as TaskRow;
      rows.set(row.id, row);
      return row;
    },
    findByJiraKey: async (key: string) => [...rows.values()].find((r) => r.jira?.key === key) ?? null,
    setJira: async (id: string, jira: JiraLink | null) => (rows.set(id, { ...rows.get(id)!, jira }), rows.get(id)!),
    record: async () => {},
  };
  const locks = new KeyedLock();
  const issues = new JiraIssues({ sites: set.sites, mapping, pipeline, start: async () => ({ state: "triage" }), resolveRepo: async () => null, checkouts: async () => [], repoOf: async () => null, locks });
  const app = createOpenApiRouter();
  // The tickets here are fakes of a few fields: what a task route answers on a real one is held in jira.test.ts.
  app.use(responseConformance(app, (violation) => void (violation.route.startsWith("POST /tasks/") && violation.status < 300 ? 0 : violations.push(violation))));
  app.onError((error, c) => {
    if (error instanceof ZodError || error instanceof BadRequest) return fail(c, 400, "invalid_request", error.message);
    return fail(c, 500, "internal", error.message);
  });
  app.route("/", jiraRoutes({ pipeline, jira: new JiraTasks({ sites: set.sites, pipeline, mapping, locks }), bus: { publish: () => {} }, serialize: async (row: TaskRow) => row } as never));
  app.route("/", jiraIssuesRoutes({ issues, sends: memorySends() }));
  const json = async (response: Response | Promise<Response>) => {
    const r = await response;
    return { status: r.status, body: (await r.json()) as Record<string, unknown> };
  };
  const get = (path: string) => json(app.request(path));
  const post = (path: string, body: unknown, key: string | null = "k1") => json(app.request(path, { method: "POST", headers: { "content-type": "application/json", ...(key ? { "idempotency-key": key } : {}) }, body: JSON.stringify(body) }));
  return { ...set, app, get, post, rows };
}

describe("reading Jira over HTTP", () => {
  it("lists every site's issues, yours by default, and reads one by its site and key", async () => {
    const { get, fakes } = wire();
    const list = await get("/jira/issues");
    expect(list.status).toBe(200);
    expect((list.body.issues as Array<{ id: string }>).map((i) => i.id).sort()).toEqual([`${ACME}/PLAT-1`, `${BETA}/PLAT-1`]);
    expect(fakes[ACME]!.searches[0]).toContain("currentUser()");
    expect(await get(`/jira/issues/${BETA}/PLAT-1`)).toMatchObject({ status: 200, body: { id: `${BETA}/PLAT-1`, comments: [] } });
    expect(await get(`/jira/issues/${BETA}/PLAT-9`)).toMatchObject({ status: 404, body: { error: "no_issue" } });
    expect(await get("/jira/issues/gone.atlassian.net/PLAT-1")).toMatchObject({ status: 404, body: { error: "unknown_site" } });
    expect(await get("/jira/issues?site=gone.atlassian.net")).toMatchObject({ status: 404, body: { error: "unknown_site" } });
  });

  it("answers 400 for what it cannot read, and 409 with no site configured", async () => {
    const { get } = wire();
    for (const path of ["/jira/issues?view=nope", "/jira/issues?project=plat", "/jira/issues?limit=0", "/jira/issues?cursor=x", `/jira/issues/${ACME}/plat-1`, "/jira/count?jql="]) expect((await get(path)).status, path).toBe(400);
    expect(await wire({}).get("/jira/issues")).toMatchObject({ status: 409, body: { error: "no_token" } });
    expect(await get("/jira/count?jql=x")).toMatchObject({ status: 409, body: { error: "site_required" } });
    expect(await get(`/jira/count?jql=x&site=${ACME}`)).toEqual({ status: 200, body: { count: 1 } });
  });

  it("reads projects, statuses, types, fields and the mapping", async () => {
    const { get } = wire();
    for (const path of ["/jira/projects", `/jira/sites/${ACME}/projects/PLAT/statuses`, `/jira/sites/${ACME}/projects/PLAT/issue-types`, `/jira/sites/${ACME}/projects/PLAT/issue-types/10001/fields`, `/jira/sites/${ACME}/fields`, `/jira/issues/${ACME}/PLAT-1/transitions`, "/jira/mapping", "/jira/status"]) expect((await get(path)).status, path).toBe(200);
  });

  it("gives each failure of a site its own code, and never 500", async () => {
    const cases: Array<[Error, number, string]> = [
      [new JiraAuthError("refused"), 502, "jira_unauthorized"],
      [new JiraForbiddenError("not yours"), 502, "jira_forbidden"],
      [new JiraRateLimitError("slow", 60_000), 429, "jira_rate_limited"],
      [new JiraError("GET: fetch failed"), 502, "jira_unreachable"],
      [new JiraError("503", 503), 502, "jira_failed"],
      [new JiraError("bad jql", 400), 422, "jira_refused"],
    ];
    for (const [error, status, code] of cases) {
      const { get, fakes } = wire();
      fakes[ACME]!.issue = () => Promise.reject(error);
      fakes[ACME]!.search = () => Promise.reject(error);
      expect(await get(`/jira/issues/${ACME}/PLAT-1`)).toMatchObject({ status, body: { error: code } });
      // The old route too, which answered 500 and logged Jira's words.
      const warn = vi.spyOn(console, "error").mockImplementation(() => {});
      expect(await get(`/jira/search?q=words&site=${ACME}`)).toMatchObject({ status, body: { error: code } });
      expect(warn).not.toHaveBeenCalled();
      warn.mockRestore();
      // The other site is as it was.
      expect((await get(`/jira/issues/${BETA}/PLAT-1`)).status).toBe(200);
    }
  });
});

describe("writing to Jira over HTTP", () => {
  it("needs a key to create or send: 428 without it, and nothing is sent", async () => {
    const { post, fakes } = wire();
    for (const [path, body] of [[`/jira/issues/${ACME}/PLAT-1/comments`, { body: "x" }], [`/jira/issues/${ACME}/PLAT-1/transitions`, { to: "In Progress" }], ["/jira/issues", { site: ACME, project: "PLAT", summary: "s" }], ["/jira/import", { issues: [{ site: ACME, key: "PLAT-1" }] }]] as const) expect(await post(path, body, null), path).toMatchObject({ status: 428, body: { error: "precondition_required" } });
    expect(fakes[ACME]!.writes).toEqual([]);
    expect((await post(`/jira/issues/${ACME}/PLAT-1/comments`, { body: "x" }, "k".repeat(201))).status).toBe(400);
  });

  it("posts a comment once per key, on its site, and refuses the key with another body or another issue", async () => {
    const { post, fakes } = wire();
    const path = `/jira/issues/${BETA}/PLAT-1/comments`;
    const first = await post(path, { body: "hello" });
    expect(first).toEqual({ status: 201, body: { id: "1", url: `https://${BETA}/browse/PLAT-1?focusedCommentId=1` } });
    expect(await post(path, { body: "hello" })).toEqual(first);
    expect(fakes[BETA]!.comments["PLAT-1"]).toEqual(["hello"]);
    expect(await post(path, { body: "other" })).toMatchObject({ status: 409, body: { error: "idempotency_conflict" } });
    expect(await post(`/jira/issues/${ACME}/PLAT-1/comments`, { body: "hello" })).toMatchObject({ status: 409, body: { error: "idempotency_conflict" } });
    expect(fakes[ACME]!.writes).toEqual([]);
  });

  it("holds the key of a send whose outcome nobody knows, and frees the key of one Jira refused", async () => {
    const { post, fakes } = wire();
    const path = `/jira/issues/${ACME}/PLAT-1/comments`;
    const comment = fakes[ACME]!.comment;
    fakes[ACME]!.comment = () => Promise.reject(new JiraError("POST: fetch failed"));
    expect(await post(path, { body: "a" }, "lost")).toMatchObject({ status: 502, body: { error: "jira_unreachable" } });
    fakes[ACME]!.comment = () => Promise.reject(new JiraForbiddenError("no"));
    expect(await post(path, { body: "a" }, "refused")).toMatchObject({ status: 502, body: { error: "jira_forbidden" } });
    fakes[ACME]!.comment = comment;
    expect(await post(path, { body: "a" }, "lost")).toMatchObject({ status: 409, body: { error: "idempotency_pending" } });
    expect((await post(path, { body: "a" }, "refused")).status).toBe(201);
  });

  it("moves an issue, and says of each field what is wrong before or after Jira does", async () => {
    const { post, fakes } = wire();
    const path = `/jira/issues/${ACME}/PLAT-1/transitions`;
    expect(await post(path, { to: "Done" }, "a")).toMatchObject({ status: 409, body: { error: "no_transition" } });
    expect((await post(path, { to: "x", id: "1" }, "b")).status).toBe(400);
    const screen = fakes[ACME]!.transitions;
    fakes[ACME]!.transitions = async () => [{ id: "11", name: "Start", to: { name: "In Progress", categoryKey: null }, hasScreen: true, fields: [{ id: "resolution", name: "Resolution", required: true, hasDefault: false, type: "resolution", items: null, custom: null, allowed: null }] }];
    expect(await post(path, { id: "11" }, "c")).toMatchObject({ status: 422, body: { error: "fields_required", fields: { resolution: "Resolution is required" } } });
    fakes[ACME]!.transitions = screen;
    const transition = fakes[ACME]!.transition;
    fakes[ACME]!.transition = () => Promise.reject(new JiraFieldsError("no", { duedate: "Due is needed" }));
    expect(await post(path, { id: "11" }, "d")).toMatchObject({ status: 422, body: { error: "jira_refused", fields: { duedate: "Due is needed" } } });
    fakes[ACME]!.transition = transition;
    expect(await post(path, { to: "In Progress" }, "e")).toMatchObject({ status: 200, body: { status: "In Progress", site: ACME } });
  });

  it("creates an issue and imports issues into tickets, once per key", async () => {
    const { post, rows, fakes } = wire();
    const made = await post("/jira/issues", { site: BETA, project: "PLAT", summary: "New" });
    expect(made).toMatchObject({ status: 201, body: { id: `${BETA}/PLAT-500` } });
    await post("/jira/issues", { site: BETA, project: "PLAT", summary: "New" });
    expect(fakes[BETA]!.writes).toHaveLength(1);
    expect(await post("/jira/issues", { project: "PLAT", summary: "New" }, "x")).toMatchObject({ status: 400 });
    const out = await post("/jira/import", { issues: [{ site: ACME, key: "PLAT-1" }, { site: BETA, key: "PLAT-9" }] });
    expect(out).toMatchObject({ status: 201, body: { results: [{ ok: true, created: true }, { ok: false, error: "no_issue" }] } });
    await post("/jira/import", { issues: [{ site: ACME, key: "PLAT-1" }, { site: BETA, key: "PLAT-9" }] });
    expect(rows.size).toBe(1);
  });

  it("keeps the old forms: with one site they need none, with several they say so", async () => {
    const id = "b933eac0-7593-4564-ac9b-906df1577792";
    const one = wire({ [ACME]: two()[ACME]! });
    one.rows.set(id, { id, state: "draft", jira: null, source: null } as unknown as TaskRow);
    expect(await one.post(`/tasks/${id}/jira`, { key: "PLAT-1" }, null)).toMatchObject({ body: { jira: { key: "PLAT-1", site: ACME } } });
    const many = wire();
    many.rows.set(id, { id, state: "draft", jira: null, source: null } as unknown as TaskRow);
    expect(await many.post(`/tasks/${id}/jira`, { key: "PLAT-1" }, null)).toMatchObject({ status: 409, body: { error: "site_required" } });
    expect(await many.post(`/tasks/${id}/jira/create`, { project: "PLAT" }, null)).toMatchObject({ status: 409, body: { error: "site_required" } });
    expect(await many.post(`/tasks/${id}/jira`, { key: "PLAT-1", site: "gone.atlassian.net" }, null)).toMatchObject({ status: 404, body: { error: "unknown_site" } });
    expect(await many.post(`/tasks/${id}/jira`, { key: "PLAT-1", site: BETA }, null)).toMatchObject({ body: { jira: { site: BETA } } });
  });
});
