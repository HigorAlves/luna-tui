// Policies for tests with what `settings/jira.repos` used to map laid over each repository's jira block, as a project's settings now hold it (RFC 0015, B9).
import { JiraConfig, type JiraRepoMapping } from "@hardness/contracts";

import { jiraConfigOver } from "../domain/jira-mapping.ts";
import { jiraPolicyOf } from "../domain/luna-config.ts";
import type { JiraPolicy, Policy } from "../domain/policy.ts";

/** A policy's jira block back as the settings' raw block, enough for a test's fixture. */
const rawOf = (jira: JiraPolicy | null): JiraConfig | undefined =>
  jira ? { ...(jira.site ? { site: jira.site } : {}), ...(jira.project ? { project: jira.project } : {}), ...(jira.intake ? { intake: { jql: jira.intake.jql, every: `${Math.max(1, Math.round(jira.intake.everySecs / 60))}m` } } : {}), on: jira.on as Record<string, string>, comments: jira.comments, fields: jira.fields as Record<string, Record<string, string>>, branch: jira.branch } : undefined;

export function mappedPolicies(policies: { for(repoPath: string | null): Promise<Policy> }, repos: Record<string, unknown>, repoOf: (repoPath: string) => Promise<string | null>): { for(repoPath: string | null): Promise<Policy> } {
  const byRepo = new Map(Object.entries(repos).map(([repo, mapping]) => [repo.toLowerCase(), mapping as JiraRepoMapping]));
  return {
    for: async (repoPath) => {
      const policy = await policies.for(repoPath);
      const repo = repoPath ? (await repoOf(repoPath).catch(() => null))?.toLowerCase() : null;
      const mapping = repo ? byRepo.get(repo) : undefined;
      if (!mapping) return policy;
      const site = mapping.site.toLowerCase().replace(/^https:\/\//, "").replace(/\/$/, "");
      const jira = jiraPolicyOf(JiraConfig.parse(jiraConfigOver(rawOf(policy.jira), { ...mapping, site })));
      // Kept as the mapping read before: an intake read every N seconds stays N.
      if (policy.jira?.intake && jira.intake && !mapping.intake?.everyMinutes) jira.intake.everySecs = policy.jira.intake.everySecs;
      return { ...policy, jira };
    },
  };
}
