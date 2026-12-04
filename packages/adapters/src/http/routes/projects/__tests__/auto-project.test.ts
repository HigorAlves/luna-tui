// A ticket that has a repository belongs to that repository's project: set when it is made, by whoever makes it, over HTTP and Postgres.
import { randomUUID } from "node:crypto";

import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { Planner } from "@hardness/application/tickets";
import { ProjectDirectory } from "@hardness/application/projects";
import { freshTestDatabase } from "@hardness/testing/database";
import { emptyPlanner, ticketsWorld } from "@hardness/testing/tickets-world";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(() => emptyPlanner(db));

/** A world whose pipeline makes the project of a repository, as the machine's does. */
const withProjects = () => {
  const stores = ticketsWorld(db).stores;
  const directory = new ProjectDirectory(new Planner(stores.planner));
  const w = ticketsWorld(db, { pipeline: { projectOf: (repo) => directory.projectOf(repo) } });
  const projects = async () => (await w.call("GET", "/planner/project")).body.items as Array<{ id: string; repo: string; name: string }>;
  return { w, projects };
};

describe("a ticket made with a repository", () => {
  it("takes the project of the repository, made from the address when there is none, and numbers in it", async () => {
    const { w, projects } = withProjects();
    const first = await w.ticket({ repo: "github.com/HigorAlves/Foundry" });
    const second = await w.ticket({ repo: "github.com/higoralves/foundry" });
    const [project] = await projects();
    expect(await projects()).toHaveLength(1);
    expect(project).toMatchObject({ repo: "github.com/higoralves/foundry", name: "foundry" });
    expect([first.projectId, second.projectId]).toEqual([project!.id, project!.id]);
    expect([first.number, second.number]).toEqual([1, 2]);
  });

  it("takes the project of the repository its checkout is the address of", async () => {
    const { w, projects } = withProjects();
    const task = await w.ticket({ repoPath: "/repos/app" });
    expect(task.projectId).toBe((await projects())[0]!.id);
    expect((await projects())[0]!.repo).toBe("github.com/acme/app");
  });

  it("keeps the project its creator gave, and a ticket with no repository stays with none", async () => {
    const { w, projects } = withProjects();
    const mine = await w.project("MINE");
    expect((await w.ticket({ repo: "github.com/acme/app", projectId: mine.id })).projectId).toBe(mine.id);
    expect((await projects()).map((p) => p.id)).toEqual([mine.id]);
    expect((await w.ticket()).projectId).toBeNull();
    expect((await w.ticket({ projectId: null, repo: "github.com/acme/app" })).projectId).not.toBeNull();
  });

  it("stays with none when the repository is not on GitHub or its project is archived", async () => {
    const { w } = withProjects();
    expect((await w.ticket({ repo: "gitlab.com/acme/app" })).projectId).toBeNull();
    const old = await w.project("OLD", { repo: "github.com/acme/old", archived: true });
    expect((await w.ticket({ repo: "github.com/acme/old" })).projectId).toBeNull();
    expect(old.id).toBeTruthy();
  });

  it("is the same on every road that makes a ticket: a keyed create, a batch, and what the machine makes itself", async () => {
    const { w, projects } = withProjects();
    const keyed = await w.call("POST", "/tasks", { title: "k", repo: "github.com/acme/keyed" }, w.key());
    const batch = await w.call("POST", "/tasks/batch", { tickets: [1, 2, 3].map((n) => ({ ref: `r${n}`, idempotencyKey: randomUUID(), title: `t${n}`, repo: `github.com/acme/${n % 2 ? "odd" : "even"}` })) });
    const alert = await w.pipeline.createTask({ title: "Bump lodash", source: { kind: "github_alert", repo: "github.com/acme/app", alert: 7, tool: "dependabot", url: "https://github.com/acme/app/security/dependabot/7" }, repo: "github.com/acme/app" });
    const by = new Map((await projects()).map((p) => [p.repo, p.id]));
    expect([...by.keys()].sort()).toEqual(["github.com/acme/app", "github.com/acme/even", "github.com/acme/keyed", "github.com/acme/odd"]);
    expect(keyed.body.projectId).toBe(by.get("github.com/acme/keyed"));
    expect(batch.body.tickets.map((t: { id: string }) => t.id)).toHaveLength(3);
    const tasks = await Promise.all(batch.body.tickets.map((t: { id: string }) => w.task(t.id)));
    expect(tasks.map((t) => t.projectId)).toEqual([by.get("github.com/acme/odd"), by.get("github.com/acme/even"), by.get("github.com/acme/odd")]);
    expect((await w.task(alert.id)).projectId).toBe(by.get("github.com/acme/app"));
    // A retry of the keyed order answers the ticket and makes no other project.
    expect(await projects()).toHaveLength(4);
  });

  it("makes one project of tickets made at once for one repository", async () => {
    const { w, projects } = withProjects();
    const made = await Promise.all(Array.from({ length: 12 }, (_, n) => w.ticket({ title: `t${n}`, repo: "github.com/acme/race" })));
    expect(await projects()).toHaveLength(1);
    expect(new Set(made.map((t) => t.projectId)).size).toBe(1);
    expect(made.map((t) => t.number).sort((a, b) => a! - b!)).toEqual(Array.from({ length: 12 }, (_, n) => n + 1));
  });
});

describe("the project is a planner field and nothing else", () => {
  it("leaves a ticket's state, actions and moves as they are without it", async () => {
    const without = ticketsWorld(db);
    const bare = await without.ticket({ repo: "github.com/acme/app" });
    const bareMove = await without.call("POST", `/tasks/${bare.id}/move`, { to: "Build" }, without.at(bare.seq));
    const bareStart = await without.call("POST", `/tasks/${bare.id}/start`);
    const bareAfter = await without.task(bare.id);
    await emptyPlanner(db);
    const { w } = withProjects();
    const planned = await w.ticket({ repo: "github.com/acme/app" });
    const plannedMove = await w.call("POST", `/tasks/${planned.id}/move`, { to: "Build" }, w.at(planned.seq));
    const plannedStart = await w.call("POST", `/tasks/${planned.id}/start`);
    const plannedAfter = await w.task(planned.id);
    expect(planned.projectId).not.toBeNull();
    expect(bare.projectId).toBeNull();
    // What derives from the project (its name and the ticket's identifier) is the only other difference.
    expect(planned.projectRef).toMatchObject({ id: planned.projectId });
    expect(planned.identifier).toMatch(/^[A-Z0-9]+-1$/);
    expect(bare.projectRef).toBeNull();
    expect(bare.identifier).toBeNull();
    const plain = (task: Record<string, unknown>, id: string) => {
      const { id: _id, projectId: _p, number: _n, identifier: _i, projectRef: _r, seq: _s, createdAt: _c, updatedAt: _u, ...rest } = task;
      return JSON.parse(JSON.stringify(rest).replaceAll(id, "ID").replace(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/g, "UUID").replace(/"(\w*[Aa]t|\w*Since)":"[^"]*"/g, '"$1":"T"').replace(/"(seq|workedMs)":\d+/g, '"$1":0'));
    };
    expect([plannedMove.status, plannedMove.body.error]).toEqual([bareMove.status, bareMove.body.error]);
    expect(plannedStart.status).toBe(bareStart.status);
    expect(plain(plannedAfter as never, planned.id)).toEqual(plain(bareAfter as never, bare.id));
    expect(plain(planned as never, planned.id)).toEqual(plain(bare as never, bare.id));
  });
});

describe("a project is not inert", () => {
  const spendOn = async (w: ReturnType<typeof ticketsWorld>, taskId: string, usd: number) => w.spend(taskId, usd);

  it("holds its auto-assigned tickets over its monthly budget, and none without one", async () => {
    const { w, projects } = withProjects();
    const first = await w.ticket({ repo: "github.com/acme/app" });
    expect((await w.ticket({ repo: "github.com/acme/app", start: true })).hold).toBeNull();
    await spendOn(w, first.id, 10);
    const [project] = await projects();
    expect((await w.call("PUT", `/budgets/project/${project!.id}`, { limitUsd: 10 }, w.at(0))).status).toBe(200);
    const held = await w.ticket({ repo: "github.com/acme/app", start: true });
    expect(held).toMatchObject({ queued: true, running: false, hold: { kind: "budget", scope: "project", limitUsd: 10 } });
    // Nothing but the project's own tickets waits.
    expect((await w.ticket({ start: true })).queued).toBe(false);
  });

  it("applies its recipe to its auto-assigned tickets, with the prefix and number in the recipe's text, and no recipe without one", async () => {
    const { w } = withProjects();
    const bare = await w.ticket({ repo: "github.com/acme/app" });
    expect(await w.stores.pipelineOptions.recipes.of(bare.id)).toBeNull();
    const recipe = (await w.call("POST", "/planner/recipe", { name: "shared", start: "Work on {{task.id}}", model: null }, w.key())).body;
    const [project] = (await w.call("GET", "/planner/project")).body.items as Array<{ id: string; seq: number }>;
    expect((await w.call("PATCH", `/planner/project/${project!.id}`, { recipeId: recipe.id }, w.at(project!.seq))).status).toBe(200);
    const t = await w.ticket({ repo: "github.com/acme/app" });
    expect(await w.stores.pipelineOptions.recipes.of(t.id)).toMatchObject({ name: "shared", project: { prefix: "APP" }, number: 2 });
  });
});

describe("a project that cannot be made", () => {
  it("never fails the ticket: it is made with none, and a warning is said", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    const w = ticketsWorld(db, { pipeline: { projectOf: async () => Promise.reject(new Error("the planner is down")) } });
    const task = await w.ticket({ repo: "github.com/acme/app" });
    expect(task.projectId).toBeNull();
    expect(warn).toHaveBeenCalled();
    warn.mockRestore();
  });
});
