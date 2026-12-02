// The `values` of `settings/jira` as `GET` and `PATCH /settings/jira` take them. A PATCH's part is a JSON merge patch over what is stored, at every depth: null
// takes a member away, `{}` leaves an object as it is, and what is not named stays. The whole is held to the schema once merged. A repository's own Jira is
// its project's settings (RFC 0015, B9): `repos` is no longer taken, and what an older machine stored under it is moved at boot (`jira-repos-move.ts`).
// `jiraValues` is the `AreaValues` that `Settings.define("jira", …)` takes.
import { JIRA_SETTINGS_DEFAULTS, JiraSettings } from "@hardness/contracts";

import { mergePatch } from "../domain/json-merge-patch.ts";

/** An area as a rev holds it. */
export interface AreaSettings {
  rev: number;
  values: Record<string, unknown>;
}

/** What is stored, without what an older machine kept under `repos` (moved at boot). */
const withoutRepos = (stored: Record<string, unknown>): Record<string, unknown> => Object.fromEntries(Object.entries(stored).filter(([key]) => key !== "repos"));

/** What is stored with a patch over it, whole and valid; throws a ZodError on one that does not fit, with nothing changed. */
export function mergeJiraValues(stored: Record<string, unknown>, patch: unknown): JiraSettings {
  return JiraSettings.parse(mergePatch(withoutRepos(stored), patch));
}

/** What is stored with the defaults. A value an older machine stored that does not fit any more is left out, the rest is read. */
export function readJiraValues(stored: Record<string, unknown>): JiraSettings {
  const part = <K extends "incidents" | "actionItems">(key: K): JiraSettings[K] => {
    const read = JiraSettings.shape[key].safeParse(stored[key]);
    return (read.success ? read.data : JIRA_SETTINGS_DEFAULTS[key]) as JiraSettings[K];
  };
  return { incidents: part("incidents"), actionItems: part("actionItems") };
}

export const jiraValues = { patch: mergeJiraValues, read: readJiraValues };
