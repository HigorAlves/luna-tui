// The floor is the existing answers put together, with no host path, and a part that fails leaves the others standing.
import type { Metrics, RepoHealth } from "@hardness/contracts";
import { describe, expect, it, vi } from "vitest";

import { type FloorDeps, floorOf } from "../floor.ts";

const tasks = { created: 1, closed: 1, open: 1, waitingOnYou: 0, running: 0, queued: 0 };
const metrics = (over: Partial<Metrics> = {}) =>
  ({ since: "s", until: "u", tasks, cost: { totalUsd: 3 }, byRepo: [{ repo: "/r/shop", tasks, escalationRate: null, firstPassVerifying: 1, costUsd: 2 }, { repo: null, tasks, escalationRate: null, firstPassVerifying: null, costUsd: 0 }], ...over }) as unknown as Metrics;
const health = (repo: string): RepoHealth => ({ repo, image: { inUse: "x", base: null, builtAt: null, lastFailure: null, pendingBase: null }, graph: { on: false, commit: null, behind: null, graphify: null, builtAt: null, building: false, lastFailure: null } });
const row = (id: string, state: string, over: object = {}) => ({ id, title: `t ${id}`, state, resumeTo: null, repoPath: "/r/shop", queued: false, stateSince: new Date("2026-12-01T10:00:00Z"), ...over }) as never;

function deps(over: Partial<FloorDeps> = {}): FloorDeps {
  return {
    slots: () => ({ max: 4, active: 1, draining: false }),
    tickets: async () => [{ row: row("a", "implementing"), running: true, column: "Build" }, { row: row("b", "triage", { queued: true, repoPath: "/r/else" }), running: false, column: "Triage" }, { row: row("c", "in_session"), running: false, column: "Triage" }, { row: row("d", "awaiting_approval", { repoPath: null }), running: false, column: "Triage" }],
    metrics: async () => metrics(),
    byEngine: async () => [],
    engines: async () => [],
    repos: async () => [health("/r/shop"), health("/r/else")],
    economy: async () => null,
    slack: async () => null,
    pathOf: async (given) => (given === "acme/shop" || given === "github.com/acme/shop" ? "/r/shop" : null),
    nameOf: async (path) => (path === "/r/shop" ? "github.com/acme/shop" : null),
    now: () => new Date("2026-12-01T12:00:00Z"),
    ...over,
  };
}

describe("the floor", () => {
  it("puts the answers together, with repositories as the wire names them", async () => {
    const floor = (await floorOf(deps(), null))!;
    expect(floor).toMatchObject({ at: "2026-12-01T12:00:00.000Z", repo: null, slots: { max: 4 }, errors: [] });
    expect(floor.running).toEqual([{ taskId: "a", title: "t a", state: "implementing", column: "Build", repo: "github.com/acme/shop", since: "2026-12-01T10:00:00.000Z" }]);
    expect(floor.queued.map((t) => [t.taskId, t.repo])).toEqual([["b", null]]);
    expect(floor.sessions.map((t) => t.taskId), "a list of its own: it takes no slot").toEqual(["c"]);
    expect(floor.byRepo.map((r) => [r.repo, r.name])).toEqual([["github.com/acme/shop", "shop"], [null, null]]);
    expect(floor.repos.map((r) => [r.repo, r.name])).toEqual([["github.com/acme/shop", "shop"], [null, "else"]]);
    expect(floor.metrics!.d7).not.toHaveProperty("byRepo");
    expect(JSON.stringify(floor)).not.toContain("/r/");
  });

  it("is of one repository when asked, and nothing for one the machine does not know", async () => {
    const read = vi.fn(async () => metrics({ repo: "/r/shop" }));
    const byEngine = vi.fn(async () => []);
    const floor = (await floorOf(deps({ metrics: read, byEngine }), "github.com/acme/shop"))!;
    expect(floor.repo).toBe("github.com/acme/shop");
    expect(read.mock.calls).toEqual([["7d", "/r/shop"], ["30d", "/r/shop"], ["7d", null]]);
    expect(byEngine.mock.calls).toEqual([["/r/shop"]]);
    expect(floor.running.map((t) => t.taskId)).toEqual(["a"]);
    expect(floor.queued, "another repository's").toEqual([]);
    expect(floor.byRepo, "the rows are of every one: they are what is picked from").toHaveLength(2);
    expect(JSON.stringify(floor)).not.toContain("/r/");
    expect(await floorOf(deps(), "acme/other")).toBeNull();
    expect(await floorOf(deps(), "/r/shop"), "a path is not a name").toBeNull();
  });

  it("a part that fails is named, and the others stand", async () => {
    const floor = (await floorOf(deps({ engines: () => Promise.reject(new Error("no keychain")), metrics: () => Promise.reject(new Error("db")), slack: () => Promise.reject(new Error("off")) }), null))!;
    expect(floor.errors).toEqual([{ part: "metrics", message: "db" }, { part: "engines", message: "no keychain" }, { part: "slack", message: "off" }]);
    expect(floor).toMatchObject({ metrics: null, byRepo: [], engines: [], slack: null });
    expect(floor.repos).toHaveLength(2);
  });

  it("asks each checkout its name once", async () => {
    const nameOf = vi.fn(async () => "github.com/acme/shop");
    await floorOf(deps({ nameOf }), null);
    expect(nameOf.mock.calls.flat().sort()).toEqual(["/r/else", "/r/shop"]);
  });
});
