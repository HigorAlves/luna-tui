// Settings, credentials and capabilities. What a credential holds never leaves through here: the service answers views only.
import { type Capabilities, type CapabilityArea, SETTINGS_AREAS, SettingsArea } from "@hardness/contracts";
import type { Context, MiddlewareHandler } from "hono";
import { ZodError } from "zod";

import { CredentialKindError, IdentityTakenError, NoCredential, NoSecretError, type ServiceCredentials } from "../../../application/service-credentials.ts";
import { type Settings, StaleRevError } from "../../../application/settings.ts";
import { UnsupportedHostError } from "../../../domain/credential-host.ts";
import type { Area } from "../area.ts";
import { createOpenApiRouter } from "../openapi/router.ts";
import { BadRequest, fail } from "./kit.ts";
import { capabilitiesRoute, createCredentialRoute, deleteCredentialRoute, getSettingsRoute, listCredentialsRoute, patchSettingsRoute, replaceCredentialRoute, testCredentialRoute } from "./settings.openapi.ts";

export interface SettingsRoutesDeps {
  settings: Settings;
  credentials: ServiceCredentials;
  /** Whether the API asks for a token. Without one, anything on this computer could replace a credential, so those routes are closed. */
  tokenConfigured: boolean;
}

/** The rev an `If-Match` names: null when there is none; anything but a bare number is refused. */
function revOf(header: string | undefined): number | null {
  if (header === undefined) return null;
  if (!/^\d{1,9}$/.test(header.trim())) throw new BadRequest("If-Match must be the rev, as a bare number");
  return Number(header);
}

export function settingsRoutes({ settings, credentials, tokenConfigured }: SettingsRoutesDeps) {
  const app = createOpenApiRouter();
  const door: MiddlewareHandler = async (c, next) => {
    c.header("Cache-Control", "no-store");
    if (!tokenConfigured) return fail(c, 401, "token_required", "credentials need a machine with an API token: set MACHINE_API_TOKEN, or put one in ~/.config/hardness/machine-api-token");
    await next();
  };
  app.use("/settings/credentials", door);
  app.use("/settings/credentials/*", door);

  // The credentials come before `/settings/{area}`, which would take their path.
  app.openapi(listCredentialsRoute, (c) => c.json({ credentials: credentials.list() }, 200));
  app.openapi(createCredentialRoute, async (c) => {
    const made = await credentials.create(c.req.valid("json"));
    const accounts = made.kind === "github" ? credentials.active("github").length : 1;
    return c.json({ ...made, ...(accounts > 1 ? { notice: `there are ${accounts} GitHub accounts now: until an account is chosen for a repository or its owner, what would be written to it is refused (no_account); choose one under GET /github/accounts` } : {}) }, 201);
  });
  app.openapi(replaceCredentialRoute, async (c) => c.json(await credentials.replace(c.req.valid("param").id, c.req.valid("json")), 200));
  app.openapi(deleteCredentialRoute, async (c) => {
    await credentials.remove(c.req.valid("param").id);
    return c.body(null, 204);
  });
  app.openapi(testCredentialRoute, async (c) => c.json(await credentials.test(c.req.valid("param").id), 200));

  app.openapi(getSettingsRoute, (c) => {
    const area = SettingsArea.safeParse(c.req.valid("param").area);
    if (!area.success) return fail(c, 404, "not_found", "no settings area by that name");
    return c.json(settings.get(area.data), 200);
  });
  app.openapi(patchSettingsRoute, async (c) => {
    const area = SettingsArea.safeParse(c.req.valid("param").area);
    if (!area.success) return fail(c, 404, "not_found", "no settings area by that name");
    const rev = revOf(c.req.header("if-match"));
    if (rev === null) return fail(c, 428, "precondition_required", "send the rev the change was made on: If-Match: <rev>");
    return c.json(await settings.patch(area.data, rev, c.req.valid("json")), 200);
  });
  return app;
}

/** What is wrong with a credential's body, in the schema's own words: a value is never there, and neither is the name of a field it does not know, which a
 *  client could have put a secret in. */
function bodyProblem(error: ZodError): string {
  return error.issues.map((issue) => (issue.code === "unrecognized_keys" ? "a field this kind does not have" : `${issue.path.map(String).join(".") || "body"}: ${issue.message}`)).join("; ");
}

/** The area's own errors. A refusal names what is wrong and never the value. */
export function settingsErrors(error: Error, c: Context): Response | null {
  if (error instanceof ZodError && c.req.path.startsWith("/settings/credentials")) return fail(c, 400, "invalid_request", bodyProblem(error));
  // The machine-wide values: every issue with its path, as a project's settings answer them.
  if (error instanceof ZodError && c.req.path === "/settings/machine") return fail(c, 422, "invalid", "the machine-wide values do not validate", { issues: error.issues.map((issue) => ({ path: issue.path.map(String), message: issue.message })) });
  if (error instanceof StaleRevError) return fail(c, 409, "stale_rev", error.message, { current: error.current });
  if (error instanceof UnsupportedHostError) return fail(c, 400, "unsupported_host", error.message);
  if (error instanceof CredentialKindError) return fail(c, 400, "kind_mismatch", error.message);
  if (error instanceof NoCredential) return fail(c, 404, "not_found", error.message);
  if (error instanceof NoSecretError) return fail(c, 409, "no_secret", error.message);
  if (error instanceof IdentityTakenError) return fail(c, 409, "identity_taken", error.message);
  return null;
}

export interface CapabilitiesDeps {
  version: string;
  settings: Pick<Settings, "enabled">;
  credentials: Pick<ServiceCredentials, "active">;
  /** Every area, read on each request. */
  areas: () => readonly Area[];
}

/** The settings' areas with what is configured of each; an area's own entry is laid over the one of its id. */
export async function capabilitiesOf({ version, settings, credentials, areas }: CapabilitiesDeps): Promise<Capabilities> {
  const found = new Map<string, CapabilityArea>(SETTINGS_AREAS.map((id) => [id, { id, enabled: settings.enabled(id) }]));
  const known = <T>(values: Array<T | null | undefined>): T[] => [...new Set(values.filter((value): value is T => value !== null && value !== undefined))];
  found.set("github", { ...found.get("github")!, accounts: credentials.active("github").map((c) => c.id) });
  found.set("jira", { ...found.get("jira")!, sites: known(credentials.active("jira").map((c) => c.site)) });
  found.set("slack", { ...found.get("slack")!, workspaces: known(credentials.active("slack").map((c) => (c.identity && "teamId" in c.identity ? c.identity.teamId : null))) });
  for (const area of areas()) {
    const own = await area.capabilities?.();
    if (own) found.set(own.id, { ...found.get(own.id), ...own });
  }
  return { version, areas: [...found.values()] };
}

export function capabilitiesRoutes(deps: CapabilitiesDeps) {
  const app = createOpenApiRouter();
  app.openapi(capabilitiesRoute, async (c) => c.json(await capabilitiesOf(deps), 200));
  return app;
}
