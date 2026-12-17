// The one-time boot step that gives the tickets of a repository the project of that repository: over Postgres, with hundreds of tickets.
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { PgPlannerStore } from "@hardness/testing/adapters/persistence";
import { freshTestDatabase } from "@hardness/testing/database";
import { emptyPlanner, ticketsWorld } from "@hardness/testing/tickets-world";
import { Planner } from "@application/tickets/planner.ts";
import { ProjectDirectory } from "../project-directory.ts";
import { backfillProjects } from "../project-backfill.ts";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(() => emptyPlanner(db));

const REPOS = ["github.com/HigorAlves/Foundry", "github.com/HigorAlves/luna-notch", "github.com/HigorAlves/luna", "github.com/HigorAlves/tui-harness", "github.com/HigorAlves/orc"];
const SIZES = [160, 90, 60, 50, 45];

/** Tickets as the machine made them before the rule: a repository and no project. */
async function tickets(w: ReturnType<typeof ticketsWorld>, planned: Array<{ repo: string | null; count: number }>) {
  const made: string[] = [];
  for (const { repo, count } of planned) {
    for (let from = 0; from < count; from += 40) {
      const batch = await Promise.all(Array.from({ length: Math.min(40, count - from) }, (_, n) => w.pipeline.createTask({ title: `${repo ?? "none"} ${from + n}`, source: { kind: "luna", by: "person" }, ...(repo ? { repo } : {}) })));
      made.push(...batch.map((t) => t.id));
    }
  }
  return made;
}

const snapshot = async () =>
  (await db.query("select t.id, t.state, t.number, t.seq, t.updated_at, t.plan_rev, p.project_id from tasks t join task_plan p on p.task_id = t.id order by t.id")) as Array<{ id: string; state: string; number: number | null; seq: string; updated_at: Date; plan_rev: number; project_id: string | null }>;

const setup = () => {
  const w = ticketsWorld(db);
  const store = w.stores.planner as PgPlannerStore;
  const directory = new ProjectDirectory(new Planner(store));
  const log = vi.fn();
  const warn = vi.fn();
  return { w, store, directory, log, warn, run: () => backfillProjects({ store, directory, log, warn }) };
};

describe("backfillProjects", () => {
  it("gives 400 tickets over five repositories their repository's project, once, and says how many", async () => {
    const { w, store, directory, log, run } = setup();
    await tickets(w, [...REPOS.map((repo, i) => ({ repo, count: SIZES[i]! })), { repo: null, count: 3 }, { repo: "gitlab.com/acme/app", count: 2 }]);
    const mine = await directory.ensure("github.com/acme/mine");
    const kept = await w.pipeline.createTask({ title: "kept", repo: "github.com/acme/mine", projectId: mine.id });
    const before = await snapshot();
    const since = await w.stores.tasks.lastSeq();

    const started = Date.now();
    expect(await run()).toBe(405);
    expect(Date.now() - started).toBeLessThan(15_000);

    const after = await snapshot();
    const projects = (await new Planner(store).list("project")).items;
    const byRepo = new Map(projects.map((p) => [String(p.repo), p.id]));
    expect(projects.map((p) => p.repo).sort()).toEqual([...REPOS.map((r) => r.toLowerCase()), "github.com/acme/mine"].sort());
    const repoOf = new Map(((await db.query("select id, repo from tasks")) as Array<{ id: string; repo: string | null }>).map((r) => [r.id, r.repo]));
    for (const row of after) {
      const repo = repoOf.get(row.id);
      if (repo?.startsWith("github.com/") && row.id !== kept.id) expect(row.project_id).toBe(byRepo.get(repo.toLowerCase()));
      else if (row.id === kept.id) expect(row.project_id).toBe(mine.id);
      else expect(row.project_id).toBeNull();
    }
    // Numbered from 1 in each project, none twice.
    for (const repo of REPOS) {
      const numbers = after.filter((r) => r.project_id === byRepo.get(repo.toLowerCase())).map((r) => r.number!).sort((a, b) => a - b);
      expect(numbers).toEqual(Array.from({ length: numbers.length }, (_, n) => n + 1));
    }
    expect(after.filter((r) => r.project_id === null).every((r) => r.number === null)).toBe(true);

    // Only the plan row changed: the stale look, the inbox and the digest read updated_at, and a ticket's state is its own.
    for (const row of after) {
      const was = before.find((b) => b.id === row.id)!;
      expect(row.updated_at).toEqual(was.updated_at);
      expect(row.state).toBe(was.state);
      if (was.project_id === null && row.project_id !== null) expect(Number(row.seq)).toBeGreaterThan(Number(was.seq));
      else expect([row.seq, row.plan_rev]).toEqual([was.seq, was.plan_rev]);
    }
    // And it is streamed as any planner change is: the tickets and the new projects come after the last change seen.
    const changed = await w.stores.tasks.changesSince(since);
    const told = new Set(changed.flatMap((c) => ("task" in c ? [c.task.id] : [])));
    expect(told).toEqual(new Set(after.filter((r) => r.project_id !== null && before.find((b) => b.id === r.id)!.project_id === null).map((r) => r.id)));

    expect(log).toHaveBeenCalledTimes(1);
    const line = String(log.mock.calls[0]![0]);
    expect(line).toContain("405 tickets");
    expect(projects.map((p) => p.name).sort()).toEqual(REPOS.map((r) => r.split("/")[2]!.toLowerCase()).concat("mine").sort());
    for (const [i, repo] of REPOS.entries()) expect(line).toContain(`${repo.toLowerCase()} ${SIZES[i]}`);
  });

  it("is safe to run again: nothing changes and nothing is said", async () => {
    const { w, log, run } = setup();
    await tickets(w, [{ repo: REPOS[0]!, count: 30 }]);
    expect(await run()).toBe(30);
    const once = await snapshot();
    log.mockClear();
    expect(await run()).toBe(0);
    expect(await snapshot()).toEqual(once);
    expect(log).not.toHaveBeenCalled();
  });

  it("leaves a repository whose project is archived as it is, and carries on with the others", async () => {
    const { w, store, run, warn, directory } = setup();
    await new Planner(store).create("project", { name: "Old", prefix: "OLD", repo: "github.com/acme/old", archived: true }, { key: "k", sent: {} });
    await tickets(w, [{ repo: "github.com/acme/old", count: 3 }, { repo: REPOS[1]!, count: 5 }]);
    expect(await run()).toBe(5);
    expect((await snapshot()).filter((r) => r.project_id === null)).toHaveLength(3);
    expect(await directory.projectOf(REPOS[1]!)).not.toBeNull();
    expect(warn).not.toHaveBeenCalled();
  });

  it("goes on from where a stop left it", async () => {
    const { w, store, directory, log, warn } = setup();
    await tickets(w, [{ repo: REPOS[0]!, count: 250 }, { repo: REPOS[1]!, count: 10 }]);
    let calls = 0;
    const flaky = {
      unprojected: () => store.unprojected(),
      assignProject: async (repo: string, projectId: string, limit: number) => {
        if (++calls === 2) throw new Error("the database went away");
        return store.assignProject(repo, projectId, limit);
      },
    };
    const first = await backfillProjects({ store: flaky, directory, log, warn });
    expect(first).toBeLessThan(260);
    expect(warn).toHaveBeenCalledTimes(1);
    const partial = (await snapshot()).filter((r) => r.project_id === null).length;
    expect(partial).toBe(260 - first);
    expect(await backfillProjects({ store, directory, log, warn })).toBe(260 - first);
    expect((await snapshot()).filter((r) => r.project_id === null)).toHaveLength(0);
  });

  it("boots on: a store that cannot be read is said and nothing moves", async () => {
    const { store, directory, warn } = setup();
    const broken = { unprojected: async () => Promise.reject(new Error("no table")), assignProject: store.assignProject.bind(store) };
    expect(await backfillProjects({ store: broken, directory, warn })).toBe(0);
    expect(warn).toHaveBeenCalledTimes(1);
    const noRows = { rows: async () => Promise.reject(new Error("no planner")) } as unknown as ProjectDirectory;
    expect(await backfillProjects({ store, directory: noRows, warn })).toBe(0);
    expect(warn).toHaveBeenCalledTimes(2);
  });

  it("keeps a number a ticket already has, and leaves a ticket that took a project meanwhile", async () => {
    const { w, directory, run } = setup();
    const [numbered = "", raced = "", plain = ""] = await tickets(w, [{ repo: REPOS[0]!, count: 3 }]);
    await db.query("update tasks set number = 77 where id = $1", [numbered]);
    const other = await directory.ensure("github.com/acme/other");
    let release!: () => void;
    const gate = new Promise<void>((resolve) => (release = resolve));
    let held!: () => void;
    const locked = new Promise<void>((resolve) => (held = resolve));
    // A person's edit holds the ticket and moves it to another project while the step reads it.
    const edit = db.transaction(async (tx) => {
      await tx.query("select 1 from tasks where id = $1 for update", [raced]);
      held();
      await gate;
      await tx.query("update task_plan set project_id = $2 where task_id = $1", [raced, other.id]);
    });
    await locked;
    const running = run();
    // Wait until the step is blocked on the row lock, so the edit commits while it reads.
    await vi.waitFor(async () => expect(Number((await db.query("select count(*) as n from pg_stat_activity where wait_event_type = 'Lock' and datname = current_database()"))[0].n)).toBeGreaterThanOrEqual(1), { timeout: 5_000, interval: 10 });
    release();
    await edit;
    expect(await running).toBe(2);
    const rows = await snapshot();
    const of = (id: string) => rows.find((r) => r.id === id)!;
    expect(of(raced).project_id).toBe(other.id);
    expect(of(numbered).number).toBe(77);
    expect(of(plain).project_id).not.toBeNull();
    expect(of(plain).project_id).not.toBe(other.id);
  });
});
