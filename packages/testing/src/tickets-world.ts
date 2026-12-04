// The tickets area over a test database, as `main.ts` will wire it: the pipeline with stub stages, the app, the area's routes, and what the stream was told.
import { TestPipeline } from "./pipeline.ts";
import { randomUUID } from "node:crypto";

import type { PlannerSettings, StreamMessage, Task } from "@hardness/contracts";
import { PlannerSettings as PlannerSettingsSchema } from "@hardness/contracts";
import type { DataSource } from "typeorm";

import { createApp } from "@hardness/adapters/http";
import { Bus } from "@hardness/adapters/http";
import { PgIdempotencyStore } from "@hardness/adapters/persistence";
import { toTask } from "@hardness/adapters/http";
import type { EntityChange } from "@hardness/application/tasks";
import { Pipeline, type PipelineOptions } from "@hardness/application/pipeline";
import { StubStages } from "@hardness/application/pipeline";
import { ticketStores, ticketsArea } from "../../../apps/machine/src/bootstrap/areas/tickets.ts";
import type { TaskRow } from "@hardness/domain/tasks";
import { PREVIEW_ON } from "./policies.ts";

export interface Answer {
  status: number;
  // biome-ignore lint/suspicious/noExplicitAny: a test reads the fields it checks
  body: any;
}

export function ticketsWorld(db: DataSource, options: { pipeline?: Partial<PipelineOptions>; settings?: Partial<PlannerSettings>; now?: () => Date; repos?: () => Promise<Array<{ path: string; repo: string }>> } = {}) {
  const stubs = new StubStages();
  const changes: EntityChange[] = [];
  const messages: StreamMessage[] = [];
  const bus = new Bus();
  bus.subscribe((message) => messages.push(message));
  const stores = ticketStores({ db, changes: { record: async (_tx, change) => void changes.push(change) }, settings: async () => ({ ...PlannerSettingsSchema.parse({}), ...options.settings }) });
  const build = () =>
    new TestPipeline(db, stubs.runnerFor, {
      inline: true,
      policies: { for: async () => PREVIEW_ON },
      hasConfig: () => true,
      checkoutOf: async (repo) => (repo === "github.com/acme/app" ? "/repos/app" : null),
      repoOf: async (path) => (path === "/repos/app" ? "github.com/acme/app" : null),
      ...stores.pipelineOptions,
      ...options.pipeline,
    });
  const pipeline = build();
  const serialize = async (row: TaskRow): Promise<Task> => toTask(row, await pipeline.taskUsage(row.id), null, await pipeline.glance(row.id), pipeline.budgetOf(row));
  /** What GitHub says of a pull request, by its number; any other is open on the branch `luna/14`. */
  const prs = new Map<number, { state: "open" | "merged" | "closed"; head: string | null; headRepo: string | null } | null>();
  const prReader = {
    facts: async (repo: string, number: number) => (prs.has(number) ? prs.get(number)! : { state: "open" as const, head: "luna/14", headRepo: repo.split("/").slice(1).join("/") }),
    state: async (_repo: string, number: number) => prs.get(number)?.state ?? ("open" as const),
  };
  const area = ticketsArea({ stores, pipeline, bus, serialize, prReader, idempotency: new PgIdempotencyStore(db), ...(options.now ? { now: options.now } : {}), ...(options.repos ? { repos: options.repos } : {}) });
  const app = createApp({ db, pipeline, bus });
  app.route("/", area.routes);

  const call = async (method: string, path: string, body?: unknown, headers: Record<string, string> = {}): Promise<Answer> => {
    const response = await app.request(path, { method, ...(body === undefined ? {} : { body: JSON.stringify(body) }), headers: { ...(body === undefined ? {} : { "content-type": "application/json" }), ...headers } });
    const text = await response.text();
    return { status: response.status, body: text === "" ? null : JSON.parse(text) };
  };
  const key = () => ({ "idempotency-key": randomUUID() });
  const at = (seq: number) => ({ "if-match": String(seq) });
  const task = async (id: string): Promise<Task> => (await call("GET", `/tasks/${id}`)).body.task;
  const ticket = async (body: object = {}, headers?: Record<string, string>): Promise<Task> => {
    const made = await call("POST", "/tasks", { title: "Fix the cart", source: { kind: "luna", by: "person" }, ...body }, headers);
    if (made.status !== 201) throw new Error(`POST /tasks answered ${made.status}: ${JSON.stringify(made.body)}`);
    return made.body;
  };
  const project = async (prefix = "LUNA", over: object = {}) => (await call("POST", "/planner/project", { name: prefix, prefix, ...over }, key())).body as { id: string; seq: number };
  const spend = (taskId: string, usd: number, startedAt = new Date()) => db.query("insert into stage_runs (task_id, stage, attempt, status, cost_usd, started_at, ended_at) values ($1, 'triage', 1, 'passed', $2, $3, $3)", [taskId, usd, startedAt]);
  return { prs, stubs, changes, messages, stores, pipeline, rebuild: build, area, call, key, at, task, ticket, project, spend };
}

export const emptyPlanner = (db: DataSource) => db.query("truncate tasks, task_tombstones, planner_items, project_counters, budgets, idempotency_keys, pack_runs cascade");
