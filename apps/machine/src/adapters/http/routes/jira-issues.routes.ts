// Jira's own issues over HTTP. A route that creates or sends needs an `Idempotency-Key`; what it answered once it answers again.
import type { Context } from "hono";

import type { JiraIssues } from "../../../application/jira-issues.ts";
import type { Sends } from "../../../application/jira-sends.ts";
import { createOpenApiRouter } from "../openapi/router.ts";
import { jiraRefused, onJiraError } from "./jira.errors.ts";
import {
  commentIssueRoute,
  countIssuesRoute,
  createIssueRoute,
  importIssuesRoute,
  listCreateFieldsRoute,
  listFieldsRoute,
  listIssueTypesRoute,
  listIssuesRoute,
  listMappingsRoute,
  listProjectsRoute,
  listStatusesRoute,
  listTransitionsRoute,
  readIssueRoute,
  transitionIssueRoute,
} from "./jira-issues.openapi.ts";
import { BadRequest, IDEMPOTENCY_KEY_MAX, fail } from "./kit.ts";

export interface JiraIssuesRouteDeps {
  issues: JiraIssues;
  /** The idempotency table. */
  sends: Sends;
}

/** The request's key; null when there is none (428). */
function sendKey(c: Context): string | null {
  const key = c.req.header("idempotency-key");
  if (key === undefined || key === "") return null;
  if (key.length > IDEMPOTENCY_KEY_MAX) throw new BadRequest(`Idempotency-Key must be 1 to ${IDEMPOTENCY_KEY_MAX} characters`);
  return key;
}
const keyRequired = (c: Context) => fail(c, 428, "precondition_required", "this request needs an Idempotency-Key");

export function jiraIssuesRoutes({ issues, sends }: JiraIssuesRouteDeps) {
  const app = createOpenApiRouter();
  app.onError(onJiraError);

  app.openapi(listIssuesRoute, async (c) => {
    const query = c.req.valid("query");
    return c.json(await issues.list({ ...query, view: query.view ?? "mine" }), 200);
  });
  app.openapi(readIssueRoute, async (c) => {
    const { site, key } = c.req.valid("param");
    return c.json(await issues.detail(site, key), 200);
  });
  app.openapi(commentIssueRoute, async (c) => {
    const key = sendKey(c);
    if (!key) return keyRequired(c);
    const at = c.req.valid("param");
    const { body } = c.req.valid("json");
    const out = await sends.run({ key, route: commentIssueRoute.path, body: { ...at, body } }, async () => ({ status: 201, response: await issues.comment(at.site, at.key, body) }), jiraRefused);
    return c.json(out.response, 201);
  });
  app.openapi(listTransitionsRoute, async (c) => {
    const { site, key } = c.req.valid("param");
    return c.json({ transitions: await issues.transitions(site, key) }, 200);
  });
  app.openapi(transitionIssueRoute, async (c) => {
    const key = sendKey(c);
    if (!key) return keyRequired(c);
    const at = c.req.valid("param");
    const input = c.req.valid("json");
    const out = await sends.run({ key, route: transitionIssueRoute.path, body: { ...at, input } }, async () => ({ status: 200, response: await issues.transition(at.site, at.key, input) }), jiraRefused);
    return c.json(out.response, 200);
  });
  app.openapi(createIssueRoute, async (c) => {
    const key = sendKey(c);
    if (!key) return keyRequired(c);
    const input = c.req.valid("json");
    const out = await sends.run({ key, route: createIssueRoute.path, body: input }, async () => ({ status: 201, response: await issues.create(input) }), jiraRefused);
    return c.json(out.response, 201);
  });
  app.openapi(importIssuesRoute, async (c) => {
    const key = sendKey(c);
    if (!key) return keyRequired(c);
    const input = c.req.valid("json");
    // An import finds the tickets it made before, so a failed one is safe to ask again.
    const out = await sends.run({ key, route: importIssuesRoute.path, body: input }, async () => ({ status: 201, response: { results: await issues.import(input) } }), () => true);
    return c.json(out.response, 201);
  });
  app.openapi(listProjectsRoute, async (c) => c.json(await issues.projects(c.req.valid("query").site), 200));
  app.openapi(listStatusesRoute, async (c) => {
    const { site, project } = c.req.valid("param");
    return c.json({ statuses: await issues.statuses(site, project) }, 200);
  });
  app.openapi(listIssueTypesRoute, async (c) => {
    const { site, project } = c.req.valid("param");
    return c.json({ issueTypes: await issues.issueTypes(site, project) }, 200);
  });
  app.openapi(listCreateFieldsRoute, async (c) => {
    const { site, project, issueType } = c.req.valid("param");
    return c.json({ fields: await issues.createFields(site, project, issueType) }, 200);
  });
  app.openapi(listFieldsRoute, async (c) => c.json({ fields: await issues.fields(c.req.valid("param").site) }, 200));
  app.openapi(countIssuesRoute, async (c) => {
    const { jql, site } = c.req.valid("query");
    return c.json({ count: await issues.count(jql, site) }, 200);
  });
  app.openapi(listMappingsRoute, async (c) => c.json({ repos: await issues.mappings() }, 200));
  return app;
}
