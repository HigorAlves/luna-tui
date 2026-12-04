// The stream's area mounted on the real app over a real database: an artifact's href answers its bytes, behind
// the token; a run's log pages; and the area's loops start and stop, more than once.
import { TestPipeline } from "@hardness/testing/pipeline";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { TaskDetail } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { createApp } from "@hardness/adapters/http";
import { Bus } from "@hardness/adapters/http";
import { toTask } from "@hardness/adapters/http";
import { repoSecrets } from "@hardness/adapters/credentials";
import { repoSlug } from "@hardness/adapters/graph";
import { noContainerLogs } from "@hardness/application/ops";
import { Pipeline } from "@hardness/application/pipeline";
import { PgTaskStore } from "@hardness/adapters/persistence";
import { StubStages } from "@hardness/application/pipeline";
import { TEST_DATABASE_URL, freshTestDatabase } from "@hardness/testing/database";
import { until } from "@hardness/testing/sse";
import { streamArea } from "../stream.ts";

let db: DataSource;
let state: string;
let home: string;
let pipeline: Pipeline;
let bus: Bus;

beforeAll(async () => {
  db = await freshTestDatabase();
  state = mkdtempSync(join(realpathSync(tmpdir()), "stream-area-"));
  home = mkdtempSync(join(realpathSync(tmpdir()), "stream-area-home-"));
});
afterAll(async () => {
  await db.destroy();
  for (const dir of [state, home]) rmSync(dir, { recursive: true, force: true });
});
beforeEach(async () => {
  await db.query("truncate tasks, task_tombstones cascade");
  pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true });
  bus = new Bus();
});

const area = () => streamArea({ db, databaseUrl: TEST_DATABASE_URL, bus, pipeline, stateDir: state, serialize: async (row) => toTask(row), machineSecrets: () => ({ JIRA: "machine-secret-1" }), repoSecrets: repoSecrets({ home }), containers: noContainerLogs() });
const app = () => {
  const built = createApp({ db, pipeline, bus, access: { host: "127.0.0.1", port: 4317, token: "s3cret" } });
  built.route("/", area().routes);
  return built;
};
const get = (path: string, token = true) => app().request(path, { headers: token ? { authorization: "Bearer s3cret" } : {} });

/** A run that ended, with an artifact and a log that carries both kinds of secret. */
async function ran() {
  const store = new PgTaskStore(db);
  const task = await pipeline.createTask({ title: "a", repoPath: "/r/shop" });
  const run = await store.insertStageRun({ taskId: task.id, stage: "triage", attempt: 1 });
  const dir = join(state, "runs", run);
  mkdirSync(join(dir, "files"), { recursive: true });
  writeFileSync(join(dir, "files", "shot.png"), "bytes");
  writeFileSync(join(dir, "run-log.jsonl"), `${JSON.stringify({ at: "2026-12-01T10:00:00.000000000Z", text: "machine-secret-1 repo-secret-1" })}\n`);
  await store.insertArtifact({ taskId: task.id, stageRunId: run, kind: "screenshot", path: join(dir, "files", "shot.png"), label: "a shot", sha256: "x" });
  await store.updateStageRun(run, { status: "passed", outcome: "pass", transcriptPath: null, outputCommit: null, ended: true });
  const secrets = join(home, ".config", "hardness", "secrets", repoSlug("/r/shop"));
  mkdirSync(secrets, { recursive: true });
  writeFileSync(join(secrets, "DB_URL"), "repo-secret-1", { mode: 0o600 });
  return { task, run };
}

describe("the stream's area", () => {
  it("answers the bytes an artifact's href names, with the token alone", async () => {
    const { task } = await ran();
    const detail = (await (await get(`/tasks/${task.id}`)).json()) as TaskDetail;
    const [artifact] = detail.artifacts;
    expect(artifact).toMatchObject({ name: "shot.png", label: "a shot", href: `/tasks/${task.id}/artifacts/${artifact!.id}` });
    expect(artifact!.path).toContain("shot.png");
    const response = await get(artifact!.href);
    expect([response.status, await response.text()]).toEqual([200, "bytes"]);
    expect((await get(artifact!.href, false)).status).toBe(401);
  });

  it("pages a run's log, clean of the machine's and the repository's secrets", async () => {
    const { task, run } = await ran();
    const response = await get(`/tasks/${task.id}/runs/${run}/log`);
    expect(await response.json()).toEqual({ lines: [{ n: 1, at: "2026-12-01T10:00:00.000000000Z", text: "[secret:JIRA] [secret:DB_URL]" }], next: null });
    const other = await pipeline.createTask({ title: "b" });
    expect((await get(`/tasks/${other.id}/runs/${run}/log`)).status).toBe(404);
  });

  it("publishes what is committed while its loops run, and can be started again", async () => {
    const [feed] = area().loops;
    const said: string[] = [];
    bus.subscribe((m) => void (m.type === "task.updated" && said.push(m.task.title)));
    for (const title of ["one", "two"]) {
      await feed!.start();
      await new PgTaskStore(db).createTask({ title, description: "", criteria: [], repoPath: null, source: null });
      await until(() => said.includes(title), title);
      await feed!.stop();
    }
    await new PgTaskStore(db).createTask({ title: "three", description: "", criteria: [], repoPath: null, source: null });
    await new Promise((resolve) => setTimeout(resolve, 80));
    expect(said).toEqual(["one", "two"]);
  });
});
