// Jira in the workflow: a task carries at most one issue; the repo's luna.yaml says which Jira
// status each task state moves it to. The machine syncs; the board shows the link and the SLA.
import { z } from "zod";

import type { TaskState } from "../index.ts";

/** The linked issue as the machine last saw it (JiraWatch refreshes it every few minutes). */
export interface JiraLink {
  key: string;
  url: string;
  issueType: string | null;
  status: string | null;
  priority: string | null;
  dueAt: string | null;
  syncedAt: string | null;
  /** The last declared transition that Jira refused, until the next one succeeds. */
  blocked: { wanted: string; current: string | null; why: string; at: string } | null;
  /** When the ticket was linked by hand or from the board (`J`, create); null for a link made with the ticket. The Jira due clock counts from here when later than creation. */
  linkedAt?: string | null;
  /** The Jira site's timezone (`/rest/api/3/myself` `timeZone`), read once by JiraWatch: the issue's due date ends at 23:59:59 there. Null until read (UTC is assumed). */
  timeZone?: string | null;
  /** The Jira site the issue is on (`acme.atlassian.net`). Absent on a link from before sites: the host of `url` says it. */
  site?: string | null;
}

/** One SLA clock: when it is due and whether it has passed. */
export interface SlaClock {
  dueAt: string;
  overdue: boolean;
  /** Seconds the clock allows, as configured. */
  targetSecs: number;
  /** When it started counting: the wait's start (gate), the run's start or the state's (stage), the creation (cycle), the creation or the link (Jira due). */
  since: string;
}

/** The ticket's clocks. Each is null while its condition does not hold (no gate open, no stage running). */
export interface TaskSla {
  /** Waiting on you at a gate or escalated; `since` is when the wait began. */
  gate: (SlaClock & { state: TaskState }) | null;
  /** A stage running longer than its target; `warn` is true from 80% of the target. */
  stage: (SlaClock & { stage: TaskState; warn: boolean }) | null;
  /** Created to closed. */
  cycle: SlaClock | null;
  /** The Jira issue's own due date, when linked and set: the end of that day in the site's timezone; `targetSecs` counts from the task's creation or its link time, whichever is later. */
  jiraDue: SlaClock | null;
}

/** `POST /tasks/:id/jira`: link an existing issue. */
export const JiraLinkInput = z.object({
  key: z.string().regex(/^[A-Z][A-Z0-9_]+-\d+$/, "a Jira key like PLAT-123"),
  /** The site the issue is on; optional while one site is configured, else 409 `site_required`. */
  site: z.string().min(1).max(255).optional(),
});
export type JiraLinkInput = z.infer<typeof JiraLinkInput>;

/** `POST /tasks/:id/jira/create`: an issue from the ticket, in the repo's project (or `project`). */
export const JiraCreateInput = z.object({
  project: z.string().min(1).optional(),
  issueType: z.string().min(1).optional(),
  /** The site to create it on; the repository's own site (`settings/jira.repos`) or the only one without it. */
  site: z.string().min(1).max(255).optional(),
});
export type JiraCreateInput = z.infer<typeof JiraCreateInput>;

/** `GET /jira/search?q=`: a key or free text; your open issues first. */
export interface JiraIssueHit {
  key: string;
  summary: string;
  status: string | null;
  issueType: string | null;
  url: string;
  /** The site it is on. */
  site?: string;
}

/** Why a site cannot be used, in the codes a credential's `problem` uses. */
export const JiraProblemCode = z.enum(["unauthorized", "expired", "missing_scope", "unreachable", "rate_limited", "identity_taken"]);
export type JiraProblemCode = z.infer<typeof JiraProblemCode>;

/** One configured site, as it answered last. One that fails never blanks the others. */
export interface JiraSiteStatus {
  site: string;
  url: string;
  /** The credential's id. */
  credential: string;
  identity: { accountId: string; displayName: string; timeZone: string | null } | null;
  tokenExpiresAt: string | null;
  polledAt: string | null;
  error: string | null;
  problem: { code: JiraProblemCode; message: string } | null;
  /** When the site is asked again after a rate limit or a refused token. */
  backoffUntil: string | null;
}

/** `GET /jira/status`: whether Jira is configured and reachable. */
export interface JiraStatus {
  configured: boolean;
  site: string | null;
  /** When the token expires: `MACHINE_JIRA_TOKEN_EXPIRES` as set, or the date a 401 named once it has gone; null when neither is known. The machine warns daily inside the last two weeks. */
  tokenExpiresAt: string | null;
  error: string | null;
  /** Every configured site. `site`, `tokenExpiresAt` and `error` above are the first one's. */
  sites?: JiraSiteStatus[];
}

/** What a client may do with an item now; `allowed` is true exactly when `reason` is null, and `confirm` is a sentence to show first. */
export interface JiraItemAction {
  id: "comment" | "transition" | "import";
  allowed: boolean;
  reason: string | null;
  confirm: string | null;
}

/** An issue in a list. `id` is its site and key. */
export interface JiraIssueRow {
  id: string;
  site: string;
  key: string;
  url: string;
  project: string;
  summary: string;
  status: string | null;
  statusCategory: string | null;
  issueType: string | null;
  priority: string | null;
  dueAt: string | null;
  labels: string[];
  updated: string | null;
  assignee: { id: string; name: string | null } | null;
  reporter: { id: string; name: string | null } | null;
  /** The open ticket linked to it. */
  taskId: string | null;
  actions: JiraItemAction[];
}

export interface JiraCommentView {
  id: string | null;
  author: string;
  authorId: string | null;
  /** Markdown. */
  body: string;
  created: string;
}

export interface JiraIssueDetail extends JiraIssueRow {
  /** Markdown. */
  description: string;
  components: string[];
  /** Oldest first. */
  comments: JiraCommentView[];
}

/** The lists `GET /jira/issues` knows: yours open, yours done this week, those you reported or watch, those changed this week, and what the intakes match. */
export const JiraIssueView = z.enum(["mine", "done", "reported", "watching", "recent", "intake"]);
export type JiraIssueView = z.infer<typeof JiraIssueView>;

/** A site's part of a list: what went wrong there, and whether its rows are the ones last read. */
export interface JiraSiteRead {
  site: string;
  error: string | null;
  problem: { code: JiraProblemCode; message: string } | null;
  /** When its rows were read; null when they never were. */
  readAt: string | null;
  stale: boolean;
}

export interface JiraIssuePage {
  issues: JiraIssueRow[];
  sites: JiraSiteRead[];
  /** For the next page, over every site that has one; null at the end. */
  cursor: string | null;
}

export interface JiraFieldView {
  id: string;
  name: string;
  required: boolean;
  hasDefault: boolean;
  type: string;
  items: string | null;
  custom: string | null;
  allowed: { id: string; name: string }[] | null;
}

export interface JiraTransitionView {
  id: string;
  name: string;
  to: { name: string; category: string | null };
  /** It opens a screen: `fields` are what can, and must, be set on the way. */
  hasScreen: boolean;
  fields: JiraFieldView[];
}

/** A comment's or a description's text, at most what Jira takes. */
export const JIRA_TEXT_MAX = 32_767;

/** `POST /jira/issues/{site}/{key}/comments`. */
export const JiraCommentInput = z.object({ body: z.string().trim().min(1).max(JIRA_TEXT_MAX) }).strict();
export type JiraCommentInput = z.infer<typeof JiraCommentInput>;

/** `POST /jira/issues/{site}/{key}/transitions`: by its id, or by the status it leads to. */
export const JiraTransitionInput = z
  .object({ id: z.string().min(1).max(50).optional(), to: z.string().min(1).max(255).optional(), fields: z.record(z.string().min(1).max(100), z.unknown()).optional() })
  .strict()
  .refine((input) => (input.id === undefined) !== (input.to === undefined), "give either id or to");
export type JiraTransitionInput = z.infer<typeof JiraTransitionInput>;

/** `POST /jira/issues`: an issue with no ticket. */
export const JiraNewIssueInput = z
  .object({
    site: z.string().min(1).max(255),
    project: z.string().regex(/^[A-Z][A-Z0-9_]{0,40}$/, "a Jira project key like PLAT"),
    issueType: z.string().min(1).max(100).default("Task"),
    summary: z.string().trim().min(1).max(255),
    description: z.string().max(JIRA_TEXT_MAX).default(""),
  })
  .strict();
export type JiraNewIssueInput = z.infer<typeof JiraNewIssueInput>;

/** `POST /jira/import`: tickets from issues, each row by itself. `repo` is `github.com/owner/name`; without it, the one repository mapped to the issue's project. */
export const JiraImportInput = z
  .object({
    issues: z.array(z.object({ site: z.string().min(1).max(255), key: JiraLinkInput.shape.key }).strict()).min(1).max(50),
    repo: z.string().regex(/^github\.com\/[\w.-]+\/[\w.-]+$/, "a repository like github.com/acme/app").optional(),
    projectId: z.string().min(1).max(100).optional(),
    start: z.boolean().default(false),
  })
  .strict();
export type JiraImportInput = z.infer<typeof JiraImportInput>;

export type JiraImportRow = { site: string; key: string } & ({ ok: true; taskId: string; created: boolean; start: { ok: true; state: TaskState } | { ok: false; error: string; message: string } | null } | { ok: false; error: string; message: string });

/** One repository's Jira as it is in force: luna.yaml with `settings/jira.repos` over it. */
export interface JiraRepoView {
  repo: string;
  site: string | null;
  /** Why no site is its own. */
  problem: "no_site" | "site_required" | "unknown_site" | null;
  /** Whether the settings map it. */
  mapped: boolean;
  project: string | null;
  intake: { jql: string; everySecs: number } | null;
  on: Record<string, string>;
  comments: "none" | "milestones" | "gates";
  fields: Record<string, Record<string, string>>;
  branch: string;
}
