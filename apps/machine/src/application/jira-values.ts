// The `values` of `settings/jira` as `GET` and `PATCH /settings/jira` take them. A PATCH's part is a JSON merge patch over what is stored, at every depth: null
// takes a repository or a member away, `{}` leaves an object as it is, and what is not named stays. The whole is held to the schema once merged. An empty string
// is a value (off), which is another thing than null (luna.yaml's again). `jiraValues` is the `AreaValues` that `Settings.define("jira", …)` takes.
import { JIRA_SETTINGS_DEFAULTS, JiraRepoMapping, JiraSettings } from "@hardness/contracts";
import { z } from "zod";

import { mergePatch } from "../domain/json-merge-patch.ts";

/** An area as a rev holds it. */
export interface AreaSettings {
  rev: number;
  values: Record<string, unknown>;
}

const isObject = (value: unknown): value is Record<string, unknown> => typeof value === "object" && value !== null && !Array.isArray(value);

const refuse = (message: string): never => {
  throw new z.ZodError([{ code: "custom", path: ["repos"], message, input: undefined }]);
};

/** The patch with each repository under the name that is stored: GitHub's names are one in any case. One that the patch names twice is refused. */
function underStoredNames(stored: Record<string, unknown>, patch: unknown): unknown {
  if (!isObject(patch) || !isObject(patch.repos)) return patch;
  const names = new Map(Object.keys(isObject(stored.repos) ? stored.repos : {}).map((name) => [name.toLowerCase(), name]));
  const repos = new Map<string, unknown>();
  for (const [name, value] of Object.entries(patch.repos)) {
    const under = names.get(name.toLowerCase()) ?? name;
    names.set(name.toLowerCase(), under);
    if (repos.has(under)) refuse(`${name.slice(0, 200)} is named twice`);
    repos.set(under, value);
  }
  return Object.fromEntries(Object.entries(patch).map(([key, value]) => [key, key === "repos" ? Object.fromEntries(repos) : value]));
}

/** What is stored with a patch over it, whole and valid; throws a ZodError on one that does not fit, with nothing changed. */
export function mergeJiraValues(stored: Record<string, unknown>, patch: unknown): JiraSettings {
  return JiraSettings.parse(mergePatch(stored, underStoredNames(stored, patch)));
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
