// Tickets and the planner (RFC 0014, B3): what the pipeline is built with, and the area's routes and loops. `main.ts` wires it through the `areas` list.
import type { PlannerSettings, StreamMessage } from "@hardness/contracts";
import { PlannerSettings as PlannerSettingsSchema } from "@hardness/contracts";
import type { Hono } from "hono";
import type { DataSource } from "typeorm";

import type { Bus } from "../../adapters/http/bus.ts";
import { boardRoutes } from "../../adapters/http/routes/board.routes.ts";
import type { Serialize } from "../../adapters/http/routes/kit.ts";
import { plannerRoutes } from "../../adapters/http/routes/planner.routes.ts";
import { PgBudgetStore } from "../../adapters/persistence/budget-store.ts";
import { PgPlannerStore } from "../../adapters/persistence/planner-store.ts";
import { PgTaskStore } from "../../adapters/persistence/task-store.ts";
import { Budgets } from "../../application/budgets.ts";
import { type ChangeLog, noChangeLog } from "../../application/changes.ts";
import type { PlannerMessage, PlannerNews } from "../../application/entity-messages.ts";
import type { Pipeline, PipelineOptions } from "../../application/pipeline.ts";
import { PlannerClock } from "../../application/planner-clock.ts";
import { Planner } from "../../application/planner.ts";
import { Recipes } from "../../application/recipes.ts";
import { SessionPrs, type SessionPrReader } from "../../application/session-prs.ts";
import { Sessions } from "../../application/sessions.ts";
import { Ticker } from "../../application/ticker.ts";
import { monthStartIn } from "../../domain/planner-days.ts";

export interface TicketStoreDeps {
  db: DataSource;
  /** The stream's log of entity changes. */
  changes?: ChangeLog;
  /** `settings/planner`'s values. */
  settings?: () => Promise<PlannerSettings>;
  now?: () => Date;
}

export const defaultPlannerSettings = async (): Promise<PlannerSettings> => PlannerSettingsSchema.parse({});

/** What stands under the pipeline: made before it, since it is built with the budgets and the recipes. */
export function ticketStores({ db, changes = noChangeLog(), settings = defaultPlannerSettings }: TicketStoreDeps) {
  const tasks = new PgTaskStore(db, { changes });
  const planner = new PgPlannerStore(db, changes);
  const budgets = new PgBudgetStore(db, changes);
  const recipes = new Recipes(planner, async (id) => (await tasks.planRows([id])).get(id) ?? null, async (id) => (await tasks.getTask(id))?.number ?? null);
  const pipelineOptions = {
    changes,
    budgets: { store: budgets, monthStart: async (now: Date) => monthStartIn((await settings()).timeZone, now) },
    recipes,
  } satisfies Partial<PipelineOptions>;
  return { tasks, planner, budgets, settings, pipelineOptions };
}

export interface TicketsAreaDeps {
  stores: ReturnType<typeof ticketStores>;
  pipeline: Pipeline;
  bus: Bus;
  serialize: Serialize;
  /** Reads a session's pull request on GitHub; absent, none is read and no merge closes a session's ticket. */
  prReader?: SessionPrReader;
  prIntervalMs?: number;
  repos?: () => Promise<Array<{ path: string; repo: string }>>;
  /** The address of a checkout, for the rows from before `task.repo`. */
  repoOf?: (repoPath: string) => Promise<string | null>;
  /** Carries the planner's messages until the stream knows them; by default they go on the bus as they are. */
  send?: (message: PlannerMessage) => void;
  now?: () => Date;
}

export interface Loop {
  start(): void;
  stop(): void;
}

const DAY_MS = 86_400_000;
/** How long a deleted id and an idempotency answer are kept. */
const KEEP_DAYS = 30;

export function ticketsArea({ stores, pipeline, bus, serialize, prReader, prIntervalMs = 60_000, repos, repoOf, send, now }: TicketsAreaDeps): { routes: Hono[]; loops: Loop[]; sessions: Sessions; planner: Planner; budgets: Budgets; clock: PlannerClock } {
  const news: PlannerNews = {
    send: send ?? ((message) => bus.publish(message as unknown as StreamMessage)),
    task: async (id) => {
      const row = await pipeline.get(id).catch(() => null);
      if (!row) return;
      const task = await serialize(row);
      bus.publish({ type: "task.updated", task, seq: task.seq });
    },
  };
  const sessions = new Sessions(pipeline, now);
  const clock = new PlannerClock({ store: stores.planner, pipeline, settings: stores.settings, news, ...(now ? { now } : {}) });
  const planner = new Planner(stores.planner, news, () => void clock.pass());
  const budgets = new Budgets({ store: stores.budgets, pipeline, planner: stores.planner, news, ...(repos ? { repos } : {}) });
  const prune = new Ticker(() => void stores.planner.prune(KEEP_DAYS).catch((error: unknown) => console.error("could not prune the planner", error)), DAY_MS);
  /** Once at boot: rows from before `task.repo` take their checkout's address. */
  const addressed: Loop = {
    start: () => void (async () => {
      for (const path of repoOf ? await stores.tasks.unaddressedRepos() : []) {
        const repo = await repoOf!(path).catch(() => null);
        if (repo) await stores.tasks.addressRepo(path, repo);
      }
    })().catch((error: unknown) => console.error("could not address the tasks' repositories", error)),
    stop: () => {},
  };
  const prs = prReader ? new SessionPrs({ reader: prReader, held: async () => (await pipeline.list()).filter((t) => t.state === "in_session"), sessions, changed: news.task, intervalMs: prIntervalMs }) : null;
  return {
    routes: [plannerRoutes({ planner, pipeline, serialize }), boardRoutes({ pipeline, sessions, budgets, news, serialize })] as unknown as Hono[],
    loops: [addressed, clock, prune, ...(prs ? [prs] : [])],
    sessions,
    planner,
    budgets,
    clock,
  };
}
