// Projects and their settings (RFC 0015, B9; the notch program's projects-contract.md). A project is one GitHub repository: its id is the planner `project`
// entity's, one per repository. Its settings are what its luna.yaml held, kept by the machine and set from Luna; no host path and no secret is ever here.
import { z } from "zod";

export const PROJECT_SETTINGS_SOURCES = ["imported", "setup", "person", "none"] as const;
export const ProjectSettingsSource = z.enum(PROJECT_SETTINGS_SOURCES);
export type ProjectSettingsSource = z.infer<typeof ProjectSettingsSource>;

export const ProjectProblem = z.object({ code: z.string(), message: z.string() });
export type ProjectProblem = z.infer<typeof ProjectProblem>;

/** Luna's own data for a project (its choices for the sessions it starts), stored and never read by the machine: any JSON object up to 16 KB (bytes, UTF-8). */
export const ClientData = z.record(z.string(), z.unknown()).refine((value) => new TextEncoder().encode(JSON.stringify(value)).length <= 16_384, "is larger than 16 KB");

export const Project = z.object({
  id: z.uuid(),
  /** `github.com/owner/name`. */
  repo: z.string(),
  /** `owner/name`. */
  slug: z.string(),
  name: z.string(),
  prefix: z.string().nullable(),
  hue: z.number().nullable(),
  recipeId: z.string().nullable(),
  /** Off: the machine starts no new work for the project (no intake, no automatic run, no PR watch); its tickets stay. A person's own action still works. */
  active: z.boolean(),
  /** The project's own fields' rev (the planner entity's `seq`): the `If-Match` of `PATCH /projects/{id}`. */
  rev: z.number().int(),
  /** Never a path. `linked`: the machine has a checkout of it; `cloned`: that checkout is one the machine cloned or was linked to through the API. */
  checkout: z.object({ linked: z.boolean(), cloned: z.boolean() }),
  settings: z.object({ rev: z.number().int(), source: ProjectSettingsSource, importedAt: z.string().nullable() }),
  problems: z.array(ProjectProblem),
  /** Luna's own data (Addendum 1); null when none. */
  client: ClientData.nullable(),
});
export type Project = z.infer<typeof Project>;

/** `POST /projects`. */
export const NewProjectInput = z.strictObject({
  repo: z.string().regex(/^[\w.-]+\/[\w.-]+$/, "a repository like owner/name"),
  clone: z.boolean().optional(),
});
export type NewProjectInput = z.infer<typeof NewProjectInput>;

/** `PATCH /projects/{id}`. */
export const ProjectEditInput = z.strictObject({
  name: z.string().trim().min(1).max(200).optional(),
  prefix: z.string().trim().toUpperCase().regex(/^[A-Z][A-Z0-9]{0,9}$/, "must be 1 to 10 letters or digits, a letter first").optional(),
  hue: z.number().int().min(0).max(1000).optional(),
  recipeId: z.uuid().nullable().optional(),
  active: z.boolean().optional(),
  client: ClientData.nullable().optional(),
});
export type ProjectEditInput = z.infer<typeof ProjectEditInput>;

export const SettingsIssue = z.object({ path: z.array(z.string()), message: z.string() });
export type SettingsIssue = z.infer<typeof SettingsIssue>;

/** `GET /projects/{id}/settings`. `values` and `effective` use LunaConfig's keys (snake_case, as luna.yaml). */
export const ProjectSettingsView = z.object({
  rev: z.number().int(),
  source: ProjectSettingsSource,
  importedAt: z.string().nullable(),
  values: z.record(z.string(), z.unknown()),
  /** The defaults with `values` over them, `sandbox` held within the machine's policy. */
  effective: z.record(z.string(), z.unknown()),
  /** Each secret the settings name or the machine holds for the project; never a value. */
  secrets: z.array(z.object({ name: z.string(), set: z.boolean() })),
});
export type ProjectSettingsView = z.infer<typeof ProjectSettingsView>;

/** `POST /projects/{id}/settings/check`. */
export const SettingsCheckInput = z.strictObject({ values: z.record(z.string(), z.unknown()) });
export const SettingsCheckResult = z.object({ ok: z.boolean(), issues: z.array(SettingsIssue) });
export type SettingsCheckResult = z.infer<typeof SettingsCheckResult>;

/** `PUT /projects/{id}/secrets/{NAME}`: write-only. Printable, at least 8 characters, at most 64 KB. */
export const SecretValueInput = z.strictObject({ value: z.string().min(8, "must be at least 8 characters").max(65_536, "is too long") });
