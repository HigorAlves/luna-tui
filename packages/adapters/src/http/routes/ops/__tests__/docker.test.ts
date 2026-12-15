// `GET /docker/usage` and `POST /docker/cleanup`: the usage as the use case reads it, and a cleanup started as a person's `docker_cleanup` job.
import type { DockerUsage, Job, JobInput } from "@hardness/contracts";
import type { FloorDeps, Jobs } from "@hardness/application/ops";
import { describe, expect, it } from "vitest";

import { opsRoutes } from "../ops.routes.ts";

const usage: DockerUsage = {
  kinds: {
    images: { totalBytes: 3, reclaimableBytes: 1, machineBytes: 2 },
    buildCache: { totalBytes: 4, reclaimableBytes: 2, machineBytes: null },
    volumes: { totalBytes: 5, reclaimableBytes: 0, machineBytes: 1 },
    containers: { totalBytes: 0, reclaimableBytes: 0, machineBytes: 0 },
  },
  totalBytes: 12,
  lastRun: null,
  running: false,
};

function app() {
  const started: Array<{ input: JobInput; key: string }> = [];
  const job: Job = { id: "j1", kind: "docker_cleanup", state: "queued", createdAt: "2026-12-16T00:00:00.000Z", startedAt: null, finishedAt: null, error: null, result: null };
  const jobs = { start: async (input: JobInput, key: string) => (started.push({ input, key }), job) } as unknown as Jobs;
  return { routes: opsRoutes({ floor: {} as FloorDeps, jobs, docker: { usage: async () => usage } }), started };
}

describe("the Docker routes", () => {
  it("answers the usage", async () => {
    const response = await app().routes.request("/docker/usage");
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual(usage);
  });

  it("starts a person's cleanup job, a dry run when asked", async () => {
    const { routes, started } = app();
    const response = await routes.request("/docker/cleanup", { method: "POST", headers: { "content-type": "application/json", "idempotency-key": "k1" }, body: JSON.stringify({ dryRun: true }) });
    expect(response.status).toBe(202);
    expect(await response.json()).toMatchObject({ id: "j1", kind: "docker_cleanup" });
    expect(started).toEqual([{ input: { kind: "docker_cleanup", input: { dryRun: true, trigger: "person" } }, key: "k1" }]);
  });

  it("wants an Idempotency-Key", async () => {
    const response = await app().routes.request("/docker/cleanup", { method: "POST", headers: { "content-type": "application/json" }, body: "{}" });
    expect(response.status).toBe(428);
  });
});
