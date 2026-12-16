// Settings and credentials of the headless backend (RFC 0015): `GET|PATCH /settings/{area}`, `/settings/credentials*` and `GET /capabilities`.
// No shape here can hold a secret: a credential is answered by its last four characters at most.
import { z } from "zod";

export const SETTINGS_AREAS = ["github", "jira", "slack", "tickets", "planner", "budgets", "inbox", "machine", "docker"] as const;
export const SettingsArea = z.enum(SETTINGS_AREAS);
export type SettingsArea = z.infer<typeof SettingsArea>;

/** A review bot's GitHub login, kept as REST gives it: lower case, with the `[bot]` suffix (added when a person leaves it out). */
const BotLogin = z
  .string()
  .trim()
  .regex(/^[A-Za-z0-9][A-Za-z0-9-]{0,38}(\[bot\])?$/, "a GitHub bot login, such as coderabbitai[bot]")
  .transform((login) => (login.toLowerCase().endsWith("[bot]") ? login.toLowerCase() : `${login.toLowerCase()}[bot]`));

/** `settings/github`: what the machine trusts on a PR beyond the repository's own people. */
export const GithubSettings = z
  .object({
    /** The review bots whose PR comments the ship watch answers, fixes and resolves like a collaborator's. They never approve a PR or send the ship command. */
    trustedBots: z.array(BotLogin).max(20).default([]),
  })
  .strict();
export type GithubSettings = z.infer<typeof GithubSettings>;

export const AreaSettings = z.object({
  area: SettingsArea,
  /** Goes up by one on each change, of the switch or of the values: the `If-Match` of the next PATCH. 0 while nothing was ever written. It says nothing of
   *  whether the area is decided: values may be written before anybody decides it. */
  rev: z.number().int(),
  /** The area's loops and automatic writes run only while true. */
  enabled: z.boolean(),
  /** Whether the switch was decided, by a PATCH of `enabled` or by a boot that found the environment's credential. While false the area is off, and a later boot
   *  may still turn it on. */
  decided: z.boolean(),
  values: z.record(z.string(), z.unknown()),
  /** `settings/machine` only: the structural settings, read-only, each a restart away; a secret's value is null. */
  fixed: z.array(z.object({ name: z.string(), value: z.string().nullable(), restart: z.literal(true) })).optional(),
});
export type AreaSettings = z.infer<typeof AreaSettings>;

export const CREDENTIAL_KINDS = ["github", "jira", "slack"] as const;
export const CredentialKind = z.enum(CREDENTIAL_KINDS);
export type CredentialKind = z.infer<typeof CredentialKind>;

export const CREDENTIAL_PROBLEMS = ["unauthorized", "expired", "missing_scope", "unreachable", "rate_limited", "identity_taken"] as const;
export const CredentialProblem = z.object({ code: z.enum(CREDENTIAL_PROBLEMS), message: z.string() });
export type CredentialProblem = z.infer<typeof CredentialProblem>;

export const GitHubIdentity = z.object({ id: z.number().int(), login: z.string() }).strict();
export const JiraIdentity = z.object({ site: z.string(), accountId: z.string(), displayName: z.string(), timeZone: z.string().nullable() }).strict();
export const SlackIdentity = z.object({ teamId: z.string(), teamName: z.string(), userId: z.string(), userName: z.string() }).strict();
export const CredentialIdentity = z.union([GitHubIdentity, JiraIdentity, SlackIdentity]);
export type CredentialIdentity = z.infer<typeof CredentialIdentity>;

export const CredentialView = z.object({
  id: z.string(),
  kind: CredentialKind,
  /** Whether a secret is stored under the id. */
  set: z.boolean(),
  /** Null for a secret under 16 characters, and for none. */
  last4: z.string().nullable(),
  source: z.enum(["store", "env", "file"]),
  /** The one host the secret is sent to. */
  host: z.string(),
  /** Null until a test or a first call filled it. */
  identity: CredentialIdentity.nullable(),
  /** Null for Jira, and before a test. */
  scopes: z.array(z.string()).nullable(),
  updatedAt: z.string().nullable(),
  problem: CredentialProblem.nullable(),
});
export type CredentialView = z.infer<typeof CredentialView>;

/** The answer of `POST /settings/credentials`: the view, and what storing it did when a person has to act on it. */
export const CredentialCreated = CredentialView.extend({ notice: z.string().optional() });
export type CredentialCreated = z.infer<typeof CredentialCreated>;

export const CredentialTest = z.discriminatedUnion("ok", [
  z.object({ ok: z.literal(true), identity: CredentialIdentity, scopes: z.array(z.string()).nullable(), expiresAt: z.string().nullable() }),
  z.object({ ok: z.literal(false), error: z.enum(CREDENTIAL_PROBLEMS), message: z.string() }),
]);
export type CredentialTest = z.infer<typeof CredentialTest>;

/** Printable, with no space inside: a token cannot carry a header of its own. The message never holds the value. */
const Secret = z
  .string()
  .transform((value) => value.trim())
  .pipe(z.string().min(1, "must not be empty").max(4096, "is too long").regex(/^[\x21-\x7e]+$/, "must be printable characters with no space"));
const Expiry = z.string().refine((value) => !Number.isNaN(Date.parse(value)), "must be an ISO date like 2027-01-31");

const GitHubBody = z.object({ kind: z.literal("github"), host: z.string(), token: Secret }).strict();
const JiraBody = z.object({ kind: z.literal("jira"), site: z.string(), email: z.email(), token: Secret, expiresAt: Expiry.nullable().optional(), cloudId: z.string().regex(/^[A-Za-z0-9-]{1,64}$/, "must be letters, digits and dashes").nullable().optional() }).strict();
const SlackBody = z.object({ kind: z.literal("slack"), userToken: Secret, appToken: Secret.nullable().optional(), botToken: Secret.nullable().optional() }).strict();

/** `POST /settings/credentials`. */
export const CredentialInput = z.discriminatedUnion("kind", [GitHubBody, JiraBody, SlackBody]);
export type CredentialInput = z.infer<typeof CredentialInput>;

/** `PUT /settings/credentials/{id}`: the same body. A secret left out is kept, unless the host changes: then it is cleared. */
export const CredentialReplace = z.discriminatedUnion("kind", [GitHubBody.partial({ token: true }), JiraBody.partial({ token: true }), SlackBody.partial({ userToken: true })]);
export type CredentialReplace = z.infer<typeof CredentialReplace>;

export const CapabilityArea = z.object({
  id: z.string(),
  enabled: z.boolean(),
  /** Jira sites by address, Slack workspaces by team id, GitHub accounts by credential id. */
  sites: z.array(z.string()).optional(),
  workspaces: z.array(z.string()).optional(),
  accounts: z.array(z.string()).optional(),
});
export type CapabilityArea = z.infer<typeof CapabilityArea>;

export const Capabilities = z.object({ version: z.string(), areas: z.array(CapabilityArea) });
export type Capabilities = z.infer<typeof Capabilities>;
