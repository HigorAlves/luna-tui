// The Jira port over Jira Cloud's REST v3 with plain `fetch`: basic auth with your Atlassian
// email and API token, JSON both ways, ADF converted to and from markdown at the edge. A 429
// waits for a short `Retry-After` once, then gives up with the time Jira asked for; a 5xx or
// a network failure of a read is retried twice with a growing pause (a write is never sent
// again: it may have reached Jira); a redirect is never followed, so the token goes only to
// the site (or api.atlassian.com for a scoped one); a 401 is a `JiraAuthError` saying
// the token was rejected or expired, with the expiry when Jira's words name one. With
// `cloudId` set (a scoped token) calls go through api.atlassian.com instead of the site; the
// site is still where issue urls point.
import { z } from "zod";

import {
  type Jira,
  JiraAuthError,
  JiraError,
  type JiraField,
  JiraFieldsError,
  JiraForbiddenError,
  type JiraIssue,
  JiraNotFoundError,
  type JiraProject,
  JiraRateLimitError,
  type JiraSearchPage,
  type JiraTransition,
  issueUrl,
} from "@hardness/application/jira";
import { TEXT_FILE_LIMIT, textFileRefusal } from "@hardness/domain/shared";
import { boundFetch } from "@adapters/settings/bound-fetch.ts";
import { JIRA_MEDIA_HOSTS } from "@adapters/settings/identify.ts";
import { adfToMarkdown, markdownToAdf } from "./adf.ts";

export interface JiraRestOptions {
  site: string;
  email: string;
  token: string;
  /** For a scoped API token: calls go to `https://api.atlassian.com/ex/jira/<cloudId>`. */
  cloudId?: string | null;
  /** Tests pass a fake. */
  fetch?: typeof fetch;
  /** Waits for a 429's `Retry-After`; tests make it instant. */
  sleep?: (ms: number) => Promise<void>;
}

/** The fields every issue read asks for; `comment` brings the comments along. */
export const ISSUE_FIELDS = ["summary", "description", "status", "issuetype", "priority", "duedate", "labels", "updated", "comment", "reporter", "assignee", "components"];
/** The most issues one search page asks for. */
export const SEARCH_PAGE = 50;
/** The pauses before the second and third try of a call Jira or the network failed. */
export const RETRY_BACKOFF_MS = [1_000, 3_000] as const;

/** The longest `Retry-After` a call waits out; a longer one is the caller's to schedule. */
export const MAX_RETRY_AFTER_MS = 5_000;
/** The most pages one listing reads. */
const MAX_PAGES = 20;

const Named = z.object({ name: z.string().optional() }).passthrough();
const Status = z.object({ name: z.string().optional(), statusCategory: z.object({ key: z.string().optional() }).optional() }).passthrough();
const Comment = z.object({
  id: z.string().optional(),
  author: z.object({ accountId: z.string().optional(), displayName: z.string().optional() }).optional(),
  body: z.unknown().optional(),
  created: z.string().optional(),
});
const Fields = z
  .object({
    summary: z.string().optional().nullable(),
    description: z.unknown().optional(),
    status: Status.optional().nullable(),
    issuetype: Named.optional().nullable(),
    priority: Named.optional().nullable(),
    duedate: z.string().optional().nullable(),
    labels: z.array(z.string()).optional(),
    updated: z.string().optional().nullable(),
    reporter: z.object({ accountId: z.string().optional(), displayName: z.string().optional() }).optional().nullable(),
    assignee: z.object({ accountId: z.string().optional(), displayName: z.string().optional() }).optional().nullable(),
    components: z.array(z.object({ name: z.string() })).optional().nullable(),
    comment: z.object({ comments: z.array(Comment) }).optional().nullable(),
  })
  .passthrough();
// `names` comes with `expand=names`: each field's name on the site, custom fields included.
const Issue = z.object({ key: z.string(), fields: Fields, names: z.record(z.string(), z.string()).optional() });
const FieldSchema = z.object({ type: z.string().optional(), items: z.string().optional(), custom: z.string().optional() });
const FieldMeta = z
  .object({
    required: z.boolean().default(false),
    name: z.string().default(""),
    hasDefaultValue: z.boolean().default(false),
    schema: FieldSchema.optional(),
    allowedValues: z.array(z.object({ id: z.union([z.string(), z.number()]).optional(), name: z.string().optional(), value: z.string().optional() })).optional(),
  })
  .passthrough();
const Transitions = z.object({
  transitions: z.array(z.object({ id: z.string(), name: z.string(), to: Status.optional(), hasScreen: z.boolean().optional(), fields: z.record(z.string(), FieldMeta).optional() })),
});
const Projects = z.object({ values: z.array(z.object({ id: z.string(), key: z.string(), name: z.string().default("") })).default([]), isLast: z.boolean().optional() });
const IssueTypes = z.object({ issueTypes: z.array(z.object({ id: z.string(), name: z.string(), subtask: z.boolean().default(false) })).default([]), total: z.number().optional() });
const CreateFields = z.object({ fields: z.array(FieldMeta.extend({ fieldId: z.string() })).default([]), total: z.number().optional() });
const SiteFields = z.array(z.object({ id: z.string(), name: z.string().default(""), schema: FieldSchema.optional() }));
const Posted = z.object({ id: z.string() });
const SearchResults = z.object({ issues: z.array(Issue).default([]), nextPageToken: z.string().optional().nullable() });
const Attachment = z.object({ id: z.string(), filename: z.string().default(""), mimeType: z.string().default(""), size: z.number().default(0) });
const AttachmentList = z.object({ key: z.string(), fields: z.object({ attachment: z.array(Attachment).optional().nullable() }) });
const Count = z.object({ count: z.number() });
const Created = z.object({ key: z.string() });
const Me = z.object({ accountId: z.string(), displayName: z.string().default(""), emailAddress: z.string().optional().nullable(), timeZone: z.string().optional().nullable() });
const ProjectStatuses = z.array(z.object({ statuses: z.array(Status).default([]) }));
const ErrorBody = z.object({ errorMessages: z.array(z.string()).optional(), errors: z.record(z.string(), z.string()).optional() }).partial();

const ISO_DATE = /\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})/;

function toField(id: string, raw: z.infer<typeof FieldMeta>): JiraField {
  return {
    id,
    name: raw.name || id,
    required: raw.required,
    hasDefault: raw.hasDefaultValue,
    type: raw.schema?.type ?? "string",
    items: raw.schema?.items ?? null,
    custom: raw.schema?.custom ?? null,
    allowed: raw.allowedValues ? raw.allowedValues.map((v) => ({ id: String(v.id ?? ""), name: v.name ?? v.value ?? String(v.id ?? "") })) : null,
  };
}

/** The words Jira gave per field, from an answer's body; null when it named none. */
function fieldErrors(body: string): Record<string, string> | null {
  try {
    const parsed = ErrorBody.safeParse(JSON.parse(body));
    return parsed.success && Object.keys(parsed.data.errors ?? {}).length > 0 ? parsed.data.errors! : null;
  } catch {
    return null;
  }
}

/** Jira's error words from an answer's body, or the status alone. */
function describe(status: number, body: string): string {
  try {
    const parsed = ErrorBody.safeParse(JSON.parse(body));
    if (parsed.success) {
      const words = [...(parsed.data.errorMessages ?? []), ...Object.entries(parsed.data.errors ?? {}).map(([k, v]) => `${k}: ${v}`)];
      if (words.length > 0) return words.join("; ");
    }
  } catch {
    // not JSON
  }
  return `HTTP ${status}`;
}

/** Field values as Jira takes them: `{ markdown }` becomes a document. */
function richFields(fields: Record<string, unknown>): Record<string, unknown> {
  const rich = (value: unknown): value is { markdown: string } => typeof value === "object" && value !== null && Object.keys(value).length === 1 && typeof (value as { markdown?: unknown }).markdown === "string";
  return Object.fromEntries(Object.entries(fields).map(([id, value]) => [id, rich(value) ? markdownToAdf(value.markdown) : value]));
}

/** A Jira document: what a rich-text field holds. */
const isDoc = (value: unknown): boolean => typeof value === "object" && value !== null && (value as { type?: unknown }).type === "doc";

/**
 * The description, then each rich-text custom field that holds text as its own section under the field's name. Some projects keep
 * a bug's report in such a field and leave the description empty, so a reader of the description alone sees nothing of it.
 */
function descriptionOf(fields: Record<string, unknown>, names: Record<string, string>): string {
  const sections = Object.entries(fields)
    .filter(([id, value]) => id.startsWith("customfield_") && isDoc(value))
    .map(([id, value]) => [(names[id] ?? id).replace(/\s+/g, " ").trim() || id, adfToMarkdown(value)] as const)
    .filter(([, markdown]) => markdown !== "")
    .map(([name, markdown]) => `## ${name}\n\n${markdown}`);
  return [adfToMarkdown(fields.description), ...sections].filter((part) => part !== "").join("\n\n");
}

function toIssue(site: string, raw: z.infer<typeof Issue>): JiraIssue {
  const f = raw.fields;
  return {
    key: raw.key,
    url: issueUrl(site, raw.key),
    summary: f.summary ?? "",
    description: descriptionOf(f, raw.names ?? {}),
    status: f.status?.name ?? null,
    statusCategory: f.status?.statusCategory?.key ?? null,
    issueType: f.issuetype?.name ?? null,
    priority: f.priority?.name ?? null,
    dueAt: f.duedate ?? null,
    labels: f.labels ?? [],
    updated: f.updated ?? null,
    reporter: f.reporter?.accountId ? { id: f.reporter.accountId, ...(f.reporter.displayName ? { name: f.reporter.displayName } : {}) } : null,
    assignee: f.assignee?.accountId ? { id: f.assignee.accountId, ...(f.assignee.displayName ? { name: f.assignee.displayName } : {}) } : null,
    components: (f.components ?? []).map((c) => c.name),
    comments: (f.comment?.comments ?? []).map((c) => ({
      ...(c.id ? { id: c.id } : {}),
      author: c.author?.displayName ?? "someone",
      authorId: c.author?.accountId ?? null,
      text: adfToMarkdown(c.body),
      created: c.created ?? "",
    })),
  };
}

export function createJira(options: JiraRestOptions): Jira {
  const sleep = options.sleep ?? ((ms) => new Promise<void>((resolve) => setTimeout(resolve, ms)));
  const site = options.site.replace(/\/+$/, "");
  const base = options.cloudId ? `https://api.atlassian.com/ex/jira/${options.cloudId}` : site;
  // Bound here, whatever fetch is given: the token goes to this host alone. An attachment's content may be answered by a redirect to Jira's media host, which is
  // read there without the token; no other redirect is followed.
  const bound = { hosts: [new URL(base).host], fetch: options.fetch ?? fetch };
  const doFetch = boundFetch({ ...bound, redirects: "answer" });
  const filesFetch = boundFetch({ ...bound, redirects: "without-secret", followTo: JIRA_MEDIA_HOSTS });
  const auth = `Basic ${Buffer.from(`${options.email}:${options.token}`).toString("base64")}`;

  async function call<T extends z.ZodType>(method: string, path: string, shape: T | null, body?: unknown, query?: Record<string, string>, raw = false): Promise<z.infer<T>> {
    const url = new URL(`${base}/rest/api/3/${path}`);
    for (const [k, v] of Object.entries(query ?? {})) url.searchParams.set(k, v);
    // A write that failed may have reached Jira: it is never sent again by itself. A search is a read.
    const tries = method === "GET" || path === "search/jql" || path === "search/approximate-count" ? RETRY_BACKOFF_MS.length : 0;
    const request = (): Promise<Response> =>
      (raw ? filesFetch : doFetch)(url.toString(), {
        method,
        headers: { Authorization: auth, Accept: "application/json", ...(body === undefined ? {} : { "Content-Type": "application/json" }) },
        ...(body === undefined ? {} : { body: JSON.stringify(body) }),
      });
    // A 5xx or a dropped connection is tried again, twice, with a pause; the last failure is the one reported.
    let response: Response;
    for (let attempt = 0; ; attempt++) {
      try {
        response = await request();
      } catch (error) {
        if (attempt >= tries) throw new JiraError(`${method} ${path}: ${error instanceof Error ? error.message : String(error)}`);
        await sleep(RETRY_BACKOFF_MS[attempt]!);
        continue;
      }
      if (response.status < 500 || attempt >= tries) break;
      await sleep(RETRY_BACKOFF_MS[attempt]!);
    }
    if (response.status === 429) {
      const seconds = Number(response.headers.get("Retry-After") ?? "1");
      const after = Number.isFinite(seconds) && seconds >= 0 ? seconds : 1;
      const limited = () => new JiraRateLimitError(`Jira rate limit on ${method} ${path}: retry after ${after}s`, response.headers.get("Retry-After") === null ? null : after * 1000);
      if (after * 1000 > MAX_RETRY_AFTER_MS) throw limited();
      await sleep(after * 1000);
      response = await request();
      if (response.status === 429) throw limited();
    }
    // `manual` hides where an opaque redirect points and answers status 0.
    if (response.type === "opaqueredirect" || (response.status >= 300 && response.status < 400)) throw new JiraError(`${method} ${path}: Jira answered a redirect, which is not followed with a token`, response.status || null);
    const text = await response.text();
    if (response.status === 401) {
      const hint = ISO_DATE.exec(text)?.[0] ?? null;
      throw new JiraAuthError(`Jira rejected the token on ${method} ${path} (expired or revoked): ${describe(401, text)}`, hint);
    }
    if (response.status === 404) throw new JiraError(`${method} ${path}: ${describe(404, text)}`, 404);
    if (response.status === 403) throw new JiraForbiddenError(`${method} ${path}: ${describe(403, text)}`);
    if (!response.ok) {
      const fields = response.status === 400 ? fieldErrors(text) : null;
      const message = `${method} ${path}: ${describe(response.status, text)}`;
      throw fields ? new JiraFieldsError(message, fields) : new JiraError(message, response.status);
    }
    if (raw) return text as z.infer<T>;
    if (!shape) return undefined as z.infer<T>;
    let json: unknown;
    try {
      json = JSON.parse(text);
    } catch {
      throw new JiraError(`${method} ${path}: the answer was not JSON`, response.status);
    }
    const parsed = shape.safeParse(json);
    if (!parsed.success) throw new JiraError(`${method} ${path}: unexpected answer: ${z.prettifyError(parsed.error)}`, response.status);
    return parsed.data;
  }

  const notFound = (key: string) => (error: unknown) => {
    if (error instanceof JiraError && error.status === 404) throw new JiraNotFoundError(key);
    throw error;
  };

  return {
    async me() {
      const a = await call("GET", "myself", Me);
      return { accountId: a.accountId, displayName: a.displayName, email: a.emailAddress ?? null, timeZone: a.timeZone ?? null };
    },

    async issue(key) {
      // Every field, not only ISSUE_FIELDS: a rich-text custom field may hold the issue's text (descriptionOf).
      const a = await call("GET", `issue/${encodeURIComponent(key)}`, Issue, undefined, { fields: "*all", expand: "names" }).catch(notFound(key));
      return toIssue(site, a);
    },

    async transitions(key, opts = {}) {
      const a = await call("GET", `issue/${encodeURIComponent(key)}/transitions`, Transitions, undefined, opts.fields ? { expand: "transitions.fields" } : undefined).catch(notFound(key));
      return a.transitions.map(
        (t): JiraTransition => ({
          id: t.id,
          name: t.name,
          to: { name: t.to?.name ?? t.name, categoryKey: t.to?.statusCategory?.key ?? null },
          ...(opts.fields ? { hasScreen: t.hasScreen ?? false, fields: Object.entries(t.fields ?? {}).map(([id, f]) => toField(id, f)) } : {}),
        }),
      );
    },

    async transition(key, id, fields) {
      await call("POST", `issue/${encodeURIComponent(key)}/transitions`, null, { transition: { id }, ...(fields && Object.keys(fields).length > 0 ? { fields: richFields(fields) } : {}) }).catch(notFound(key));
    },

    async comment(key, text) {
      return call("POST", `issue/${encodeURIComponent(key)}/comment`, Posted, { body: markdownToAdf(text) }).catch(notFound(key));
    },

    async editFields(key, fields) {
      await call("PUT", `issue/${encodeURIComponent(key)}`, null, { fields }).catch(notFound(key));
    },

    async search(jql, opts = {}) {
      const a = await call("POST", "search/jql", SearchResults, {
        jql,
        maxResults: opts.maxResults ?? SEARCH_PAGE,
        fields: ISSUE_FIELDS,
        ...(opts.nextPageToken ? { nextPageToken: opts.nextPageToken } : {}),
      });
      return { issues: a.issues.map((i) => toIssue(site, i)), nextPageToken: a.nextPageToken || null } satisfies JiraSearchPage;
    },

    async count(jql) {
      return (await call("POST", "search/approximate-count", Count, { jql })).count;
    },

    async createIssue(project, issueType, summary, descriptionMarkdown) {
      const a = await call("POST", "issue", Created, {
        fields: { project: { key: project }, issuetype: { name: issueType }, summary, description: markdownToAdf(descriptionMarkdown) },
      });
      return { key: a.key, url: issueUrl(site, a.key) };
    },

    async projects() {
      const found: JiraProject[] = [];
      for (let page = 0; page < MAX_PAGES; page++) {
        const a = await call("GET", "project/search", Projects, undefined, { startAt: String(found.length), maxResults: "50", orderBy: "key" });
        found.push(...a.values);
        if (a.isLast !== false || a.values.length === 0) break;
      }
      return found;
    },

    async issueTypes(projectKey) {
      const a = await call("GET", `issue/createmeta/${encodeURIComponent(projectKey)}/issuetypes`, IssueTypes, undefined, { maxResults: "200" });
      return a.issueTypes;
    },

    async createFields(projectKey, issueTypeId) {
      const a = await call("GET", `issue/createmeta/${encodeURIComponent(projectKey)}/issuetypes/${encodeURIComponent(issueTypeId)}`, CreateFields, undefined, { maxResults: "200" });
      return a.fields.map((f) => toField(f.fieldId, f));
    },

    async fields() {
      const a = await call("GET", "field", SiteFields);
      return a.map((f) => toField(f.id, { required: false, hasDefaultValue: false, name: f.name, schema: f.schema }));
    },

    async attachments(key) {
      const a = await call("GET", `issue/${encodeURIComponent(key)}`, AttachmentList, undefined, { fields: "attachment" }).catch(notFound(key));
      return (a.fields.attachment ?? []).map((f) => ({ id: f.id, name: f.filename, mimetype: f.mimeType, size: f.size }));
    },

    async downloadAttachment(id) {
      const meta = await call("GET", `attachment/${encodeURIComponent(id)}`, Attachment);
      const refusal = textFileRefusal(meta.filename, meta.mimeType, meta.size);
      if (refusal) throw new JiraError(`attachment ${id}: ${refusal}`);
      const text = (await call("GET", `attachment/content/${encodeURIComponent(id)}`, null, undefined, { redirect: "false" }, true)) as string;
      if (Buffer.byteLength(text) > TEXT_FILE_LIMIT) throw new JiraError(`attachment ${id}: ${meta.filename} is over 1 MB`);
      return { name: meta.filename, mimetype: meta.mimeType, text };
    },

    async statuses(projectKey) {
      const a = await call("GET", `project/${encodeURIComponent(projectKey)}/statuses`, ProjectStatuses);
      const seen = new Map<string, string | null>();
      for (const type of a) for (const s of type.statuses) if (s.name && !seen.has(s.name)) seen.set(s.name, s.statusCategory?.key ?? null);
      return [...seen].map(([name, categoryKey]) => ({ name, categoryKey }));
    },
  };
}
