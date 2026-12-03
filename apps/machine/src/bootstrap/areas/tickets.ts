// Tickets and the planner (RFC 0015, B3): what the pipeline is built with, and the area's routes and loops. `main.ts` wires it through the `areas` list.
import type { PlannerSettings, StreamMessage } from "@hardness/contracts";
import { PlannerSettings as PlannerSettingsSchema } from "@hardness/contracts";
import type { DataSource } from "typeorm";

import type { Bus } from "../../../../../packages/adapters/src/http/bus.ts";
import type { Area, AreaLoop } from "../../../../../packages/adapters/src/http/area.ts";
import { createOpenApiRouter } from "../../../../../packages/adapters/src/http/openapi/router.ts";
import { refusalAnswer } from "../../../../../packages/adapters/src/http/routes/preconditions.ts";
import { boardRoutes } from "../../../../../packages/adapters/src/http/routes/tasks/board.routes.ts";
import type { Serialize } from "../../../../../packages/adapters/src/http/routes/kit.ts";
import { plannerRoutes } from "../../../../../packages/adapters/src/http/routes/tickets/planner.routes.ts";
import { PgBudgetStore } from "../../../../../packages/adapters/src/persistence/tickets/budget-store.ts";
import { PgPlannerStore } from "../../../../../packages/adapters/src/persistence/tickets/planner-store.ts";
import { PgTaskStore } from "../../../../../packages/adapters/src/persistence/tasks/task-store.ts";
import { Budgets } from "../../../../../packages/application/src/tickets/budgets.ts";
import { type ChangeLog, noChangeLog } from "../../../../../packages/application/src/tasks/changes.ts";
import type { PlannerMessage, PlannerNews } from "../../../../../packages/application/src/tickets/entity-messages.ts";
import type { IdempotencyStore } from "../../../../../packages/application/src/ops/idempotency.ts";
import type { Pipeline, PipelineOptions } from "../../../../../packages/application/src/pipeline/pipeline.ts";
import { PlannerClock } from "../../../../../packages/application/src/tickets/planner-clock.ts";
import { Planner } from "../../../../../packages/application/src/tickets/planner.ts";
import { TicketHints } from "../../../../../packages/application/src/planning/hints.ts";
import { Recipes } from "../../../../../packages/application/src/pipeline/recipes.ts";
import { SessionPrs, type SessionPrReader } from "../../../../../packages/application/src/tickets/session-prs.ts";
import { Sessions } from "../../../../../packages/application/src/tickets/sessions.ts";
import { Ticker } from "../../../../../packages/application/src/inbox/ticker.ts";
import { monthStartIn } from "../../../../../packages/domain/src/tickets/planner-days.ts";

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
    hints: new TicketHints(planner, async (id) => (await tasks.planRows([id])).get(id) ?? null),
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
  /** Whether there is an account to read as; absent, yes. */
  prReady?: () => boolean;
  /** The table of `Idempotency-Key`s a move is kept under; absent, a move takes none. */
  idempotency?: IdempotencyStore;
  prIntervalMs?: number;
  repos?: () => Promise<Array<{ path: string; repo: string }>>;
  /** The address of a checkout, for the rows from before `task.repo`. */
  repoOf?: (repoPath: string) => Promise<string | null>;
  /** Carries the planner's messages until the stream knows them; by default they go on the bus as they are. */
  send?: (message: PlannerMessage) => void;
  /** `settings/planner.enabled`, which the clock goes by; absent, on. */
  enabled?: () => boolean;
  now?: () => Date;
}

const DAY_MS = 86_400_000;
/** How long a deleted id and an idempotency answer are kept. */
const KEEP_DAYS = 30;

export function ticketsArea({ stores, pipeline, bus, serialize, prReader, prReady, prIntervalMs = 60_000, repos, repoOf, send, enabled, now, idempotency }: TicketsAreaDeps): Area & { loops: readonly AreaLoop[]; routes: NonNullable<Area["routes"]>; sessions: Sessions; planner: Planner; budgets: Budgets; clock: PlannerClock } {
  const news: PlannerNews = {
    send: send ?? ((message) => bus.publish(message as unknown as StreamMessage)),
    task: async (id) => {
      const row = await pipeline.get(id).catch(() => null);
      if (!row) return;
      const task = await serialize(row);
      bus.publish({ type: "task.updated", task, seq: task.seq });
    },
  };
  const sessions = new Sessions(pipeline, now, prReader ? { facts: (repo, number) => prReader.facts(repo, number), held: async () => (await pipeline.list()).filter((t) => t.state === "in_session"), repoOf: async (task) => task.repo ?? (task.repoPath && repoOf ? await repoOf(task.repoPath).catch(() => null) : null) } : null);
  const clock = new PlannerClock({ store: stores.planner, pipeline, settings: stores.settings, news, ...(enabled ? { enabled } : {}), ...(now ? { now } : {}) });
  const planner = new Planner(stores.planner, news, () => void clock.pass());
  const budgets = new Budgets({ store: stores.budgets, pipeline, planner: stores.planner, news, ...(repos ? { repos } : {}) });
  let pruned: Promise<unknown> = Promise.resolve();
  const prune = new Ticker(() => void (pruned = stores.planner.prune(KEEP_DAYS).catch((error: unknown) => console.error("could not prune the planner", error))), DAY_MS);
  let addressing: Promise<unknown> = Promise.resolve();
  /** Once at boot: rows from before `task.repo` take their checkout's address. */
  const addressed: AreaLoop = {
    name: "ticket addresses",
    start: () => void (addressing = (async () => {
      for (const path of repoOf ? await stores.tasks.unaddressedRepos() : []) {
        const repo = await repoOf!(path).catch(() => null);
        if (repo) await stores.tasks.addressRepo(path, repo);
      }
    })().catch((error: unknown) => console.error("could not address the tasks' repositories", error))),
    stop: () => {},
    settled: () => addressing,
  };
  const prs = prReader ? new SessionPrs({ reader: prReader, held: async () => (prReady?.() === false ? [] : await pipeline.list()).filter((t) => t.state === "in_session"), sessions, changed: news.task, intervalMs: prIntervalMs }) : null;
  return {
    id: "tickets",
    routes: createOpenApiRouter().route("/", plannerRoutes({ planner, pipeline, serialize, news })).route("/", boardRoutes({ pipeline, sessions, budgets, news, serialize, ...(idempotency ? { idempotency } : {}) })),
    loops: [
      addressed,
      { name: "planner clock", gate: "planner", start: () => clock.start(), stop: () => clock.stop(), settled: () => clock.settled() },
      { name: "planner prune", start: () => prune.start(), stop: () => prune.stop(), settled: () => pruned },
      ...(prs ? [{ name: "session pull requests", gate: "github" as const, start: () => prs.start(), stop: () => prs.stop(), settled: () => prs.settled() }] : []),
    ],
    // A refusal may come from any route that starts a ticket (`no_checkout`), not only from this area's own.
    onError: refusalAnswer,
    sessions,
    planner,
    budgets,
    clock,
  };
}
