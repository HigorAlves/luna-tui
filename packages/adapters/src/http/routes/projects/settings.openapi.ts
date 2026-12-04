// OpenAPI route definitions of the settings, the credentials and the capabilities (RFC 0015). No response schema here can carry a secret.
import { AreaSettings, Capabilities, CredentialIdentity, CredentialInput, CredentialReplace, CredentialTest, CredentialView } from "@hardness/contracts";
import { createRoute, z } from "@hono/zod-openapi";

import { errorResponses, jsonBody, jsonContent } from "../../openapi/schemas.ts";

const TAGS = ["Settings"];

export const AreaSettingsSchema = z.object(AreaSettings.shape).openapi("AreaSettings");
export const CredentialSchema = z.object(CredentialView.shape).extend({
  identity: z.union(CredentialIdentity.options).nullable().openapi({ description: "GitHub `{ id, login }`, Jira `{ site, accountId, displayName, timeZone }`, Slack `{ teamId, teamName, userId, userName }`; null until a test or a first call fills it" }),
  last4: z.string().nullable().openapi({ description: "The secret's last four characters; null for one under 16 characters, and for none", example: "x9Qa" }),
}).openapi("Credential");
export const CredentialTestSchema = z.discriminatedUnion("ok", [CredentialTest.options[0], CredentialTest.options[1]]).openapi("CredentialTest");
export const CapabilitiesSchema = z.object(Capabilities.shape).openapi("Capabilities");

const AreaParams = z.object({ area: z.string().openapi({ param: { name: "area", in: "path" }, example: "github", description: "`github`, `jira`, `slack`, `tickets`, `planner`, `budgets` or `inbox`" }) });
const IdParams = z.object({ id: z.string().openapi({ param: { name: "id", in: "path" }, example: "b933eac0-7593-4564-ac9b-906df1577792", description: "The credential's id: minted by the server, or a fixed one of the environment (`env-github`)" }) });
export const SettingsPatch = z.object({ enabled: z.boolean().optional(), values: z.record(z.string(), z.unknown()).optional() }).strict().openapi("SettingsPatch");

export const getSettingsRoute = createRoute({
  operationId: "getSettings",
  method: "get",
  path: "/settings/{area}",
  tags: TAGS,
  summary: "One area's settings",
  description: "`rev` goes up by one on each change, of the switch or of the values, and is 0 while nothing was written; send the one that was read as `If-Match`. `enabled` says whether the area's loops and automatic writes run; a write from a person's click does not need it. `decided` is false while neither a PATCH of `enabled` nor a boot that found the environment's credential decided it: the area is off then, and a later boot may turn it on. `rev` does not say that: values may be written to an undecided area.",
  request: { params: AreaParams },
  responses: { 200: jsonContent(AreaSettingsSchema, "The area"), ...errorResponses(404) },
});

export const patchSettingsRoute = createRoute({
  operationId: "patchSettings",
  method: "patch",
  path: "/settings/{area}",
  tags: TAGS,
  summary: "Change one area's settings",
  description: "`If-Match: <rev>` (a bare number) is required: 428 `precondition_required` without it, 409 `stale_rev` with the area as it is now (`current`) when it changed since. The answer comes once the area's loops have started or stopped. `settings/machine` answers a value that does not validate as 422 `invalid` with `issues` (`path`, `message`), floors included.",
  request: { params: AreaParams, headers: z.object({ "if-match": z.string().optional().openapi({ example: "4" }) }), ...jsonBody(SettingsPatch) },
  responses: { 200: jsonContent(AreaSettingsSchema, "The area after the change"), ...errorResponses(400, 404, 409, 422, 428) },
});

export const listCredentialsRoute = createRoute({
  operationId: "listCredentials",
  method: "get",
  path: "/settings/credentials",
  tags: TAGS,
  summary: "The GitHub, Jira and Slack credentials",
  description: "Never a secret. The stored ones first (the one used first is the first of its kind), then the environment's, then a legacy file's. 401 `token_required` on a machine with no API token.",
  responses: { 200: jsonContent(z.object({ credentials: z.array(CredentialSchema) }), "Every credential"), ...errorResponses() },
});

export const createCredentialRoute = createRoute({
  operationId: "createCredential",
  method: "post",
  path: "/settings/credentials",
  tags: TAGS,
  summary: "Store a credential",
  description: "The server mints the id. A GitHub host other than github.com, and a Jira site that is not an https address, is 400 `unsupported_host`. It is used at once, with no restart. The environment's GitHub account (`env-github`) stays beside the stored ones; with more than one account and none chosen for a repository or its owner, a write to it is 409 `no_account` until a person chooses one (`GET /github/accounts`), and `notice` says so.",
  request: jsonBody(CredentialInput),
  responses: { 201: jsonContent(CredentialSchema.extend({ notice: z.string().optional().openapi({ description: "What storing it did, for the person to read: there is more than one GitHub account now" }) }), "The credential, without its secret"), ...errorResponses(400) },
});

export const replaceCredentialRoute = createRoute({
  operationId: "replaceCredential",
  method: "put",
  path: "/settings/credentials/{id}",
  tags: TAGS,
  summary: "Replace a credential's secret",
  description: "The same body as the POST; a secret left out is kept. A host that changes with no new secret clears the secret. A PUT on a fixed id stores the credential under that id. 400 `kind_mismatch` for another kind.",
  request: { params: IdParams, ...jsonBody(CredentialReplace) },
  responses: { 200: jsonContent(CredentialSchema, "The credential, without its secret"), ...errorResponses(400, 404) },
});

export const deleteCredentialRoute = createRoute({
  operationId: "deleteCredential",
  method: "delete",
  path: "/settings/credentials/{id}",
  tags: TAGS,
  summary: "Delete a credential",
  description: "It leaves a tombstone: neither the environment nor a legacy file takes its place.",
  request: { params: IdParams },
  responses: { 204: { description: "Deleted" }, ...errorResponses(404) },
});

export const testCredentialRoute = createRoute({
  operationId: "testCredential",
  method: "post",
  path: "/settings/credentials/{id}/test",
  tags: TAGS,
  summary: "Ask the service whether a credential works",
  description: "The secret is sent to its own host, over https, and through no redirect. 200 with `ok: false` when the service refused it or was not reached; 409 `identity_taken` when another credential of the kind has this identity, 409 `no_secret` when nothing is stored.",
  request: { params: IdParams },
  responses: { 200: jsonContent(CredentialTestSchema, "What the service said"), ...errorResponses(404, 409) },
});

export const capabilitiesRoute = createRoute({
  operationId: "getCapabilities",
  method: "get",
  path: "/capabilities",
  tags: TAGS,
  summary: "What this backend has and which areas are on",
  description: "Jira sites are named by their address, Slack workspaces by their team id and GitHub accounts by their credential's id.",
  responses: { 200: jsonContent(CapabilitiesSchema, "The version and the areas"), ...errorResponses() },
});
