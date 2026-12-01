// A repository's Jira block with `settings/jira.repos` over it (RFC 0015). Pure.
import type { JiraRepoMapping } from "@hardness/contracts";

import { branchPatternProblem } from "./jira-link.ts";
import { DEFAULT_JIRA_BRANCH, DEFAULT_JIRA_COMMENTS, type JiraPolicy } from "./policy.ts";

/** How often an intake the settings alone ask for is read. */
const INTAKE_EVERY_SECS = 300;

/** luna.yaml's block with the mapping's fields over it; a field the mapping leaves out stays luna.yaml's. */
export function mappedJira(yaml: JiraPolicy | null, mapping: JiraRepoMapping | null): JiraPolicy | null {
  if (!mapping) return yaml;
  const base: JiraPolicy = yaml ?? { project: null, intake: null, on: {}, comments: DEFAULT_JIRA_COMMENTS, fields: {}, branch: DEFAULT_JIRA_BRANCH };
  const jql = mapping.intake?.jql.trim();
  const everySecs = mapping.intake?.everyMinutes ? mapping.intake.everyMinutes * 60 : (base.intake?.everySecs ?? INTAKE_EVERY_SECS);
  const branch = mapping.branch && !branchPatternProblem(mapping.branch) ? mapping.branch : base.branch;
  return {
    ...base,
    project: mapping.project,
    intake: mapping.intake === undefined ? base.intake : jql ? { jql, everySecs } : null,
    on: over(base.on, mapping.on, (status) => status.trim() !== ""),
    comments: mapping.comments ?? base.comments,
    fields: over(base.fields, mapping.fields, (fields) => Object.keys(fields).length > 0),
    branch,
  };
}

/** `theirs` over `mine`, key by key; one that says nothing takes the key away. */
function over<T>(mine: Partial<Record<string, T>>, theirs: Partial<Record<string, T>> | undefined, says: (value: T) => boolean): Partial<Record<string, T>> {
  return Object.fromEntries(Object.entries({ ...mine, ...theirs }).filter((entry): entry is [string, T] => entry[1] !== undefined && says(entry[1])));
}
