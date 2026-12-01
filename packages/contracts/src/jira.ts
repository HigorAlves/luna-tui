// Jira in the workflow: a task carries at most one issue; the repo's luna.yaml says which Jira
// status each task state moves it to. The machine syncs; the board shows the link and the SLA.
import { z } from "zod";

import type { TaskState } from "./index.ts";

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
}

/** The ticket's clocks. Each is null while its condition does not hold (no gate open, no stage running). */
export interface TaskSla {
  /** Waiting on you at a gate or escalated; `since` is when the wait began. */
  gate: (SlaClock & { since: string; state: TaskState }) | null;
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
