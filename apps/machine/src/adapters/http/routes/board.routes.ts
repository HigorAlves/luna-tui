// The board's routes: a batch of tickets, a move (from Intake only: start or cancel), a ticket's session, and the budgets.
import { type BatchResult, BudgetScope, COLUMNS, type Column, type TaskState } from "@hardness/contracts";

import type { IdempotencyStore } from "../../../application/idempotency.ts";
import type { Budgets } from "../../../application/budgets.ts";
import type { PlannerNews } from "../../../application/entity-messages.ts";
import type { Pipeline } from "../../../application/pipeline.ts";
import { Refusal, checkFresh } from "../../../application/refusal.ts";
import type { Sessions } from "../../../application/sessions.ts";
import { boardFactsOf } from "../../../domain/board-facts.ts";
import { moveOf } from "../../../domain/board-moves.ts";
import { type TaskRow, TaskMovedError } from "../../../domain/task.ts";
import { LocalSessionError, TransitionError } from "../../../domain/transition.ts";
import { idempotent } from "../idempotency.ts";
import { withCurrent } from "../if-match.ts";
import { createOpenApiRouter } from "../openapi/router.ts";
import * as r from "./board.openapi.ts";
import { type Serialize, BadRequest, checkStages, taskId } from "./kit.ts";
import { answerRefusals, requireIfMatch } from "./preconditions.ts";

export interface BoardRouteDeps {
  pipeline: Pick<Pipeline, "get" | "glance" | "createBatch" | "start" | "archive">;
  sessions: Sessions;
  budgets: Budgets;
  news: PlannerNews;
  serialize: Serialize;
  /** The table of `Idempotency-Key`s; absent, a move takes none. */
  idempotency?: IdempotencyStore;
}

const DRAFT: ReadonlySet<TaskState> = new Set<TaskState>(["draft"]);

type Start = BatchResult["tickets"][number]["start"];

export function boardRoutes({ pipeline, sessions, budgets, news, serialize, idempotency }: BoardRouteDeps) {
  const app = createOpenApiRouter();
  answerRefusals(app);
  const shown = async (row: TaskRow) => {
    await news.task(row.id);
    return serialize(row);
  };

  /** A row's start: one that has started already, stops at a gate or waits for another ticket is started; only a refusal is not. */
  const startRow = async (task: TaskRow): Promise<Start> => {
    if (task.state !== "draft") return { ok: true, state: task.state };
    try {
      return { ok: true, state: (await pipeline.start(task.id)).state };
    } catch (error) {
      if (error instanceof Refusal || error instanceof LocalSessionError) return { ok: false, error: error.code, message: error.message };
      const now = await pipeline.get(task.id).catch(() => null);
      // Another request started it meanwhile.
      if (error instanceof TransitionError && now && now.state !== "draft") return { ok: true, state: now.state };
      if (error instanceof TransitionError) return { ok: false, error: "invalid_transition", message: error.message };
      console.error(`could not start task ${task.id} of a batch`, error);
      return { ok: false, error: "internal", message: "the ticket was made, and could not be started" };
    }
  };

  app.openapi(r.batchRoute, async (c) => {
    const { tickets } = c.req.valid("json");
    for (const row of tickets) checkStages(row.stages ?? {});
    const made = await pipeline.createBatch(tickets.map(({ start: _start, ...order }) => order));
    const out: BatchResult["tickets"] = [];
    for (const [i, { task, created }] of made.entries()) {
      const { ref, start } = tickets[i]!;
      out.push({ ref, id: task.id, number: task.number ?? null, created, start: start === true ? await startRow(task) : null });
      await news.task(task.id);
    }
    return c.json({ tickets: out }, 201);
  });

  // A retry of a move with the same `Idempotency-Key` is answered what the first one was, before `If-Match` would call it stale.
  if (idempotency) app.on("POST", "/tasks/:id/move", idempotent(idempotency, "POST /tasks/{id}/move"));
  app.openapi(r.moveRoute, async (c) => {
    const id = taskId(c);
    const match = requireIfMatch(c);
    const { to, confirm } = c.req.valid("json");
    if (!(COLUMNS as readonly string[]).includes(to)) throw new BadRequest(`to must be one of ${COLUMNS.join(", ")}`);
    const row = await pipeline.get(id);
    const current = async () => serialize(await pipeline.get(id));
    await withCurrent(current, async () => checkFresh(row.fieldSeq, ["state", "gate", "session"], match));
    const glance = await pipeline.glance(id);
    const move = moveOf(boardFactsOf(row, glance.gate, glance.hold), to as Column);
    if (!move.command) throw new Refusal(409, "illegal_move", move.reason!, { current: await current() });
    if (move.confirm !== null && confirm !== true) throw new Refusal(428, "precondition_required", move.confirm);
    const moved = await (move.command.kind === "start" ? pipeline.start(id) : cancel(id));
    return c.json(await shown(moved), 200);
  });

  /** A draft a person moved to Done: archived as `cancelled`, only while it is still a draft (409 once another request started it). */
  const cancel = async (id: string): Promise<TaskRow> => {
    try {
      return await pipeline.archive(id, "cancelled", { onlyFrom: DRAFT });
    } catch (error) {
      if (error instanceof TaskMovedError || error instanceof TransitionError) throw new Refusal(409, "illegal_move", "Only a draft is cancelled.", { current: await serialize(await pipeline.get(id)) });
      throw error;
    }
  };

  app.openapi(r.takeSessionRoute, async (c) => {
    const { task, taken } = await sessions.take(taskId(c), c.req.valid("json"));
    return c.json(await (taken ? shown(task) : serialize(task)), taken ? 201 : 200);
  });
  app.openapi(r.reportSessionRoute, async (c) => c.json(await shown(await sessions.report(taskId(c), c.req.valid("json"))), 200));
  app.openapi(r.releaseSessionRoute, async (c) => {
    await news.task((await sessions.release(taskId(c), c.req.valid("json"))).id);
    return c.body(null, 204);
  });
  app.openapi(r.finishSessionRoute, async (c) => c.json(await shown(await sessions.finish(taskId(c), c.req.valid("json"))), 200));
  app.openapi(r.handoffRoute, async (c) => c.json(await shown(await sessions.handoff(taskId(c), c.req.valid("json"))), 200));

  const scopeOf = (name: string): BudgetScope => {
    const scope = BudgetScope.safeParse(name);
    if (!scope.success) throw new BadRequest(`a budget's scope is project or day, not ${name.slice(0, 40)}`);
    return scope.data;
  };
  app.openapi(r.listBudgetsRoute, async (c) => c.json({ budgets: await budgets.list() }, 200));
  app.openapi(r.setBudgetRoute, async (c) => {
    const rev = requireIfMatch(c);
    return c.json(await budgets.set(scopeOf(c.req.param("scope")), c.req.param("id"), c.req.valid("json").limitUsd, rev), 200);
  });
  app.openapi(r.raiseBudgetRoute, async (c) => {
    const budget = await budgets.raise(scopeOf(c.req.param("scope")), c.req.param("id"), c.req.valid("json").limitUsd);
    return c.json({ budget }, 200);
  });
  return app;
}
