// The Jira port: everything the machine asks Jira Cloud, as typed calls over one API token.
// The REST v3 adapter implements it; tests pass a fake. Every method throws a `JiraError`
// carrying Jira's own words when a call fails; a 401 is a `JiraAuthError` (the token was
// rejected or has expired), an unknown issue a `JiraNotFoundError`. Descriptions and comments
// cross the port as markdown: the adapter converts Atlassian Document Format both ways.

import { isFenced } from "@application/ops/fence.ts";

export class JiraError extends Error {
  constructor(
    message: string,
    /** The HTTP status, when the failure was an HTTP answer. */
    readonly status: number | null = null,
  ) {
    super(message);
    this.name = "JiraError";
  }
}

/** Jira answered 401: the token was rejected or has expired. */
export class JiraAuthError extends JiraError {
  constructor(
    message: string,
    /** When Jira said the token expires, if it said. */
    readonly expiresAt: string | null = null,
  ) {
    super(message, 401);
    this.name = "JiraAuthError";
  }
}

/** Jira answered 403: the token is good and may not do this (a permission, a scope, or a captcha on the account). */
export class JiraForbiddenError extends JiraError {
  constructor(message: string) {
    super(message, 403);
    this.name = "JiraForbiddenError";
  }
}

/** Jira answered 429, or the site is still inside the pause it asked for. */
export class JiraRateLimitError extends JiraError {
  constructor(
    message: string,
    /** How long Jira asked to wait; null when it did not say. */
    readonly retryAfterMs: number | null = null,
  ) {
    super(message, 429);
    this.name = "JiraRateLimitError";
  }
}

/** Jira refused a write for its fields: the words of each, by field id. */
export class JiraFieldsError extends JiraError {
  constructor(
    message: string,
    readonly fields: Record<string, string>,
    status = 400,
  ) {
    super(message, status);
    this.name = "JiraFieldsError";
  }
}

/** Several sites are configured and the call names none: 409 `site_required`. */
export class SiteRequiredError extends JiraError {
  constructor(readonly sites: readonly string[]) {
    super(`several Jira sites are configured: name one (${sites.join(", ")})`);
    this.name = "SiteRequiredError";
  }
}

/** The named site has no credential: 404 `unknown_site`. */
export class UnknownSiteError extends JiraError {
  constructor(site: string) {
    super(`no Jira site ${site.slice(0, 255)} is configured`);
    this.name = "UnknownSiteError";
  }
}

/** What a log line may say about a failed Jira call: the kind and the status. Jira's own words can quote an issue, and Jira text is never logged. */
export function jiraWhy(error: unknown): string {
  if (isFenced(error)) return "stopped";
  if (error instanceof JiraAuthError) return "the token was refused (401)";
  if (error instanceof JiraRateLimitError) return "rate limited (429)";
  if (error instanceof JiraNotFoundError) return "no such issue (404)";
  if (error instanceof SiteRequiredError || error instanceof UnknownSiteError || error instanceof NoJiraTokenError) return error.message;
  if (error instanceof JiraError) return error.status === null ? "Jira was not reached" : `Jira answered ${error.status}`;
  return error instanceof Error ? error.name : "failed";
}

/** No issue with that key, or none the token may see. */
export class JiraNotFoundError extends JiraError {
  constructor(readonly key: string) {
    super(`Jira has no issue ${key} (or the token cannot see it)`, 404);
    this.name = "JiraNotFoundError";
  }
}

/** Jira is not configured: `MACHINE_JIRA_SITE`, `MACHINE_JIRA_EMAIL` and `MACHINE_JIRA_TOKEN` are unset. */
export class NoJiraTokenError extends JiraError {
  constructor() {
    super("Jira is not configured: set MACHINE_JIRA_SITE, MACHINE_JIRA_EMAIL and MACHINE_JIRA_TOKEN");
    this.name = "NoJiraTokenError";
  }
}

export interface JiraMe {
  accountId: string;
  displayName: string;
  email: string | null;
  /** The account's (and so the site's, for due dates) IANA timezone, e.g. `America/Sao_Paulo`; null when Jira left it out. */
  timeZone: string | null;
}

/** One comment on an issue, oldest first in `JiraIssue.comments`. */
export interface JiraComment {
  /** Jira's id of the comment; absent when the adapter did not read it. */
  id?: string;
  author: string;
  /** The author's account id; null when Jira left it out. */
  authorId: string | null;
  /** The body as markdown. */
  text: string;
  created: string;
}

/** An issue as the machine reads it; `description` and the comments are markdown. */
export interface JiraIssue {
  key: string;
  url: string;
  summary: string;
  description: string;
  status: string | null;
  /** Jira's status category key: `new`, `indeterminate` or `done`. */
  statusCategory: string | null;
  issueType: string | null;
  priority: string | null;
  /** `YYYY-MM-DD` as Jira stores it; the machine reads it as a date. */
  dueAt: string | null;
  labels: string[];
  /** Jira's `updated` stamp, so intake can tell an issue that moved since it last asked. */
  updated: string | null;
  /** Who filed it; absent when the adapter did not read it. */
  reporter?: { id: string; name?: string } | null;
  /** Who it is assigned to; absent when the adapter did not read it, null when nobody. */
  assignee?: { id: string; name?: string } | null;
  /** Its components' names. */
  components?: string[];
  comments: JiraComment[];
}

/** A transition the issue can take right now. */
export interface JiraTransition {
  id: string;
  name: string;
  to: { name: string; categoryKey: string | null };
  /** It opens a screen in Jira; only its fields can be set on the way. */
  hasScreen?: boolean;
  /** The screen's fields, when they were asked for. */
  fields?: JiraField[];
}

/** A field of a transition's screen, of an issue type's create form, or of the site. */
export interface JiraField {
  id: string;
  name: string;
  required: boolean;
  /** Jira fills it in when it is left out. */
  hasDefault: boolean;
  /** Jira's schema type (`string`, `option`, `array`, `user`, …) and, for an array, its items' type. */
  type: string;
  items: string | null;
  /** The custom type's key (`…:textarea`); null for a system field. */
  custom: string | null;
  /** The values it may take; null for a free one. */
  allowed: Array<{ id: string; name: string }> | null;
}

export interface JiraProject {
  id: string;
  key: string;
  name: string;
}

export interface JiraIssueType {
  id: string;
  name: string;
  subtask: boolean;
}

/** A comment as Jira took it. */
export interface JiraPosted {
  id: string;
}

export interface JiraSearchPage {
  issues: JiraIssue[];
  nextPageToken: string | null;
}

export interface JiraStatusName {
  name: string;
  categoryKey: string | null;
}

export interface Jira {
  /** Who the token belongs to. */
  me(): Promise<JiraMe>;
  /** The issue with its description and comments as markdown. */
  issue(key: string): Promise<JiraIssue>;
  /** The transitions available from the issue's current status. */
  transitions(key: string, options?: { fields?: boolean }): Promise<JiraTransition[]>;
  /** Performs one transition, setting `fields` on the way when given. */
  transition(key: string, id: string, fields?: Record<string, unknown>): Promise<void>;
  /** Posts a comment; `text` is markdown. Answers the comment's id when Jira gave one. */
  comment(key: string, text: string): Promise<JiraPosted | void>;
  /** Sets fields on the issue, e.g. `{ customfield_10045: "https://…" }`. */
  editFields(key: string, fields: Record<string, unknown>): Promise<void>;
  /** One page of a JQL search, newest-updated first as the JQL orders it. */
  search(jql: string, options?: { maxResults?: number; nextPageToken?: string | null }): Promise<JiraSearchPage>;
  /** About how many issues a JQL matches. */
  count(jql: string): Promise<number>;
  /** Creates an issue; the description is markdown. */
  createIssue(project: string, issueType: string, summary: string, descriptionMarkdown: string): Promise<{ key: string; url: string }>;
  /** Every status name the project's workflows use. */
  statuses(projectKey: string): Promise<JiraStatusName[]>;
  /** The projects the token can see. */
  projects(): Promise<JiraProject[]>;
  /** The issue types a project's issues can be created as. */
  issueTypes(projectKey: string): Promise<JiraIssueType[]>;
  /** The create form of one issue type. */
  createFields(projectKey: string, issueTypeId: string): Promise<JiraField[]>;
  /** Every field of the site. */
  fields(): Promise<JiraField[]>;
  /** The issue's attachments, as references. */
  attachments(key: string): Promise<JiraAttachment[]>;
  /** A text attachment (md, txt, csv; 1 MB at most) as text; any other file is refused. */
  downloadAttachment(id: string): Promise<{ name: string; mimetype: string; text: string }>;
}

export interface JiraAttachment {
  id: string;
  name: string;
  mimetype: string;
  size: number;
}

/** A Jira key like `PLAT-123`, as a whole token. */
export const JIRA_KEY = /\b([A-Z][A-Z0-9_]+-\d+)\b/;

/** The first Jira key in a text, or null. */
export function findJiraKey(text: string): string | null {
  return JIRA_KEY.exec(text)?.[1] ?? null;
}

/** The issue's page on the site: `https://acme.atlassian.net/browse/PLAT-123`. */
export function issueUrl(site: string, key: string): string {
  return `${site.replace(/\/+$/, "")}/browse/${key}`;
}

/** The port with nothing behind it: every call fails with the same clear reason. */
export function noTokenJira(): Jira {
  const refuse = () => Promise.reject(new NoJiraTokenError());
  return {
    me: refuse,
    issue: refuse,
    transitions: refuse,
    transition: refuse,
    comment: refuse,
    editFields: refuse,
    search: refuse,
    count: refuse,
    createIssue: refuse,
    statuses: refuse,
    projects: refuse,
    issueTypes: refuse,
    createFields: refuse,
    fields: refuse,
    attachments: refuse,
    downloadAttachment: refuse,
  };
}

export { messageOf } from "@application/shared/github.ts";
