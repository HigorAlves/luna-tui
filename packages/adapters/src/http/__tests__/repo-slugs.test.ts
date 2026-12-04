// The repository routes take `owner/name` (and `host/owner/name`) beside the absolute path, with the shapes they had.
import { mkdtempSync, realpathSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { EconomyConfig } from "@hardness/contracts";
import { describe, expect, it, vi } from "vitest";

import { type Economy, noEconomy } from "@hardness/application/economy";
import type { ConfigProofs } from "@hardness/application/projects";
import { areaApp } from "@hardness/testing/area-app";
import { designRoutes } from "../design.ts";
import { economyRoutes } from "../routes/economy/economy.routes.ts";
import type { RouteDeps } from "../routes/kit.ts";
import { reposRoutes } from "../routes/projects/repos.routes.ts";

const REPO = realpathSync(mkdtempSync(join(tmpdir(), "repo-slugs-")));
const resolveRepo = async (given: string) => (/^(github\.com\/)?acme\/app$/.test(given) ? REPO : null);
const SLUGS = ["acme/app", "github.com/acme/app", REPO];
const deps = (over: Partial<RouteDeps>) => ({ knownRepos: async () => [REPO], chatRepos: async () => [REPO], resolveRepo, ...over }) as RouteDeps;

describe("the repository routes", () => {
  it("approve a base by either name, and answer the one they were given", async () => {
    const approveBase = vi.fn(async (repo: string) => (repo === REPO ? { ok: true as const } : { ok: false as const, reason: "the machine does not know that repository" }));
    const { send } = areaApp({ routes: reposRoutes(deps({ approveBase })) });
    for (const repo of SLUGS) expect(await send("POST", "/repos/base/approve", { repo, base: "node:24" })).toEqual({ status: 200, body: { repo, base: "node:24", approved: true } });
    expect(approveBase.mock.calls).toEqual(SLUGS.map(() => [REPO, "node:24"]));
    expect(await send("POST", "/repos/base/approve", { repo: "acme/other", base: "node:24" })).toMatchObject({ status: 400, body: { error: "invalid_request" } });
  });

  it("prove a luna.yaml by either name", async () => {
    const start = vi.fn(async (repoPath: string) => ({ id: "j", repoPath, state: "running" as const, startedAt: "t" }));
    const { send } = areaApp({ routes: reposRoutes(deps({ configProofs: { start } as unknown as ConfigProofs })) });
    for (const repoPath of SLUGS) expect((await send("POST", "/repos/config/prove", { repoPath })).status).toBe(202);
    expect(start.mock.calls).toEqual(SLUGS.map(() => [REPO]));
  });

  it("set a repository up by either name, and make no card for a name they do not know", async () => {
    const setupRepo = vi.fn((_: string) => Promise.reject(new Error("the card is not what is tested")));
    const { send } = areaApp({ routes: reposRoutes(deps({ pipeline: { setupRepo } as never })) });
    for (const repoPath of SLUGS) await send("POST", "/repos/setup", { repoPath });
    expect(setupRepo.mock.calls).toEqual(SLUGS.map(() => [REPO]));
    expect(await send("POST", "/repos/setup", { repoPath: "acme/other" })).toMatchObject({ status: 400, body: { message: "the machine does not know acme/other" } });
    expect(setupRepo).toHaveBeenCalledTimes(3);
  });

  it("propose a config by either name", async () => {
    const pipeline = { configChoices: async () => ({}), declinedConfigChanges: async () => [] } as never;
    const forRepo = vi.fn(async () => ({}));
    const { send } = areaApp({ routes: reposRoutes(deps({ pipeline, repoSignals: { forRepo } as never, clock: () => new Date() })) });
    for (const repo of SLUGS) expect((await send("POST", "/repos/proposals", { repo, candidates: {} })).status).toBe(200);
    expect(forRepo.mock.calls.map((call) => (call as unknown[])[0])).toEqual(SLUGS.map(() => REPO));
    expect((await send("POST", "/repos/proposals", { repo: "acme/other", candidates: {} })).status).toBe(400);
  });
});

it("the economy routes take either name, and refuse one they do not know as before", async () => {
  const asked: string[] = [];
  const port: Economy = { ...noEconomy(), status: async (repo) => (asked.push(repo), { envelopes: {}, guard: [], cost: { exec: 0, overhead: 0, overheadShare: 0, overheadUnpriced: 0 } }), importRuns: async (repo) => (asked.push(repo), 1) };
  const { send, get } = areaApp({ routes: economyRoutes(deps({ economy: { port, knownRepos: async () => [REPO], configOf: async () => ({ guard: { envelope_min_samples: 3 } }) as EconomyConfig } })) });
  for (const repo of SLUGS) {
    expect((await get(`/economy?repo=${encodeURIComponent(repo)}`)).status).toBe(200);
    expect(await send("POST", "/economy/import", { repo })).toEqual({ status: 200, body: { runs: 1 } });
  }
  expect(new Set(asked)).toEqual(new Set([REPO]));
  expect((await get("/economy?repo=acme/other")).status).toBe(400);
});

it("the design routes take either name, and a name that leads outside the known repositories is unknown", async () => {
  const run = vi.fn(async () => ({ answer: { frames: [], tokens: { color: [], type: [], spacing: [], radius: [] }, components: [], a11yNotes: [], missing: [], confidence: 0.8 }, usage: {} }));
  const body = (repo: string) => ({ repo, link: "https://www.figma.com/design/AbCdEf0123456789/Shop?node-id=12-34" });
  const { send } = areaApp({ routes: designRoutes({ runs: { run } as never, chatRepos: async () => [REPO], qaImage: true, resolveRepo }) });
  for (const repo of SLUGS) await send("POST", "/design/spec", body(repo));
  expect(run).toHaveBeenCalledTimes(3);
  expect((await send("POST", "/design/spec", body("acme/other"))).status).toBe(404);
  const outside = areaApp({ routes: designRoutes({ runs: { run } as never, chatRepos: async () => [], qaImage: true, resolveRepo }) });
  expect((await outside.send("POST", "/design/spec", body("acme/app"))).status, "resolving is not knowing").toBe(404);
});
