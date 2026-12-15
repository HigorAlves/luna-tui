// The repositories a ticket may change: every repository whose settings name the Jira project of the ticket's issue. A ticket
// whose project has one repository has no candidates: it is planned in its own repository, as before.
import type { JiraLink } from "@hardness/contracts";

import { siteOfLink } from "@hardness/domain/shared";

export interface CandidateRepo {
  /** `owner/name`. */
  slug: string;
  /** The machine's checkout of it; null when there is none (a part there waits for a clone). */
  path: string | null;
  /** Its top-level folders, for the planner. */
  folders: string[];
  /** What it is built with, from its root's manifests (`Python: flask`); empty when unknown. Tells a backend from a frontend (GATHERAPP-6). */
  kind: string;
}

export interface CandidateRepoDeps {
  /** The repositories (`host/owner/name`) whose settings name this Jira site and project. */
  reposOf(site: string, project: string): Promise<string[]>;
  /** A repository's checkout by `host/owner/name`. */
  checkoutOf(repo: string): Promise<string | null>;
  /** A checkout's top-level folders. */
  folders(path: string): Promise<string[]>;
  /** A checkout's stack, from its root (repoKindOf). */
  kind(path: string): Promise<string>;
}

const slugOf = (repo: string): string => repo.split("/").slice(-2).join("/");

export function candidateRepos(deps: CandidateRepoDeps): (task: { jira: JiraLink | null }) => Promise<CandidateRepo[]> {
  return async (task) => {
    const site = task.jira ? siteOfLink(task.jira) : null;
    if (!task.jira || !site) return [];
    const project = task.jira.key.split("-")[0]!;
    const repos = await deps.reposOf(site, project);
    if (repos.length < 2) return [];
    return Promise.all(
      repos.map(async (repo) => {
        const path = await deps.checkoutOf(repo).catch(() => null);
        return {
          slug: slugOf(repo),
          path,
          folders: path ? (await deps.folders(path).catch(() => [])).slice(0, 40) : [],
          kind: path ? await deps.kind(path).catch(() => "") : "",
        };
      }),
    );
  };
}
