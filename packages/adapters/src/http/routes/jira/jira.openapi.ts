// OpenAPI route definitions of Jira by hand (`J` on a ticket): the status, the search, and link, unlink and create on a task.
import { JiraCreateInput, JiraLinkInput, JiraProblemCode, type JiraIssueHit, type JiraSiteStatus, type JiraStatus } from "@hardness/contracts";
import { createRoute, z } from "@hono/zod-openapi";

import { errorResponses, expectSame, jsonBody, jsonContent, type Same, TaskIdParams } from "../../openapi/schemas.ts";
import { TaskSchema } from "../../openapi/task.schema.ts";

const TAGS = ["Jira"];

export const JiraSiteStatusSchema = z
  .object({
    site: z.string().openapi({ example: "acme.atlassian.net" }),
    url: z.string(),
    credential: z.string(),
    identity: z.object({ accountId: z.string(), displayName: z.string(), timeZone: z.string().nullable() }).nullable(),
    tokenExpiresAt: z.string().nullable(),
    polledAt: z.string().nullable(),
    error: z.string().nullable(),
    problem: z.object({ code: JiraProblemCode, message: z.string() }).nullable(),
    backoffUntil: z.string().nullable(),
  })
  .openapi("JiraSiteStatus");
expectSame<Same<z.infer<typeof JiraSiteStatusSchema>, JiraSiteStatus>>();

export const JiraStatusSchema = z
  .object({
    configured: z.boolean(),
    site: z.string().nullable().openapi({ example: "https://acme.atlassian.net" }),
    tokenExpiresAt: z.string().nullable().openapi({ description: "When the token expires: `MACHINE_JIRA_TOKEN_EXPIRES` as set, or the date a 401 named once it has gone" }),
    error: z.string().nullable(),
    sites: z.array(JiraSiteStatusSchema).optional().openapi({ description: "Every configured site; the fields above are the first one's" }),
  })
  .openapi("JiraStatus");
expectSame<Same<z.infer<typeof JiraStatusSchema>, JiraStatus>>();

export const JiraIssueHitSchema = z
  .object({
    key: z.string().openapi({ example: "PLAT-123" }),
    summary: z.string(),
    status: z.string().nullable(),
    issueType: z.string().nullable(),
    url: z.string(),
    site: z.string().optional(),
  })
  .openapi("JiraIssueHit");
expectSame<Same<z.infer<typeof JiraIssueHitSchema>, JiraIssueHit>>();

export const jiraStatusRoute = createRoute({
  operationId: "getJiraStatus",
  method: "get",
  path: "/jira/status",
  tags: TAGS,
  summary: "Whether Jira is configured and reachable",
  description: "The site, when the token expires and the last error. These routes exist only on a machine with Jira wired.",
  responses: { 200: jsonContent(JiraStatusSchema, "Jira's status"), ...errorResponses() },
});

export const jiraSearchRoute = createRoute({
  operationId: "searchJiraIssues",
  method: "get",
  path: "/jira/search",
  tags: TAGS,
  summary: "Search issues to pick from",
  description: "A key or free text; your open issues first. An empty `q` finds nothing. 409 `no_token` when the machine has no Jira token.",
  request: { query: z.object({ q: z.string().optional().openapi({ example: "login", description: "A Jira key or free text" }), site: z.string().optional().openapi({ example: "acme.atlassian.net", description: "One site; every site without it" }) }) },
  responses: { 200: jsonContent(z.array(JiraIssueHitSchema), "The matching issues"), ...errorResponses(404, 409, 422, 429, 502) },
});

export const linkJiraRoute = createRoute({
  operationId: "linkJiraIssue",
  method: "post",
  path: "/tasks/{id}/jira",
  tags: TAGS,
  summary: "Link an existing issue to a task",
  description: "Checks the issue exists (404 `no_issue`). 409: `already_linked_elsewhere` (another open task holds it), `has_worktree` (the branch was named from the link), `site_required` (several sites are configured and the body names none), `notch_task`, `no_token`. 404 `unknown_site`.",
  request: { params: TaskIdParams, ...jsonBody(JiraLinkInput) },
  responses: { 200: jsonContent(TaskSchema, "The task, linked"), ...errorResponses(400, 404, 409, 422, 429, 502) },
});

export const unlinkJiraRoute = createRoute({
  operationId: "unlinkJiraIssue",
  method: "delete",
  path: "/tasks/{id}/jira",
  tags: TAGS,
  summary: "Unlink a task's issue",
  description: "409: `has_worktree` (the task already works on a branch named from the link), `notch_task`, `no_token`.",
  request: { params: TaskIdParams },
  responses: { 200: jsonContent(TaskSchema, "The task, unlinked"), ...errorResponses(404, 409) },
});

export const createJiraRoute = createRoute({
  operationId: "createJiraIssue",
  method: "post",
  path: "/tasks/{id}/jira/create",
  tags: TAGS,
  summary: "Create an issue from a task",
  description: "Creates an issue in the repo's project (or `project`) and links it. On `site`, else the site the repository is mapped to (`settings/jira`), else the only one. 409: `already_linked`, `no_project`, `site_required`, `notch_task`, `no_token`. 404 `unknown_site`.",
  request: { params: TaskIdParams, ...jsonBody(JiraCreateInput) },
  responses: { 201: jsonContent(TaskSchema, "The task, with the new issue linked"), ...errorResponses(400, 404, 409, 422, 429, 502) },
});
