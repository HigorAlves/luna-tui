// The routes of logs and files over fakes: every answer held to the document, resumption, and a watcher that
// goes away in each of the ways one does.
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { TaskNotFoundError, type ArtifactRow, type StageRunRow } from "@hardness/domain/tasks";
import { RunFiles } from "@hardness/application/ops";
import { LiveRuns, RunLogs, keepRunLog } from "@hardness/application/ops";
import { sse, until } from "@hardness/testing/sse";
import { fsPort } from "../../../../fs/index.ts";
import { responseConformance, violations } from "../../../openapi/conformance.ts";
import { createOpenApiRouter } from "../../../openapi/router.ts";
import { HttpProblem, problemOf } from "../../../problem.ts";
import { BadRequest, fail } from "../../kit.ts";
import { runFilesRoutes, type RunFilesRouteDeps } from "../run-files.routes.ts";

const TASK = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const RUN = "11111111-1111-4111-8111-111111111111";
const base = `/tasks/${TASK}/runs/${RUN}`;
let state: string;
let status: StageRunRow["status"];
let live: LiveRuns;
let output: string[];
let readers: number;
let artifacts: ArtifactRow[];
const open: Array<() => Promise<void>> = [];
const dir = () => {
  const path = join(state, "runs", RUN);
  mkdirSync(join(path, "files"), { recursive: true });
  return path;
};

beforeEach(() => {
  state = mkdtempSync(join(realpathSync(tmpdir()), "run-files-http-"));
  status = "running";
  live = new LiveRuns();
  output = [];
  readers = 0;
  artifacts = [];
});
afterEach(async () => {
  await Promise.all(open.splice(0).map((close) => close()));
  rmSync(state, { recursive: true, force: true });
});

const app = (over: Partial<RunFilesRouteDeps> = {}) => {
  const runsOf = async () => [{ id: RUN, status } as StageRunRow];
  const root = createOpenApiRouter();
  root.use(responseConformance(root, (v) => violations.push(v)));
  root.onError((error, c) => {
    if (error instanceof HttpProblem) return problemOf(c, error);
    if (error instanceof TaskNotFoundError) return fail(c, 404, "not_found", error.message);
    if (error instanceof BadRequest) return fail(c, 400, "invalid_request", error.message);
    return fail(c, 500, "internal", error.message);
  });
  root.route("/", runFilesRoutes({
    logs: new RunLogs({
      stateDir: state, fs: fsPort, runsOf, repoOf: async () => null, live, machineSecrets: () => ({}), repoSecrets: async () => ({}), pollMs: 5,
      containers: {
        async *read(_container, { follow, signal }) {
          readers++;
          try {
            for (let i = 0; !signal.aborted; ) {
              if (i < output.length) yield { at: "2026-12-01T10:00:00.000000000Z", text: output[i++]! };
              else if (!follow) return;
              else await new Promise((resolve) => setTimeout(resolve, 2));
            }
          } finally {
            readers--;
          }
        },
      },
    }),
    files: new RunFiles({ stateDir: state, fs: fsPort, artifactsOf: async () => artifacts, runsOf, evidenceShaOf: async () => null, packOf: async () => null, runFolders: async () => [] }),
    taskExists: async (id) => {
      if (id !== TASK) throw new TaskNotFoundError(id);
    },
    ...over,
  }));
  return root;
};
const get = (path: string, headers: Record<string, string> = {}) => app().request(path, { headers });

describe("GET …/log", () => {
  it("pages a kept log", async () => {
    status = "passed";
    await keepRunLog(dir(), "2026-12-01T10:00:00.000000000Z a\n2026-12-01T10:00:01.000000000Z b\n", (t) => t);
    expect(await (await get(`${base}/log?from=1&limit=1`)).json()).toEqual({ lines: [{ n: 1, at: "2026-12-01T10:00:00.000000000Z", text: "a" }], next: 2 });
    expect(await (await get(`${base}/log?from=2`)).json()).toMatchObject({ lines: [{ n: 2 }], next: null });
    expect(await (await get(`${base}/logs`)).json()).toEqual({ logs: [{ log: "main", live: false }] });
  });
  it.each([
    [`${base}/log`, 404, "no_log"],
    [`${base}/log?log=../x`, 404, "no_log"],
    [`/tasks/${TASK}/runs/..%2f..%2fetc/log`, 404, "no_log"],
    [`/tasks/${TASK}/runs/nope/log`, 404, "no_log"],
    [`/tasks/bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb/runs/${RUN}/log`, 404, "not_found"],
    [`/tasks/nope/runs/${RUN}/logs`, 404, "not_found"],
    [`${base}/log?from=-1`, 400, "invalid_request"],
    [`${base}/log?limit=x`, 400, "invalid_request"],
    [`${base}/log/stream?after=x`, 400, "invalid_request"],
    [`${base}/log/stream`, 404, "no_log"],
  ])("%s is %i %s", async (path, code, error) => {
    status = "failed";
    const response = await get(path);
    expect([response.status, await response.json()]).toMatchObject([code, { error }]);
  });
});

describe("GET …/log/stream", () => {
  const watch = (path = `${base}/log/stream`, headers: Record<string, string> = {}, over: Partial<RunFilesRouteDeps> = {}) => {
    const stream = sse(() => app(over).request(path, { headers }));
    open.push(stream.close);
    return stream;
  };
  it("sends each line with its number as the id, and ends when the run does", async () => {
    const entry = live.start(dir(), { container: "c", redact: (t) => t });
    output = ["a", "b"];
    const stream = watch();
    await until(() => stream.messages.length === 2, "two lines");
    expect(stream.messages[1]).toEqual({ event: "line", id: "2", n: 2, at: "2026-12-01T10:00:00.000000000Z", text: "b" });
    entry.end();
    status = "passed";
    await keepRunLog(dir(), "2026-12-01T10:00:00.000000000Z a\n2026-12-01T10:00:00.000000000Z b\n2026-12-01T10:00:00.000000000Z c\n", (t) => t);
    await stream.close();
    const rest = watch(`${base}/log/stream`, { "last-event-id": "2" });
    await rest.ended;
    expect(rest.messages.map((m) => [m.event, m.id])).toEqual([["line", "3"], ["end", undefined]]);
    const query = watch(`${base}/log/stream?after=3`);
    await query.ended;
    expect(query.messages.map((m) => m.event)).toEqual(["end"]);
  });
  it("ends what it follows when the client leaves", async () => {
    live.start(dir(), { container: "c", redact: (t) => t });
    output = ["a"];
    const stream = watch();
    await until(() => stream.messages.length === 1 && readers === 1, "a reader");
    await stream.close();
    await until(() => readers === 0, "its end");
  });
  it("ends what it follows when the client stays and takes nothing", async () => {
    live.start(dir(), { container: "c", redact: (t) => t });
    output = Array.from({ length: 50 }, () => "x".repeat(10_000));
    const response = await app({ stalledMs: 20 }).request(`${base}/log/stream`);
    await until(() => readers === 1, "a reader");
    await until(() => readers === 0, "its end");
    await response.body?.cancel();
  });
  it("pings while nothing is written, and drops a client that does not take the ping", async () => {
    live.start(dir(), { container: "c", redact: (t) => t });
    const stream = watch(`${base}/log/stream`, {}, { pingMs: 5 });
    await until(() => stream.messages.some((m) => m.event === "ping"), "a ping");
    await stream.close();
    await until(() => readers === 0, "its end");
    const silent = await app({ pingMs: 5, stalledMs: 10 }).request(`${base}/log/stream`);
    await until(() => readers === 1, "a reader");
    await until(() => readers === 0, "its end");
    await silent.body?.cancel();
  });
  it("is 429 past the number that may be followed, and free again once one leaves", async () => {
    live.start(dir(), { container: "c", redact: (t) => t });
    output = ["a"];
    const one = app({ maxWatchers: 1 });
    const first = sse(() => one.request(`${base}/log/stream`));
    open.push(first.close);
    await until(() => first.messages.length === 1, "the first");
    const second = await one.request(`${base}/log/stream`);
    expect([second.status, await second.json()]).toMatchObject([429, { error: "too_many_watchers" }]);
    await first.close();
    await until(() => readers === 0, "its end");
    const third = sse(() => one.request(`${base}/log/stream`));
    open.push(third.close);
    await until(() => third.messages.length === 1, "the third");
  });
});

describe("GET …/artifacts/{id}", () => {
  it("sends the row's file, whole or a range, as a download", async () => {
    const path = join(dir(), "files", "shot.png");
    writeFileSync(path, "0123456789");
    artifacts = [{ id: "a1", stageRunId: RUN, taskId: TASK, kind: "screenshot", path, label: "", sha256: "", createdAt: new Date() }];
    const response = await get(`/tasks/${TASK}/artifacts/a1`);
    expect([response.status, response.headers.get("content-type"), response.headers.get("content-disposition"), await response.text()]).toEqual([200, "image/png", 'attachment; filename="shot.png"', "0123456789"]);
    const part = await get(`/tasks/${TASK}/artifacts/a1`, { range: "bytes=2-3" });
    expect([part.status, await part.text()]).toEqual([206, "23"]);
    expect((await get(`/tasks/${TASK}/artifacts/a1`, { range: "bytes=50-" })).status).toBe(416);
  });
  it.each(["nope", "..%2f..%2fetc%2fpasswd", "%2fetc%2fpasswd"])("%s is 404 no_file", async (id) => {
    const response = await get(`/tasks/${TASK}/artifacts/${id}`);
    expect([response.status, await response.json()]).toMatchObject([404, { error: "no_file" }]);
  });
  it("is 404 for a file elsewhere, said as one that is not there", async () => {
    artifacts = [{ id: "a1", stageRunId: RUN, taskId: TASK, kind: "screenshot", path: "/etc/passwd", label: "", sha256: "", createdAt: new Date() }];
    const response = await get(`/tasks/${TASK}/artifacts/a1`);
    expect([response.status, JSON.stringify(await response.json())]).toEqual([404, expect.not.stringContaining("/etc")]);
  });
});

describe("GET …/evidence", () => {
  it.each([`/tasks/${TASK}/evidence`, `/tasks/${TASK}/evidence/abc/0`, `/tasks/${TASK}/evidence/abc/..`, `/tasks/${TASK}/evidence/abc/-1`])("%s is 404 with no pack", async (path) => {
    expect((await get(path)).status).toBe(404);
  });
});
