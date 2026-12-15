// The planner's project of a repository (RFC 0015): one per GitHub repository, found by its address, made from the address alone the first time anything
// names it (no checkout, no clone). Made one at a time, so two callers never make two for one repository nor refuse each other's prefix.
import { randomUUID } from "node:crypto";

import type { PlannerItem } from "@hardness/contracts";

import { isProjectActive } from "@hardness/domain/projects";
import { parseRepo } from "@hardness/domain/github";
import type { Planner } from "@application/tickets/planner.ts";

export const GITHUB = "github.com/";
/** The longest address the planner keeps in a project (`RepoAddress`). */
const MAX_REPO = 300;
const MAX_NAME = 200;

/** A prefix from a repository's name: its letters and digits, a letter first, at most 10. */
const prefixOf = (name: string): string => {
  const plain = name.toUpperCase().replace(/[^A-Z0-9]/g, "").replace(/^[0-9]+/, "");
  return (plain || "P").slice(0, 10);
};

export class ProjectDirectory {
  private making: Promise<unknown> = Promise.resolve();

  constructor(private readonly planner: Pick<Planner, "list" | "create">) {}

  private serial<T>(work: () => Promise<T>): Promise<T> {
    const run = this.making.then(work, work);
    this.making = run.catch(() => undefined);
    return run;
  }

  async rows(): Promise<PlannerItem[]> {
    return (await this.planner.list("project")).items;
  }

  /** The project of `repo` (`github.com/owner/name`, any case): the one there is, else a new one named after the repository. */
  ensure(repo: string): Promise<PlannerItem> {
    const wanted = repo.toLowerCase();
    return this.serial(async () => {
      const rows = await this.rows();
      const there = rows.filter((row) => typeof row.repo === "string" && row.repo.toLowerCase() === wanted);
      return there.find((row) => row.archived !== true) ?? there[0] ?? this.make(wanted, rows);
    });
  }

  /** The id of the project a ticket of `repo` belongs to; null for an address that is not a GitHub repository (a dot segment is not a name) and for a repository whose project is archived (it takes no new ticket). */
  async projectOf(repo: string): Promise<string | null> {
    if (repo.length > MAX_REPO || parseRepo(repo)?.host !== "github.com") return null;
    const item = await this.ensure(repo);
    return item.archived === true ? null : item.id;
  }

  /** Whether the machine may start work for `repo`: false only when its live project is off. Makes no project. */
  async isActive(repo: string): Promise<boolean> {
    const wanted = repo.toLowerCase();
    const there = (await this.rows()).filter((row) => typeof row.repo === "string" && row.repo.toLowerCase() === wanted);
    return isProjectActive(there.find((row) => row.archived !== true) ?? there[0]);
  }

  /** A planner project for `repo`, named after it, with a prefix no live project has. A project made meanwhile by another call is answered. */
  private async make(repo: string, rows: PlannerItem[]): Promise<PlannerItem> {
    const name = repo.split("/").at(-1)!.slice(0, MAX_NAME);
    const taken = new Set(rows.filter((row) => row.archived !== true).map((row) => String(row.prefix)));
    const base = prefixOf(name);
    let prefix = base;
    for (let n = 2; taken.has(prefix); n++) prefix = `${base.slice(0, 10 - String(n).length)}${n}`;
    try {
      return await this.planner.create("project", { name, prefix, repo }, { key: `project-of:${randomUUID()}`, sent: { repo } });
    } catch (error) {
      const there = (await this.rows()).find((row) => typeof row.repo === "string" && row.repo.toLowerCase() === repo);
      if (there) return there;
      throw error;
    }
  }
}
