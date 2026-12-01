// A run's logs and the bytes it left, over HTTP (RFC 0014).
import type { Context } from "hono";
import { streamSSE } from "hono/streaming";
import { z } from "zod";

import type { RunFiles, ServedFile } from "../../../application/run-files.ts";
import { NoLogError, type RunLogs } from "../../../application/run-logs.ts";
import { fileResponse } from "../file-response.ts";
import { createOpenApiRouter } from "../openapi/router.ts";
import { HttpProblem } from "../problem.ts";
import { BadRequest, PING_EVERY_MS, taskId } from "./kit.ts";
import * as r from "./run-files.openapi.ts";

/** How many logs may be followed at once: each is a process on the host. */
const MAX_WATCHERS = 32;
/** A client that takes nothing for this long is gone, whatever its connection says. */
const STALLED_MS = 30_000;

export interface RunFilesRouteDeps {
  logs: RunLogs;
  files: RunFiles;
  /** Rejects with the 404 of a task that is not there. */
  taskExists(id: string): Promise<unknown>;
  maxWatchers?: number;
  stalledMs?: number;
  pingMs?: number;
}

function whole(name: string, value: string | undefined): number | undefined {
  if (value === undefined) return undefined;
  if (!/^\d{1,12}$/.test(value)) throw new BadRequest(`${name} must be a number, got "${value.slice(0, 40)}"`);
  return Number(value);
}

/** A run id is a UUID; anything else is a run the task does not have. */
function runId(c: Context): string {
  const id = c.req.param("runId") ?? "";
  if (!z.uuid().safeParse(id).success) throw new HttpProblem(404, "no_log", "the task has no such run");
  return id;
}

async function orNoLog<T>(read: () => Promise<T>): Promise<T> {
  try {
    return await read();
  } catch (error) {
    if (error instanceof NoLogError) throw new HttpProblem(404, "no_log", error.message);
    throw error;
  }
}

/** What an OpenAPI handler may answer with besides its typed bodies: bytes, a range of them, or an event stream. */
const raw = (response: Response) => response as never;

export function runFilesRoutes(deps: RunFilesRouteDeps) {
  const { logs, files, taskExists, maxWatchers = MAX_WATCHERS, stalledMs = STALLED_MS, pingMs = PING_EVERY_MS } = deps;
  const app = createOpenApiRouter();
  let watchers = 0;

  app.openapi(r.listLogsRoute, async (c) => {
    const id = taskId(c);
    await taskExists(id);
    return c.json({ logs: await orNoLog(() => logs.list(id, runId(c))) }, 200);
  });

  app.openapi(r.readLogRoute, async (c) => {
    const id = taskId(c);
    const run = runId(c);
    const from = whole("from", c.req.query("from"));
    const limit = whole("limit", c.req.query("limit"));
    await taskExists(id);
    const log = c.req.query("log");
    return c.json(await orNoLog(() => logs.page(id, run, { ...(log === undefined ? {} : { log }), ...(from === undefined ? {} : { from }), ...(limit === undefined ? {} : { limit }), signal: c.req.raw.signal })), 200);
  });

  app.openapi(r.streamLogRoute, async (c) => {
    const id = taskId(c);
    const run = runId(c);
    const after = whole("Last-Event-ID", c.req.header("last-event-id")) ?? whole("after", c.req.query("after")) ?? 0;
    await taskExists(id);
    if (watchers >= maxWatchers) throw new HttpProblem(429, "too_many_watchers", `${maxWatchers} logs are followed already`);
    const log = c.req.query("log");
    const stop = new AbortController();
    const lines = await orNoLog(() => logs.follow(id, run, { ...(log === undefined ? {} : { log }), after, signal: stop.signal }));
    watchers++;
    return raw(
      streamSSE(c, async (stream) => {
        stream.onAbort(() => stop.abort());
        /** Sends one event; a client that takes none of it in time is dropped, and what it followed with it. */
        const send = async (event: string, data: object, n?: number): Promise<void> => {
          let timer: NodeJS.Timeout | undefined;
          const stalled = new Promise<"stalled">((resolve) => {
            timer = setTimeout(() => resolve("stalled"), stalledMs);
          });
          const sent = await Promise.race([stream.writeSSE({ event, data: JSON.stringify(data), ...(n === undefined ? {} : { id: String(n) }) }), stalled]);
          clearTimeout(timer);
          if (sent === "stalled") stop.abort();
        };
        const ping = setInterval(() => void send("ping", {}), pingMs);
        try {
          for await (const line of lines) {
            await send("line", line, line.n);
            if (stop.signal.aborted) break;
          }
          if (!stop.signal.aborted) await send("end", {});
        } finally {
          clearInterval(ping);
          watchers--;
          stop.abort();
        }
      }),
    );
  });

  const send = async (c: Context, file: ServedFile | null) => {
    if (!file) throw new HttpProblem(404, "no_file", "the machine has no such file");
    return raw(await fileResponse(c, file, file.name));
  };

  app.openapi(r.artifactRoute, async (c) => {
    const id = taskId(c);
    await taskExists(id);
    return send(c, await files.artifact(id, c.req.param("artifactId")));
  });

  app.openapi(r.listEvidenceRoute, async (c) => {
    const id = taskId(c);
    await taskExists(id);
    const evidence = await files.evidence(id);
    if (!evidence) throw new HttpProblem(404, "no_evidence", "the task has no evidence kept here");
    return c.json(evidence, 200);
  });

  app.openapi(r.evidenceFileRoute, async (c) => {
    const id = taskId(c);
    const index = c.req.param("index");
    await taskExists(id);
    return send(c, /^\d{1,6}$/.test(index) ? await files.evidenceFile(id, c.req.param("sha"), Number(index)) : null);
  });

  return app;
}
