// `settings/jira` (RFC 0014): its `values`. A repository's entry names its Jira site and project and, field by field, overrides
// the `jira` block of its luna.yaml; what it leaves out stays luna.yaml's, and a repository with no entry is luna.yaml's alone.
// `PATCH /settings/jira` takes a JSON merge patch (RFC 7396) of it: null takes a repository or a member away (it is luna.yaml's again), `{}` changes nothing,
// and an empty string means off. No value here is where a credential is sent.
import { z } from "zod";

import { TaskState } from "./index.ts";

/** A Jira site's name, or its https address. */
export const JiraSiteAddress = z
  .string()
  .max(255)
  .regex(/^(?:https:\/\/)?[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+(?::\d{1,5})?\/?$/, "a Jira site like acme.atlassian.net")
  .transform((address) => address.toLowerCase().replace(/^https:\/\//, "").replace(/\/$/, ""));

export const JiraProjectKey = z.string().regex(/^[A-Z][A-Z0-9_]{0,40}$/, "a Jira project key like PLAT");
/** A repository on the wire: `github.com/owner/name`. */
export const RepoAddress = z.string().regex(/^github\.com\/[\w.-]+\/[\w.-]+$/, "a repository like github.com/acme/app");

/** A record by task state. The states are read at parse time: this module loads before they do. */
const byState = <T extends z.ZodType>(value: T) => z.record(z.string(), value).refine((record) => Object.keys(record).every((state) => TaskState.safeParse(state).success), "a key is not a task state");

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
    repos: z.record(RepoAddress, JiraRepoMapping).default({}),
    /** The site of the incident search; needed when several are configured. */
    incidents: z.object({ site: JiraSiteAddress.optional() }).strict().default({}),
    /** The site (and project) of a postmortem's action items; needed when several are configured. */
    actionItems: z.object({ site: JiraSiteAddress.optional(), project: JiraProjectKey.optional() }).strict().default({}),
  })
  .strict();
export type JiraSettings = z.infer<typeof JiraSettings>;

export const JIRA_SETTINGS_DEFAULTS: JiraSettings = { repos: {}, incidents: {}, actionItems: {} };
