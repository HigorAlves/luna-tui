// The `values` of `settings/jira` as `GET` and `PATCH /settings/jira` take them. A PATCH's part is a JSON merge patch over what is stored, at every depth: null
// takes a member away, `{}` leaves an object as it is, and what is not named stays. The whole is held to the schema once merged. A repository's own Jira is
// its project's settings (RFC 0015, B9): a PATCH takes no `repos`; what an older machine stored there is kept, shown and read until it has moved into its project
// (`jira-repos-move.ts`). `jiraValues` is the `AreaValues` that `Settings.define("jira", …)` takes.
import { JIRA_SETTINGS_DEFAULTS, JiraRepoMapping, JiraSettings } from "@hardness/contracts";
import { z } from "zod";

import { mergePatch } from "../domain/json-merge-patch.ts";

/** An area as a rev holds it. */
export interface AreaSettings {
  rev: number;
  values: Record<string, unknown>;
}

const isObject = (value: unknown): value is Record<string, unknown> => typeof value === "object" && value !== null && !Array.isArray(value);

/** What is stored with a patch over it, whole and valid; throws a ZodError on one that does not fit, or that names `repos`, with nothing changed. */
export function mergeJiraValues(stored: Record<string, unknown>, patch: unknown): JiraSettings {
  if (isObject(patch) && "repos" in patch) throw new z.ZodRealError([{ code: "custom", path: ["repos"], message: "a repository's Jira is its project's settings: PATCH /projects/{id}/settings", input: undefined }]);
  return JiraSettings.parse(mergePatch(stored, patch));
}

/** What is stored with the defaults. A value an older machine stored that does not fit any more is left out, the rest is read. */
export function readJiraValues(stored: Record<string, unknown>): JiraSettings {
  const whole = JiraSettings.safeParse(stored);
  if (whole.success) return whole.data;
  const repos = Object.entries(isObject(stored.repos) ? stored.repos : {}).flatMap(([repo, value]) => {
    const read = JiraSettings.shape.repos.safeParse({ [repo]: value });
    return read.success ? Object.entries(read.data) : [];
  });
  const part = <K extends "incidents" | "actionItems">(key: K): JiraSettings[K] => {
    const read = JiraSettings.shape[key].safeParse(stored[key]);
    return (read.success ? read.data : JIRA_SETTINGS_DEFAULTS[key]) as JiraSettings[K];
  };
  return { repos: Object.fromEntries(repos) as Record<string, JiraRepoMapping>, incidents: part("incidents"), actionItems: part("actionItems") };
}

export const jiraValues = { patch: mergeJiraValues, read: readJiraValues };
