// The board's routes: a batch of tickets, a drag, a ticket's session, and the budgets.
import { type BatchResult, BudgetScope, COLUMNS, type Column } from "@hardness/contracts";

import type { Budgets } from "../../../application/budgets.ts";
import type { PlannerNews } from "../../../application/entity-messages.ts";
import type { Pipeline } from "../../../application/pipeline.ts";
import { Refusal, checkFresh, notFound } from "../../../application/refusal.ts";
import type { Sessions } from "../../../application/sessions.ts";
import { boardFactsOf } from "../../../domain/board-facts.ts";
import { moveOf } from "../../../domain/board-moves.ts";
import type { TaskRow } from "../../../domain/task.ts";
import { LocalSessionError, TransitionError } from "../../../domain/transition.ts";
import { createOpenApiRouter } from "../openapi/router.ts";
import * as r from "./board.openapi.ts";
import { type Serialize, BadRequest, checkStages, taskId } from "./kit.ts";
import { answerRefusals, requireIfMatch, withCurrent } from "./preconditions.ts";

export interface BoardRouteDeps {
  pipeline: Pick<Pipeline, "get" | "glance" | "createBatch" | "start" | "decide">;
  sessions: Sessions;
  budgets: Budgets;
  news: PlannerNews;
  serialize: Serialize;
}

type Start = BatchResult["tickets"][number]["start"];

export function boardRoutes({ pipeline, sessions, budgets, news, serialize }: BoardRouteDeps) {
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

  app.openapi(r.moveRoute, async (c) => {
    const id = taskId(c);
    const match = requireIfMatch(c);
    const { to, gate, confirm, reason, approver } = c.req.valid("json");
    if (!(COLUMNS as readonly string[]).includes(to)) throw new BadRequest(`to must be one of ${COLUMNS.join(", ")}`);
    const row = await pipeline.get(id);
    const current = async () => serialize(await pipeline.get(id));
    await withCurrent(async () => checkFresh(row.fieldSeq, ["state", "gate", "session"], match), current);
    const glance = await pipeline.glance(id);
    const move = moveOf(boardFactsOf(row, glance.gate, glance.hold), to as Column);
    if (!move.command) throw new Refusal(409, "illegal_move", move.reason!, { current: await current() });
    const { command } = move;
    if (command.kind === "decide") {
      if (gate === undefined) throw new Refusal(428, "precondition_required", "this move decides a gate: send the gate's id as `gate`");
      if (gate !== glance.gate?.id) throw new Refusal(409, "stale_gate", "the gate you answered is not the open one", { current: await current() });
      if (command.needsReason && reason === undefined) throw new Refusal(400, "reason_required", "this move sends the ticket back: say why in `reason`");
    }
    if (move.confirm !== null && confirm !== true) throw new Refusal(428, "precondition_required", move.confirm);
    const moved = await (command.kind === "start"
      ? pipeline.start(id)
      : command.kind === "decide"
        ? pipeline.decide(id, command.decision, reason, undefined, { gate: gate!, ...(approver ? { approver } : {}) })
        : command.kind === "finish"
          ? sessions.finish(id, { force: true })
          : command.kind === "release"
            ? sessions.release(id, { force: true })
            : sessions.handoff(id, { force: true }));
    return c.json(await shown(moved), 200);
  });

  app.openapi(r.takeSessionRoute, async (c) => {
    const { task, taken } = await sessions.take(taskId(c), c.req.valid("json"));
    return c.json(await (taken ? shown(task) : serialize(task)), taken ? 201 : 200);
  });
  app.openapi(r.reportSessionRoute, async (c) => c.json(await shown(await sessions.report(taskId(c), c.req.valid("json"))), 200));
  app.openapi(r.releaseSessionRoute, async (c) => {
    await news.task((await sessions.release(taskId(c), c.req.valid("json"))).id);
    return c.body(null, 204);
  });
  app.openapi(r.handoffRoute, async (c) => c.json(await shown(await sessions.handoff(taskId(c), c.req.valid("json"))), 200));

  const scopeOf = (name: string): BudgetScope => {
    const scope = BudgetScope.safeParse(name);
    if (!scope.success) throw notFound(`budget scope ${name}`);
    return scope.data;
  };
  app.openapi(r.listBudgetsRoute, async (c) => c.json({ budgets: await budgets.list() }, 200));
  app.openapi(r.setBudgetRoute, async (c) => {
    const rev = requireIfMatch(c);
    return c.json(await budgets.set(scopeOf(c.req.param("scope")), c.req.param("id"), c.req.valid("json").limitUsd, rev), 200);
  });
  app.openapi(r.raiseBudgetRoute, async (c) => {
    const { limitUsd, gate } = c.req.valid("json");
    const { budget, task } = await budgets.raise(scopeOf(c.req.param("scope")), c.req.param("id"), limitUsd, gate);
    return c.json({ budget, task: task ? await serialize(task) : null }, 200);
  });
  return app;
}
