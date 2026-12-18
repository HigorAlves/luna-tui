import { TestPipeline } from "@hardness/testing/pipeline";
import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { previewOn } from "@hardness/testing/policies";

import type { EngineId, StageOutput } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import type { Credentials, SandboxResult, SandboxRun } from "@hardness/application/shared";
import { buildPackRuns } from "../stages.ts";
import { StubStages } from "@hardness/application/pipeline";
import { freshTestDatabase } from "@hardness/testing/database";
import { PgPackRunStore } from "@hardness/adapters/persistence";
import { Bus, createApp } from "@hardness/adapters/http";

let db: DataSource;

beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("delete from pack_runs");
});

const chat = { source: "teams", me: { id: "8f2c", name: "Higor" }, items: [{ id: "chat:19:a", place: "Rafa Souza", kind: "dm", author: "Rafa Souza", isBot: false, text: "approve the rollout today?" }] };
const verdict = { id: "chat:19:a", priority: "P0", category: "request", expectsReply: true, summary: "approve the rollout today", why: "Rafa waits on it", draft: "Approved.", refs: [], deadline: null };

const output = (over: Partial<StageOutput> = {}): StageOutput => ({
  schema: 3, ok: true, outcome: "pass", summary: "", answer: { items: [verdict] }, needsInput: null, requested: [], findings: [], artifacts: [], slices: { done: 0, total: 0 }, commit: null,
  usage: { turns: 1, costUsd: 0.0031, durationMs: 4200, model: "gpt-6-luna" }, error: null, rateLimited: false, resetsAt: null, ...over,
});

const sandboxOf = (body: StageOutput) => async (run: SandboxRun): Promise<SandboxResult> => {
  mkdirSync(join(run.runDir, "out"), { recursive: true });
  writeFileSync(join(run.runDir, "out", "result.json"), JSON.stringify(body));
  return { exitCode: 0, timedOut: false, aborted: false, transcriptPath: "" };
};

const credentials = (missing: EngineId[] = []): Credentials => ({
  check: async (engine) => (missing.includes(engine) ? { available: false, reason: "no Codex login" } : { available: true }),
  prepare: async () => ({ env: {}, mounts: [], release: async () => {} }),
});

const post = (app: ReturnType<typeof createApp>, body: unknown, client?: string, signal?: AbortSignal) =>
  app.request("/runs", { method: "POST", headers: { "content-type": "application/json", ...(client ? { "x-luna-client": client } : {}) }, body: JSON.stringify(body), ...(signal ? { signal } : {}) });

describe("POST /runs", () => {
  it("goes by the asked engine's own credential: with no Claude credential a codex:luna call runs and a claude one is 409; 503 only with MACHINE_AGENTS=off", async () => {
    const pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
    const config = { agents: true, runnerImage: "img", stateDir: mkdtempSync(join(tmpdir(), "runs-http-")) };
    const deps = { credentials: credentials(["claude:haiku", "claude:sonnet", "claude:opus"]), store: new PgPackRunStore(db), sandbox: sandboxOf(output()), log: () => {} };
    const app = createApp({ db, pipeline, bus: new Bus(), runs: buildPackRuns(config, deps) });
    expect((await post(app, { pack: "chat_triage", engine: "codex:luna", context: { chat } })).status).toBe(200);
    const claude = await post(app, { pack: "chat_triage", context: { chat } });
    expect(claude.status).toBe(409);
    expect(((await claude.json()) as { error: string }).error).toBe("no_credential");
    expect(buildPackRuns({ ...config, agents: false }, deps)).toBeUndefined();
  });
});
