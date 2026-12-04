// The ops area over a real database: the floor as the routes say it, and the jobs over the real routes, with the runs and the writers faked.
import { TestPipeline } from "@hardness/testing/pipeline";
import { mkdtempSync, realpathSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { EconomyConfig, EconomyStatus, JobKind } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { Bus } from "@hardness/adapters/http";
import { AddJobs1795710000000 } from "@hardness/adapters/persistence";
import { MIGRATIONS } from "@hardness/adapters/persistence";
import { noEconomy } from "@hardness/application/economy";
import { RunFailedError } from "@hardness/application/agents";
import { Pipeline } from "@hardness/application/pipeline";
import { repoRefs } from "@hardness/application/projects";
import { StubStages } from "@hardness/application/pipeline";
import { areaApp } from "@hardness/testing/area-app";
import { freshTestDatabase } from "@hardness/testing/database";
import { memoryJobKeys } from "@hardness/testing/memory-jobs";
import { type OpsAreaDeps, opsArea } from "../ops.ts";

const REPO = realpathSync(mkdtempSync(join(tmpdir(), "ops-area-")));
const LINK = "https://www.figma.com/design/AbCdEf0123456789/Shop?node-id=12-34";
const spec = { frames: [], tokens: { color: [], type: [], spacing: [], radius: [] }, components: [], a11yNotes: [], missing: [], confidence: 0.8 };

let db: DataSource;
let pipeline: Pipeline;
let bus: Bus;
beforeAll(async () => {
  db = await freshTestDatabase();
  if (!MIGRATIONS.includes(AddJobs1795710000000)) {
    const runner = db.createQueryRunner();
    await new AddJobs1795710000000().up(runner);
    await runner.release();
  }
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks, task_tombstones, jobs cascade");
  bus = new Bus();
  pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true, hasConfig: () => true, maxConcurrentTasks: 3 });
});

const status: EconomyStatus = { envelopes: {}, guard: [], cost: { exec: 5, overhead: 1, overheadShare: 0.1, overheadUnpriced: 0 } };
const economy = { port: { ...noEconomy(), status: async () => status, importRuns: async () => 7 }, knownRepos: async () => [REPO], configOf: async () => ({ guard: { envelope_min_samples: 3 } }) as EconomyConfig };

function area(over: Partial<OpsAreaDeps> & { answer?: () => Promise<unknown> } = {}) {
  const said: string[] = [];
  const run = vi.fn(async (_input: unknown, _client: string | null, _signal: AbortSignal) => ({ answer: await (over.answer?.() ?? spec), usage: {} }));
  const drafted = vi.fn(async (...args: unknown[]) => ({ id: `draft of ${JSON.stringify(args)}` }) as never);
  const built = opsArea({
    db, bus, pipeline, economy,
    credentials: { check: async () => ({ available: true }) } as never,
    engineBudgets: { standings: async () => new Map() } as never,
    repoHealth: async () => [{ repo: REPO, image: { inUse: "x", base: null, builtAt: null, lastFailure: null, pendingBase: null }, graph: { on: false, commit: null, behind: null, graphify: null, builtAt: null, building: false, lastFailure: null } }],
    compliance: { repos: async () => ["acme/app"], evidence: { buildMonth: drafted }, releaseNotes: { draft: drafted }, status: { build: drafted }, access: { orgs: async () => ["acme"], buildQuarter: drafted } } as never,
    design: { runs: { run } as never, chatRepos: async () => [REPO], qaImage: true },
    refs: repoRefs({ resolve: async (slug) => (slug === "acme/app" ? REPO : null), originOf: async (path) => (path === REPO ? "acme/app" : null) }),
    news: { floor: () => said.push("floor"), job: (_, state) => said.push(`job ${state}`) },
    keys: memoryJobKeys(),
    pokeMs: 10,
    ...over,
  });
  const app = areaApp(built);
  let n = 0;
  const post = (kind: string, input: object, key: string | null = `k${n++}`) => app.send("POST", "/jobs", { kind, input }, key === null ? {} : { "idempotency-key": key });
  const ended = (id: string) => vi.waitFor(async () => {
    const { body } = await app.get(`/jobs/${id}`);
    if (body.state === "queued" || body.state === "running") throw new Error("not yet");
    return body;
  });
  return { ...built, ...app, said, run, drafted, post, ended };
}

describe("GET /floor", () => {
  it("is the machine's answers in one, with no host path in it", async () => {
    const task = await pipeline.createTask({ title: "Login page", repoPath: REPO });
    await db.query("update tasks set state = 'implementing', state_since = now() where id = $1", [task.id]);
    const waiting = await pipeline.createTask({ title: "Next", repoPath: "/elsewhere/api" });
    await db.query("update tasks set state = 'triage', queued = true, queued_at = now() where id = $1", [waiting.id]);
    const { status: code, body } = await area().get("/floor");
    expect(code).toBe(200);
    expect(body).toMatchObject({ repo: null, slots: { max: 3 }, errors: [], slack: null, sessions: [], economy: { effective: { exec: 5, overhead: 1 } } });
    expect(body.running).toMatchObject([{ taskId: task.id, title: "Login page", state: "implementing", column: "Build", repo: "github.com/acme/app" }]);
    expect(body.queued).toMatchObject([{ taskId: waiting.id, repo: null }]);
    expect(body.metrics.d7.tasks).toMatchObject({ open: 2 });
    expect(body.byRepo.map((r: { repo: string; name: string }) => [r.repo, r.name])).toContainEqual(["github.com/acme/app", expect.any(String)]);
    expect(body.repos).toMatchObject([{ repo: "github.com/acme/app" }]);
    expect(body.engines.length).toBeGreaterThan(0);
    expect(JSON.stringify(body)).not.toMatch(/\/elsewhere|ops-area-[^"]*\/|"\/(private|var|tmp)/);
  });

  it("is one repository's when asked, and 404 for one the machine does not know", async () => {
    await pipeline.createTask({ title: "a", repoPath: REPO });
    await pipeline.createTask({ title: "b", repoPath: "/elsewhere/api" });
    const { body } = await area().get("/floor?repo=github.com%2Facme%2Fapp");
    expect(body.repo).toBe("github.com/acme/app");
    expect(body.metrics.d7.tasks.open).toBe(1);
    for (const repo of ["acme/other", encodeURIComponent(REPO)]) expect(await area().get(`/floor?repo=${repo}`), repo).toMatchObject({ status: 404, body: { error: "unknown_repo" } });
  });

  it("says it changed after a burst, once, and only while its loop runs", async () => {
    const a = area();
    const loop = a.loops.find((l) => l.name === "floor")!;
    const burst = async () => {
      for (let i = 0; i < 5; i++) bus.publish({ type: "task.deleted", id: "x", seq: i });
      bus.publish({ type: "github.activity", activity: [] });
      await new Promise((resolve) => setTimeout(resolve, 40));
    };
    await burst();
    expect(a.said).toEqual([]);
    for (const round of [1, 2]) {
      await loop.start();
      await burst();
      expect(a.said, `round ${round}`).toHaveLength(round);
      await loop.stop();
      await burst();
      expect(a.said).toHaveLength(round);
    }
  });
});

describe("POST /jobs", () => {
  it("answers 202 at once, then what the route of the same name answers", async () => {
    const a = area();
    const { status: code, body: job } = await a.post("design_spec", { repo: "github.com/acme/app", link: LINK });
    expect(code).toBe(202);
    expect(job).toMatchObject({ kind: "design_spec", state: "queued", result: null });
    expect(await a.ended(job.id)).toMatchObject({ state: "done", error: null, result: { kind: "spec", spec } });
    expect(a.run).toHaveBeenCalledWith({ pack: "design_spec", context: { design: expect.anything() } }, "board", expect.anything(), { readRepo: REPO, bridge: { repoPath: REPO } });
    expect((await a.get("/jobs")).body.jobs.map((j: { id: string }) => j.id)).toEqual([job.id]);
    expect(a.said).toEqual(["job queued", "job running", "job done"]);
  });

  it("runs each kind's own work, a repository by its name", async () => {
    const a = area();
    const result = async (kind: JobKind, input: object) => {
      const { status: code, body } = await a.post(kind, input);
      expect(code, kind).toBe(202);
      return (await a.ended(body.id)) as { state: string; result: unknown; error: unknown };
    };
    expect(await result("economy_import", { repo: "acme/app" })).toMatchObject({ state: "done", result: { runs: 7 } });
    await result("change_evidence", { repo: "github.com/acme/app", period: "2026-10" });
    expect(a.drafted).toHaveBeenLastCalledWith("acme/app", "2026-10");
    await result("release_notes", { repo: "acme/app", tag: "v1" });
    expect(a.drafted).toHaveBeenLastCalledWith({ repo: "acme/app", tag: "v1" });
    await result("status_report", { week: "2026-W46" });
    expect(a.drafted).toHaveBeenLastCalledWith("2026-W46");
    await result("access_review", { org: "acme" });
    expect(a.drafted).toHaveBeenLastCalledWith("acme");
    expect(await result("access_review", { org: "other" })).toMatchObject({ state: "failed", error: { error: "unknown_org" } });
    expect(await result("design_audit", { repo: "acme/app", target: "prod" })).toMatchObject({ state: "failed", error: { error: "unknown_target" } });
  });

  it("refuses before it starts what the route would: a wrong input, an unknown repository, a path, a kind that is off", async () => {
    const a = area({ economy: undefined as never });
    expect(await a.post("design_spec", { repo: "acme/app" })).toMatchObject({ status: 400, body: { error: "invalid_request" } });
    expect(await a.post("nope", {})).toMatchObject({ status: 400 });
    expect(await a.post("design_spec", { repo: "acme/other", link: LINK })).toMatchObject({ status: 404, body: { error: "unknown_repo" } });
    expect(await a.post("design_spec", { repo: REPO, link: LINK }), "a path is not a name").toMatchObject({ status: 404, body: { error: "unknown_repo" } });
    expect(await a.post("economy_import", { repo: "acme/app" })).toMatchObject({ status: 503, body: { error: "job_off" } });
    expect(await a.post("design_spec", {}, null)).toMatchObject({ status: 428, body: { error: "precondition_required" } });
    expect(await a.post("design_spec", {}, "k".repeat(201))).toMatchObject({ status: 400 });
    expect((await a.get("/jobs")).body.jobs).toEqual([]);
    expect(a.run).not.toHaveBeenCalled();
  });

  it("makes one job of a key", async () => {
    const a = area();
    const first = await a.post("design_spec", { repo: "acme/app", link: LINK }, "key");
    expect(await a.post("design_spec", { repo: "acme/app", link: LINK }, "key")).toEqual(first);
    expect(await a.post("design_spec", { repo: "acme/app", link: `${LINK}2` }, "key")).toMatchObject({ status: 409, body: { error: "idempotency_conflict" } });
    await a.ended(first.body.id);
    expect(a.run).toHaveBeenCalledTimes(1);
  });

  it("that fails says it in its route's words", async () => {
    const a = area({ answer: () => Promise.reject(new RunFailedError("no valid answer")) });
    const { body } = await a.post("design_spec", { repo: "acme/app", link: LINK });
    expect(await a.ended(body.id)).toMatchObject({ state: "failed", error: { error: "design_failed", message: "no valid answer" }, result: null });
    const b = area({ answer: () => Promise.reject(new Error("docker is gone")) });
    expect(await b.ended((await b.post("design_spec", { repo: "acme/app", link: LINK })).body.id)).toMatchObject({ state: "failed", error: { error: "job_failed", message: "docker is gone" } });
  });

  it("asked to stop reaches the run it started", async () => {
    let release = () => {};
    const a = area({ answer: () => new Promise((_, fail) => (release = () => fail(new Error("aborted")))) });
    const { body } = await a.post("design_spec", { repo: "acme/app", link: LINK });
    await vi.waitFor(() => expect(a.run).toHaveBeenCalled());
    expect(await a.send("DELETE", `/jobs/${body.id}`)).toMatchObject({ status: 202, body: { state: "running" } });
    expect(a.run.mock.calls[0]![2].aborted).toBe(true);
    release();
    expect(await a.ended(body.id)).toMatchObject({ state: "cancelled" });
  });

  it("no one knows is 404, and a restart leaves none running", async () => {
    const a = area({ answer: () => new Promise(() => {}) });
    for (const id of ["nope", "0d3b8a4e-6f61-4f0e-9d8d-0c9d1b3f0001"]) {
      expect(await a.get(`/jobs/${id}`)).toMatchObject({ status: 404, body: { error: "not_found" } });
      expect(await a.send("DELETE", `/jobs/${id}`)).toMatchObject({ status: 404 });
    }
    const { body } = await a.post("design_spec", { repo: "acme/app", link: LINK });
    await vi.waitFor(() => expect(a.run).toHaveBeenCalled());
    const next = area();
    await next.loops.find((l) => l.name === "jobs")!.start();
    expect((await next.get(`/jobs/${body.id}`)).body).toMatchObject({ state: "failed", error: { error: "interrupted" } });
    const rows = JSON.stringify(await db.query("select * from jobs"));
    expect(rows, "the input is not kept").not.toContain("figma");
  });
});
