// Which Jira site and project a repository is tied to, and its policy with the settings over it. The site is the mapping's, else
// the only configured one. With several and no mapping there is none: a wrong site's issue is never read or written by a guess.
import { type JiraRepoMapping, type JiraSettings } from "@hardness/contracts";

import { mappedJira } from "../domain/jira-mapping.ts";
import type { Policy } from "../domain/policy.ts";
import type { JiraSite, JiraSites } from "./jira-sites.ts";

export interface JiraMappingOptions {
  sites: JiraSites;
  /** `settings/jira`'s values as they are now. */
  settings: () => JiraSettings;
  /** A checkout's repository as `host/owner/name`; null when it has none. */
  repoOf: (repoPath: string) => Promise<string | null>;
  /** Each repo's luna.yaml. */
  policies: { for(repoPath: string | null): Promise<Policy> };
}

/** A repository's site, or why there is none. */
export type RepoSite = { site: JiraSite } | { site: null; why: "no_site" | "site_required" | "unknown_site" };

export class JiraMapping {
  constructor(private readonly options: JiraMappingOptions) {}

  /** The settings' entry for a checkout; a repository's name does not depend on case. */
  async entry(repoPath: string | null): Promise<JiraRepoMapping | null> {
    const repos = Object.entries(this.options.settings().repos);
    if (!repoPath || repos.length === 0) return null;
    const repo = (await this.options.repoOf(repoPath).catch(() => null))?.toLowerCase();
    return repo ? (repos.find(([name]) => name.toLowerCase() === repo)?.[1] ?? null) : null;
  }

  /** The site of a checkout's repository. A mapped site that is not configured is none, not another one. */
  async siteOf(repoPath: string | null): Promise<RepoSite> {
    const sites = this.options.sites.list();
    const mapped = await this.entry(repoPath);
    if (mapped) {
      const site = sites.find((s) => s.site === mapped.site);
      return site ? { site } : { site: null, why: "unknown_site" };
    }
    if (sites.length === 1) return { site: sites[0]! };
    return { site: null, why: sites.length === 0 ? "no_site" : "site_required" };
  }

  /** The repositories mapped to a site's project. */
  reposOf(site: string, project: string): string[] {
    return Object.entries(this.options.settings().repos)
      .filter(([, m]) => m.site === site && m.project === project)
      .map(([repo]) => repo);
  }

  /** The repo's policy with the settings' Jira over luna.yaml's. */
  async for(repoPath: string | null): Promise<Policy> {
    const policy = await this.options.policies.for(repoPath);
    const mapped = await this.entry(repoPath);
    return mapped ? { ...policy, jira: mappedJira(policy.jira, mapped) } : policy;
  }
}
