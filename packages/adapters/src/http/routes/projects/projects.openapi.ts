// OpenAPI route definitions of the projects area (RFC 0015, B9): a project is one GitHub repository; its settings are what its luna.yaml held, kept by the
// machine. No answer carries a host path or a secret.
import { NewProjectInput, Project, ProjectEditInput, ProjectSettingsView, SecretValueInput, SettingsCheckInput, SettingsCheckResult, SettingsIssue } from "@hardness/contracts";
import { createRoute, z } from "@hono/zod-openapi";

import { errorResponses, jsonBody, jsonContent } from "../../openapi/schemas.ts";
import { KeyHeader, RevHeader } from "../preconditions.ts";

const TAGS = ["Projects"];

export const ProjectSchema = z.object(Project.shape).openapi("Project");
export const ProjectSettingsSchema = z.object(ProjectSettingsView.shape).openapi("ProjectSettings");
export const SettingsIssueSchema = z.object(SettingsIssue.shape).openapi("SettingsIssue");
const CheckResultSchema = z.object({ ...SettingsCheckResult.shape, issues: z.array(SettingsIssueSchema) }).openapi("ProjectSettingsCheck");
const IdParams = z.object({ id: z.string().openapi({ param: { name: "id", in: "path" }, example: "b933eac0-7593-4564-ac9b-906df1577792", description: "The project's id: its planner project's" }) });
const SecretParams = IdParams.extend({ name: z.string().openapi({ param: { name: "name", in: "path" }, example: "NPM_TOKEN", description: "The secret's name, as the settings name it" }) });
const MergePatch = z.record(z.string(), z.unknown()).openapi("ProjectSettingsPatch", { description: "An RFC 7396 merge patch over `values`: null takes a key away, an object is merged member by member, anything else takes the place of what was there" });

export const listProjectsRoute = createRoute({
  operationId: "listProjects",
  method: "get",
  path: "/projects",
  tags: TAGS,
  summary: "Every project",
  description: "Every repository the machine knows: its repository map, the checkouts linked or cloned through the API, the repositories with settings, and the planner's projects of a repository. Each has one planner project, made the first time it is listed. A repository seen for the first time has its luna.yaml imported once (`settings.source: imported`).",
  responses: { 200: jsonContent(z.object({ projects: z.array(ProjectSchema) }), "The projects, by repository"), ...errorResponses() },
});

export const createProjectRoute = createRoute({
  operationId: "createProject",
  method: "post",
  path: "/projects",
  tags: TAGS,
  summary: "Link or clone a repository",
  description: "`repo` is `owner/name` on github.com. With `clone: true` and no checkout on the machine, a clone into the repositories folder starts (`POST /github/clone`'s); the project is answered at once. A repository that has a project answers that one. `Idempotency-Key` is required (428 without it) and really replays: a retry answers what the first request answered and starts no second clone; the key with another body is 409 `idempotency_conflict`. A clone that cannot start is 409 `clone_refused` (no path in the message), and the key may be used again. A clone already under way is a success.",
  request: { headers: KeyHeader, ...jsonBody(NewProjectInput) },
  responses: { 201: jsonContent(ProjectSchema, "The project"), ...errorResponses(400, 409, 428) },
});

export const getProjectRoute = createRoute({
  operationId: "getProject",
  method: "get",
  path: "/projects/{id}",
  tags: TAGS,
  summary: "One project",
  request: { params: IdParams },
  responses: { 200: jsonContent(ProjectSchema, "The project"), ...errorResponses(404) },
});

export const editProjectRoute = createRoute({
  operationId: "editProject",
  method: "patch",
  path: "/projects/{id}",
  tags: TAGS,
  summary: "Change a project's own fields",
  description: "Its name, prefix, hue, recipe, `active` and Luna's own `client` data (never read by the machine). `If-Match: <rev>` (the project's `rev`) is required: 428 without it, 409 `stale_rev` with `current` when a field it names changed since. 409 `prefix_taken` for a prefix another live project has. `active: false` turns the project off: the machine starts no new work for it (no Jira or GitHub intake, no held card released, no PR watch). Its tickets stay, and a person's own actions still work.",
  request: { params: IdParams, headers: RevHeader, ...jsonBody(ProjectEditInput) },
  responses: { 200: jsonContent(ProjectSchema, "The project"), ...errorResponses(400, 404, 409, 428) },
});

export const getProjectSettingsRoute = createRoute({
  operationId: "getProjectSettings",
  method: "get",
  path: "/projects/{id}/settings",
  tags: TAGS,
  summary: "A project's settings",
  description: "`values` as stored (LunaConfig's keys, snake_case as in luna.yaml), `effective` the defaults with them laid over and `sandbox` held within the machine's policy, `source` where they came from (`none`: nothing is stored, the defaults run), and each secret by name with whether it is set. A secret's value is never answered.",
  request: { params: IdParams },
  responses: { 200: jsonContent(ProjectSettingsSchema, "The settings"), ...errorResponses(404) },
});

export const patchProjectSettingsRoute = createRoute({
  operationId: "patchProjectSettings",
  method: "patch",
  path: "/projects/{id}/settings",
  tags: TAGS,
  summary: "Change a project's settings",
  description: "An RFC 7396 merge patch over `values`. `If-Match: <settings rev>` is required (0 while nothing is stored): 428 without it, 409 `stale_rev` with `current` (the settings as they are) when they changed since. 422 `invalid` with every `issues` entry (`path`, `message`) when the result does not validate, a key the settings do not know included; nothing is saved then. Applied at the project's next stage, with no restart.",
  request: { params: IdParams, headers: RevHeader, ...jsonBody(MergePatch) },
  responses: { 200: jsonContent(ProjectSettingsSchema, "The settings after the change"), ...errorResponses(400, 404, 409, 422, 428) },
});

export const checkProjectSettingsRoute = createRoute({
  operationId: "checkProjectSettings",
  method: "post",
  path: "/projects/{id}/settings/check",
  tags: TAGS,
  summary: "Check settings without saving them",
  description: "The whole `values` as they would be saved; nothing is written.",
  request: { params: IdParams, ...jsonBody(SettingsCheckInput) },
  responses: { 200: jsonContent(CheckResultSchema, "Whether they validate, and every issue"), ...errorResponses(400, 404) },
});

export const importProjectSettingsRoute = createRoute({
  operationId: "importProjectSettings",
  method: "post",
  path: "/projects/{id}/settings/import",
  tags: TAGS,
  summary: "Import the repository's luna.yaml again",
  description: "Reads the luna.yaml of the machine's checkout and saves it as the settings (`source: imported`), whatever they were. 404 `no_file` when the checkout has none, or there is no checkout; 422 `invalid` when the file does not validate.",
  request: { params: IdParams },
  responses: { 200: jsonContent(ProjectSettingsSchema, "The settings"), ...errorResponses(404, 422) },
});

export const resetProjectSettingsRoute = createRoute({
  operationId: "resetProjectSettings",
  method: "post",
  path: "/projects/{id}/settings/reset",
  tags: TAGS,
  summary: "Reset a project's settings to the defaults",
  description: "`values` becomes `{}`.",
  request: { params: IdParams },
  responses: { 200: jsonContent(ProjectSettingsSchema, "The settings"), ...errorResponses(404) },
});

export const putProjectSecretRoute = createRoute({
  operationId: "putProjectSecret",
  method: "put",
  path: "/projects/{id}/secrets/{name}",
  tags: TAGS,
  summary: "Set a project's secret",
  description: "Write-only: kept in the machine's credential store, given to the project's stages that name it, never answered, logged or put in an event.",
  request: { params: SecretParams, ...jsonBody(SecretValueInput) },
  responses: { 204: { description: "Stored" }, ...errorResponses(400, 404) },
});

export const deleteProjectSecretRoute = createRoute({
  operationId: "deleteProjectSecret",
  method: "delete",
  path: "/projects/{id}/secrets/{name}",
  tags: TAGS,
  summary: "Take a project's secret away",
  request: { params: SecretParams },
  responses: { 204: { description: "Gone, or never there" }, ...errorResponses(400, 404) },
});
