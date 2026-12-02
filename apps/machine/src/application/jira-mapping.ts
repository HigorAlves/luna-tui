// Which Jira site and project a repository is tied to, from its project settings' `jira` block (RFC 0015, B9). The site is the one the settings name,
// else the only configured one. With several and none named there is none: a wrong site's issue is never read or written by a guess.
import type { Policy } from "../domain/policy.ts";
import type { JiraSite, JiraSites } from "./jira-sites.ts";

export interface JiraMappingOptions {
  sites: JiraSites;
  /** A checkout's repository as `host/owner/name`; null when it has none. */
  repoOf: (repoPath: string) => Promise<string | null>;
  /** Every checkout the machine knows, for the repositories of a site's project. */
  checkouts?: () => Promise<string[]>;
  /** Each repo's policy, from its settings. */
  policies: { for(repoPath: string | null): Promise<Policy> };
}

/** A repository's site, or why there is none. */
export type RepoSite = { site: JiraSite } | { site: null; why: "no_site" | "site_required" | "unknown_site" };

export class JiraMapping {
  constructor(private readonly options: JiraMappingOptions) {}

  /** Whether the repository's settings name a Jira site. */
  async named(repoPath: string | null): Promise<boolean> {
    return (await this.for(repoPath)).jira?.site != null;
  }

  /** The site of a checkout's repository. A named site that is not configured is none, not another one. */
  async siteOf(repoPath: string | null): Promise<RepoSite> {
    const sites = this.options.sites.list();
    const named = repoPath ? ((await this.for(repoPath).catch(() => null))?.jira?.site ?? null) : null;
    if (named) {
      const site = sites.find((s) => s.site === named);
      return site ? { site } : { site: null, why: "unknown_site" };
    }
    if (sites.length === 1) return { site: sites[0]! };
    return { site: null, why: sites.length === 0 ? "no_site" : "site_required" };
  }

  /** The repositories whose settings name a site's project. */
  async reposOf(site: string, project: string): Promise<string[]> {
    const out = new Set<string>();
    for (const path of (await this.options.checkouts?.()) ?? []) {
      const jira = (await this.for(path).catch(() => null))?.jira;
      if (jira?.site !== site || jira.project !== project) continue;
      const repo = await this.options.repoOf(path).catch(() => null);
      if (repo) out.add(repo.toLowerCase());
    }
    return [...out];
  }

  /** The repo's policy. */
  for(repoPath: string | null): Promise<Policy> {
    return this.options.policies.for(repoPath);
  }
}
