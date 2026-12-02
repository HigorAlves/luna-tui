// Once, at boot: the tickets that have a repository and no project (made before a ticket took its repository's project) join that project, made from the
// address when the repository has none. A planner-field change on the plan row only: the ticket's `updated_at`, state and gates stay. Each batch is its own
// transaction and only tickets that still have no project are looked at, so a stop leaves nothing half done and a second run has nothing to do.
import type { ProjectDirectory } from "./project-directory.ts";

const BATCH = 100;

export interface ProjectBackfillStore {
  /** The GitHub repositories (lower case) of the tickets that have no project, with how many tickets each has. */
  unprojected(): Promise<Array<{ repo: string; tickets: number }>>;
  /** Puts up to `limit` of the project-less tickets of `repo` in the project; how many it put. */
  assignProject(repo: string, projectId: string, limit: number): Promise<number>;
}

export interface ProjectBackfillDeps {
  store: ProjectBackfillStore;
  directory: ProjectDirectory;
  log?: (message: string) => void;
  warn?: (message: string) => void;
}

/** Gives each such ticket its repository's project; the number of tickets that joined one. A repository whose project is archived is left as it is, and one that fails is left for the next boot. */
export async function backfillProjects(deps: ProjectBackfillDeps): Promise<number> {
  const log = deps.log ?? ((message: string) => console.log(message));
  const warn = deps.warn ?? ((message: string) => console.warn(message));
  const projectsBefore = (await deps.directory.rows()).length;
  const joined: Array<[string, number]> = [];
  for (const { repo } of await deps.store.unprojected()) {
    let count = 0;
    try {
      const projectId = await deps.directory.projectOf(repo);
      if (projectId === null) continue;
      for (let n = BATCH; n === BATCH; ) count += n = await deps.store.assignProject(repo, projectId, BATCH);
    } catch (error) {
      warn(`projects: the tickets of ${repo.slice(0, 200)} could not join their project; the next boot tries again: ${error instanceof Error ? error.message : String(error)}`);
    }
    if (count > 0) joined.push([repo, count]);
  }
  const total = joined.reduce((sum, [, count]) => sum + count, 0);
  if (total > 0) {
    const made = (await deps.directory.rows()).length - projectsBefore;
    log(`projects: ${total} ticket${total === 1 ? "" : "s"} with a repository joined their repository's project (${joined.map(([repo, count]) => `${repo} ${count}`).join(", ")})${made > 0 ? `; ${made} project${made === 1 ? "" : "s"} made` : ""}`);
  }
  return total;
}
