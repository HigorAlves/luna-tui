// The projects area (RFC 0015, B9): its routes over `Projects`, and how its refusals are answered.
import type { Context } from "hono";

import { NoConfigFileError, StaleSettingsError } from "../../../application/project-settings.ts";
import { type Projects, SettingsInvalidError } from "../../../application/projects.ts";
import { PolicyParseError } from "../../../domain/policy.ts";
import { StaleSeqError } from "../../../domain/field-seq.ts";
import { createOpenApiRouter } from "../openapi/router.ts";
import { fail } from "./kit.ts";
import { refusalAnswer, requireIfMatch, requireKey } from "./preconditions.ts";
import { checkProjectSettingsRoute, createProjectRoute, deleteProjectSecretRoute, editProjectRoute, getProjectRoute, getProjectSettingsRoute, importProjectSettingsRoute, listProjectsRoute, patchProjectSettingsRoute, putProjectSecretRoute, resetProjectSettingsRoute } from "./projects.openapi.ts";

export function projectsRoutes(projects: Projects) {
  const app = createOpenApiRouter();
  app.openapi(listProjectsRoute, async (c) => c.json({ projects: await projects.list() }, 200));
  app.openapi(createProjectRoute, async (c) => {
    await requireKey(c);
    return c.json(await projects.add(c.req.valid("json")), 201);
  });
  app.openapi(getProjectRoute, async (c) => c.json(await projects.get(c.req.valid("param").id), 200));
  app.openapi(editProjectRoute, async (c) => {
    const { id } = c.req.valid("param");
    const rev = requireIfMatch(c);
    try {
      return c.json(await projects.edit(id, c.req.valid("json"), rev), 200);
    } catch (error) {
      if (error instanceof StaleSeqError) return fail(c, 409, "stale_rev", `the project changed since you read it (${error.message})`, { current: await projects.get(id) });
      throw error;
    }
  });
  app.openapi(getProjectSettingsRoute, async (c) => c.json(await projects.settingsOf(c.req.valid("param").id), 200));
  app.openapi(patchProjectSettingsRoute, async (c) => {
    const { id } = c.req.valid("param");
    const rev = requireIfMatch(c);
    try {
      return c.json(await projects.patchSettings(id, c.req.valid("json"), rev), 200);
    } catch (error) {
      if (error instanceof StaleSettingsError) return fail(c, 409, "stale_rev", error.message, { current: await projects.settingsOf(id) });
      throw error;
    }
  });
  app.openapi(checkProjectSettingsRoute, async (c) => c.json(await projects.check(c.req.valid("param").id, c.req.valid("json").values), 200));
  app.openapi(importProjectSettingsRoute, async (c) => c.json(await projects.importFile(c.req.valid("param").id), 200));
  app.openapi(resetProjectSettingsRoute, async (c) => c.json(await projects.reset(c.req.valid("param").id), 200));
  app.openapi(putProjectSecretRoute, async (c) => {
    const { id, name } = c.req.valid("param");
    await projects.putSecret(id, name, c.req.valid("json").value);
    return c.body(null, 204);
  });
  app.openapi(deleteProjectSecretRoute, async (c) => {
    const { id, name } = c.req.valid("param");
    await projects.removeSecret(id, name);
    return c.body(null, 204);
  });
  return app;
}

/** The area's own errors; a refusal of the planner or of a precondition is the app's. */
export function projectsErrors(error: Error, c: Context): Response | null {
  if (error instanceof SettingsInvalidError) return fail(c, 422, "invalid", error.message, { issues: error.issues });
  if (error instanceof PolicyParseError) return fail(c, 422, "invalid", error.message, { issues: [{ path: [], message: error.message }] });
  if (error instanceof NoConfigFileError) return fail(c, 404, "no_file", error.message);
  if (error instanceof StaleSettingsError) return fail(c, 409, "stale_rev", error.message);
  return refusalAnswer(error, c);
}
