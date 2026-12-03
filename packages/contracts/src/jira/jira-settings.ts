// `settings/jira` (RFC 0015): its `values`, the sites of the incident search and of a postmortem's action items. A repository's Jira (its site, project,
// intake, statuses) is its project's own settings (`jira`, RFC 0015 B9). What `repos` held is moved there once, when the repository's luna.yaml has been
// imported (at boot, or when it appears): an entry that waits for its checkout or its file stays here, read as before and shown, and a PATCH takes no `repos`.
// `PATCH /settings/jira` takes a JSON merge patch (RFC 7396) of it. No value here is where a credential is sent.
import { z } from "zod";

import { TaskState } from "../index.ts";

import { JiraSiteAddress } from "./jira-site.ts";

export { JiraSiteAddress };

export const JiraProjectKey = z.string().regex(/^[A-Z][A-Z0-9_]{0,40}$/, "a Jira project key like PLAT");
/** A record by task state. The states are read at parse time: this module loads before they do. */
const byState = <T extends z.ZodType>(value: T) => z.record(z.string(), value).refine((record) => Object.keys(record).every((state) => TaskState.safeParse(state).success), "a key is not a task state");

/** A repository on the wire: `github.com/owner/name`. */
const MappedRepo = z.string().regex(/^github\.com\/[\w.-]+\/[\w.-]+$/, "a repository like github.com/acme/app");

/** What `settings/jira.repos` held for a repository before B9: still read while it waits to move into the project's `jira` block. */
export const JiraRepoMapping = z
  .object({
    site: JiraSiteAddress,
    project: JiraProjectKey,
    /** What is taken in, over luna.yaml's; an empty `jql` takes nothing in. */
    intake: z.object({ jql: z.string().max(4000), everyMinutes: z.number().int().min(1).max(1440).optional() }).strict().optional(),
    /** Task state to the status its issue moves to, over luna.yaml's state by state; an empty one means the state moves nothing. */
    on: byState(z.string().max(255)).optional(),
    comments: z.enum(["none", "milestones", "gates"]).optional(),
    /** Task state to the fields set on its move, over luna.yaml's state by state; an empty record sets none. Over one with fields, a patch empties it by nulling each. */
    fields: byState(z.record(z.string().max(100).regex(/^[A-Za-z][\w.-]*$/, "a Jira field id like customfield_10045"), z.string().max(1000))).optional(),
    branch: z.string().min(1).max(200).optional(),
  })
  .strict();
export type JiraRepoMapping = z.infer<typeof JiraRepoMapping>;

export const JiraSettings = z
  .object({
    /** The entries that have not moved into their project's settings yet (no checkout, or no luna.yaml to lay them over). */
    repos: z.record(MappedRepo, JiraRepoMapping).default({}),
    /** The site of the incident search; needed when several are configured. */
    incidents: z.object({ site: JiraSiteAddress.optional() }).strict().default({}),
    /** The site (and project) of a postmortem's action items; needed when several are configured. */
    actionItems: z.object({ site: JiraSiteAddress.optional(), project: JiraProjectKey.optional() }).strict().default({}),
  })
  .strict();
export type JiraSettings = z.infer<typeof JiraSettings>;

export const JIRA_SETTINGS_DEFAULTS: JiraSettings = { repos: {}, incidents: {}, actionItems: {} };
