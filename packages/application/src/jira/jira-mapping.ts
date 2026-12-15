// Which Jira site and project a repository is tied to, and its policy. A repository's own `jira` settings (its project settings, RFC 0015 B9) say it; a
// `settings/jira` entry that has not moved into them yet (it waits for its checkout or its luna.yaml) is laid over, as it always was. The site is the one named,
// else the only configured one, else the one site that has the repository's project. With several and none of these there is none: a wrong site's issue is
// never read or written by a guess.
import type { JiraRepoMapping, JiraSettings } from "@hardness/contracts";

import { mappedJira } from "@hardness/domain/jira";
import type { Policy } from "@hardness/domain/projects";
import type { JiraSite, JiraSites } from "./jira-sites.ts";

export interface JiraMappingOptions {
  sites: JiraSites;
  /** `settings/jira`'s values as they are now: its `repos` are the entries that have not moved. */
  settings: () => Pick<JiraSettings, "repos">;
  /** A checkout's repository as `host/owner/name`; null when it has none. */
  repoOf: (repoPath: string) => Promise<string | null>;
  /** Every checkout the machine knows, for the repositories of a site's project. */
  checkouts?: () => Promise<string[]>;
  /** Each repo's policy, from its settings. */
  policies: { for(repoPath: string | null): Promise<Policy> };
}

/** A repository's site, or why there is none. */
export type RepoSite = { site: JiraSite } | { site: null; why: "no_site" | "site_required" | "unknown_site" };

/** How long a site's project keys are kept: `siteOf` is asked on every intake round and every report. */
const PROJECT_KEYS_MS = 10 * 60_000;

export class JiraMapping {
  private readonly keys = new Map<string, { at: number; keys: Promise<Set<string> | null> }>();

  constructor(private readonly options: JiraMappingOptions) {}

  /** A site's project keys, read at most once per PROJECT_KEYS_MS; null when the list cannot be read. */
  private projectKeys(site: JiraSite): Promise<Set<string> | null> {
    const kept = this.keys.get(site.site);
    if (kept && Date.now() - kept.at < PROJECT_KEYS_MS) return kept.keys;
    const keys = site.jira.projects().then((list) => new Set(list.map((p) => p.key)), () => null);
    this.keys.set(site.site, { at: Date.now(), keys });
    return keys;
  }

  /** The entry of `settings/jira` that has not moved, for a checkout; a repository's name does not depend on case. */
  async entry(repoPath: string | null): Promise<JiraRepoMapping | null> {
    const repos = Object.entries(this.options.settings().repos);
    if (!repoPath || repos.length === 0) return null;
    const repo = (await this.options.repoOf(repoPath).catch(() => null))?.toLowerCase();
    return repo ? (repos.find(([name]) => name.toLowerCase() === repo)?.[1] ?? null) : null;
  }

  /** Whether a site is named for the checkout's repository: by an entry that has not moved, or by its project settings. */
  async named(repoPath: string | null): Promise<boolean> {
    return (await this.entry(repoPath)) !== null || (await this.for(repoPath)).jira?.site != null;
  }

  /** The site of a checkout's repository. A named site that is not configured is none, not another one. */
  async siteOf(repoPath: string | null): Promise<RepoSite> {
    const sites = this.options.sites.list();
    const named = (await this.entry(repoPath))?.site ?? (repoPath ? ((await this.for(repoPath).catch(() => null))?.jira?.site ?? null) : null);
    if (named) {
      const site = sites.find((s) => s.site === named);
      return site ? { site } : { site: null, why: "unknown_site" };
    }
    if (sites.length === 1) return { site: sites[0]! };
    if (sites.length === 0) return { site: null, why: "no_site" };
    // A second site must not unmap a repository that named only its project: the one site that has that project is its site. Two that have it is never a guess.
    const project = repoPath ? ((await this.for(repoPath).catch(() => null))?.jira?.project ?? null) : null;
    if (project) {
      const holders = (await Promise.all(sites.map(async (s) => ((await this.projectKeys(s))?.has(project) ? s : null)))).filter((s): s is JiraSite => s !== null);
      if (holders.length === 1) return { site: holders[0]! };
    }
    return { site: null, why: "site_required" };
  }

  /** The repositories whose Jira is a site's project: the entries that have not moved, even for a repository with no checkout, and the repositories whose settings say so. */
  async reposOf(site: string, project: string): Promise<string[]> {
    const out = new Set(
      Object.entries(this.options.settings().repos)
        .filter(([, m]) => m.site === site && m.project === project)
        .map(([repo]) => repo),
    );
    const seen = new Set([...out].map((repo) => repo.toLowerCase()));
    for (const path of (await this.options.checkouts?.()) ?? []) {
      const jira = (await this.for(path).catch(() => null))?.jira;
      if (jira?.site !== site || jira.project !== project) continue;
      const repo = await this.options.repoOf(path).catch(() => null);
      if (repo && !seen.has(repo.toLowerCase())) {
        seen.add(repo.toLowerCase());
        out.add(repo.toLowerCase());
      }
    }
    return [...out];
  }

  /** The repo's policy, with an entry that has not moved over its `jira` block. */
  async for(repoPath: string | null): Promise<Policy> {
    const policy = await this.options.policies.for(repoPath);
    const mapped = await this.entry(repoPath);
    return mapped ? { ...policy, jira: mappedJira(policy.jira, mapped) } : policy;
  }
}
