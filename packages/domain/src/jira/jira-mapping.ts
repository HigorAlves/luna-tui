// A settings/jira mapping (what `settings/jira.repos` held for a repository before RFC 0015 B9). While it waits for its repository's luna.yaml it is laid over the
// repository's policy as ever (`mappedJira`); once the file is imported it is moved into the project's own `jira` block (`jiraConfigOver`, the same rules on the raw
// block). Pure.
import type { JiraConfig, JiraRepoMapping } from "@hardness/contracts";

import { branchPatternProblem } from "./jira-link.ts";
import { DEFAULT_JIRA_BRANCH, DEFAULT_JIRA_COMMENTS, type JiraPolicy } from "@domain/projects/policy.ts";

/** How often an intake the settings alone ask for is read. */
const INTAKE_EVERY_SECS = 300;

/** The repository's block with a mapping that has not moved yet over it, field by field; a field the mapping leaves out stays the repository's. */
export function mappedJira(yaml: JiraPolicy | null, mapping: JiraRepoMapping | null): JiraPolicy | null {
  if (!mapping) return yaml;
  const base: JiraPolicy = yaml ?? { project: null, intake: null, on: {}, comments: DEFAULT_JIRA_COMMENTS, fields: {}, branch: DEFAULT_JIRA_BRANCH };
  const jql = mapping.intake?.jql.trim();
  const everySecs = mapping.intake?.everyMinutes ? mapping.intake.everyMinutes * 60 : (base.intake?.everySecs ?? INTAKE_EVERY_SECS);
  const branch = mapping.branch && !branchPatternProblem(mapping.branch) ? mapping.branch : base.branch;
  return {
    ...base,
    site: mapping.site,
    project: mapping.project,
    intake: mapping.intake === undefined ? base.intake : jql ? { jql, everySecs } : null,
    on: over(base.on, mapping.on, (status) => status.trim() !== ""),
    comments: mapping.comments ?? base.comments,
    fields: over(base.fields, mapping.fields, (fields) => Object.keys(fields).length > 0),
    branch,
  };
}

/** The mapping laid over a raw `jira` block, as `mappedJira` lays it over the policy: what the mapping leaves out stays the block's. */
export function jiraConfigOver(jira: JiraConfig | undefined, mapping: JiraRepoMapping): JiraConfig {
  const base: JiraConfig = jira ?? {};
  const out: JiraConfig = { ...base, site: mapping.site, project: mapping.project };
  if (mapping.intake !== undefined) {
    const jql = mapping.intake.jql.trim();
    if (!jql) delete out.intake;
    else {
      const every = mapping.intake.everyMinutes ? `${mapping.intake.everyMinutes}m` : base.intake?.every;
      out.intake = { jql, ...(every ? { every } : {}) };
    }
  }
  out.on = over(base.on, mapping.on, (status) => status.trim() !== "") as Record<string, string>;
  if (mapping.comments) out.comments = mapping.comments;
  out.fields = over(base.fields, mapping.fields, (fields) => Object.keys(fields).length > 0) as Record<string, Record<string, string>>;
  if (mapping.branch && !branchPatternProblem(mapping.branch)) out.branch = mapping.branch;
  return out;
}

/** `theirs` over `mine`, key by key; one that says nothing takes the key away. */
function over<T>(mine: Partial<Record<string, T>> | undefined, theirs: Partial<Record<string, T>> | undefined, says: (value: T) => boolean): Partial<Record<string, T>> {
  return Object.fromEntries(Object.entries({ ...mine, ...theirs }).filter((entry): entry is [string, T] => entry[1] !== undefined && says(entry[1])));
}
