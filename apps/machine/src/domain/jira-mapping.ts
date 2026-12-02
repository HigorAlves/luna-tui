// A settings/jira mapping (what `settings/jira.repos` held for a repository before RFC 0015 B9) laid over the repository's own `jira` block, field by
// field, as it was read before: what the mapping leaves out stays the repository's, an empty value turns a state, its fields or the intake off. Used once, to
// move the mapping into the project's settings. Pure.
import type { JiraConfig, JiraRepoMapping } from "@hardness/contracts";

import { branchPatternProblem } from "./jira-link.ts";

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
  out.on = over(base.on, mapping.on, (status) => status.trim() !== "");
  if (mapping.comments) out.comments = mapping.comments;
  out.fields = over(base.fields, mapping.fields, (fields) => Object.keys(fields).length > 0);
  if (mapping.branch && !branchPatternProblem(mapping.branch)) out.branch = mapping.branch;
  return out;
}

/** `theirs` over `mine`, key by key; one that says nothing takes the key away. */
function over<T>(mine: Record<string, T> | undefined, theirs: Partial<Record<string, T>> | undefined, says: (value: T) => boolean): Record<string, T> {
  return Object.fromEntries(Object.entries({ ...mine, ...theirs }).filter((entry): entry is [string, T] => entry[1] !== undefined && says(entry[1])));
}
