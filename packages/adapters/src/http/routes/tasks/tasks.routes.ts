// Tasks: the cards, their edits, gates and actions.
import { TransitionError } from "@hardness/domain/tasks";
import { NoWorktreeError } from "@adapters/git/diff.ts";
import { toApproval, toArtifact, toEvent, toStageRun, toTask } from "../../serialize.ts";
import { edited, sessionWrites } from "../../edited-by.ts";
import { ifMatch, withCurrent } from "../../if-match.ts";
import { createOpenApiRouter } from "../../openapi/router.ts";
import { IDEMPOTENCY_KEY_MAX, RECENT_EVENTS, BadRequest, taskId, checkStages, type RouteDeps } from "../kit.ts";
import * as r from "./tasks.openapi.ts";
import { answerRefusals } from "../preconditions.ts";
import { Refusal } from "@hardness/application/tickets";
import { localPr } from "@hardness/application/github";
import { PgPlannerStore } from "@adapters/persistence/tickets/planner-store.ts";
import { toComment } from "@hardness/application/tickets";
import { decodeCursor, encodeCursor, journeyOf, pageOf } from "@hardness/domain/tasks";
import { criteriaStatusOf, enginesViewOf, planViewOf, questionsViewOf, testsViewOf } from "@hardness/domain/tasks";

export function tasksRoutes(deps: RouteDeps) {
  const { pipeline, bus, watcher, taskDiff, sla, slaAll, shipView, livePr, policies, runs, serialize, db, clock } = deps;
  const app = createOpenApiRouter();
  answerRefusals(app);
  app.openapi(r.listTasksRoute, async (c) => {
    // Read before the rows, so it is never past what the list shows: a client connects with `since` from here, and what changed meanwhile is replayed.
    c.header("X-Luna-Seq", String(await pipeline.lastSeq()));
    const [rows, usage] = await Promise.all([pipeline.list(), pipeline.usageByTask()]);
    const glances = await pipeline.glances(rows.map((row) => row.id));
    const clocks = slaAll ? await slaAll(rows) : new Map(await Promise.all(rows.map(async (row) => [row.id, sla ? await sla(row) : null] as const)));
    return c.json(rows.map((row) => toTask(row, usage.get(row.id) ?? null, clocks.get(row.id) ?? null, glances.get(row.id) ?? null, pipeline.budgetOf(row))), 200);
  });

  /** A work order: with an `Idempotency-Key`, a retry answers the task already made (200); `start` starts it too. */
  app.openapi(r.createTaskRoute, async (c) => {
    const input = c.req.valid("json");
    checkStages(input.stages ?? {});
    const key = c.req.header("idempotency-key");
    if (key !== undefined && (key.length === 0 || key.length > IDEMPOTENCY_KEY_MAX)) {
      throw new BadRequest(`Idempotency-Key must be 1 to ${IDEMPOTENCY_KEY_MAX} characters`);
    }
    const { task, created } = key === undefined ? { task: await pipeline.createTask(input, { client: true }), created: true } : await pipeline.createTaskOnce(input, key, { client: true });
    // A retry may race the first call's start, or follow a first call that died before it: start once.
    const started = input.start && task.state === "draft" ? await pipeline.start(task.id).catch((error: unknown) => {
      if (error instanceof TransitionError) return pipeline.get(task.id);
      // The ticket was made: the refusal says which one, and a retry under the same key answers it.
      if (error instanceof Refusal) throw new Refusal(error.status, error.code, error.message, { ...error.extra, taskId: task.id });
      throw error;
    }) : task;
    return c.json(await serialize(started), created ? 201 : 200);
  });

  app.openapi(r.getTaskRoute, async (c) => {
    const id = taskId(c);
    const [task, stageRuns, approvals, events, artifacts, usage, reports, buildProgress] = await Promise.all([
      pipeline.get(id),
      pipeline.stageRuns(id),
      pipeline.approvals(id),
      pipeline.events(id),
      pipeline.artifacts(id),
      pipeline.taskUsage(id),
      pipeline.reports(id),
      pipeline.buildProgress(id),
    ]);
    const ship = (await shipView?.(id).catch(() => null)) ?? null;
    const comments = (await new PgPlannerStore(db).list("comment", id)).rows.map(toComment);
    const tests = testsViewOf(approvals, stageRuns, reports);
    const defaults = (await policies?.for(task.repoPath).catch(() => null))?.engines ?? {};
    return c.json({
      task: await serialize(task, usage),
      stageRuns: stageRuns.map(toStageRun),
      approvals: approvals.map(toApproval),
      events: events.slice(-RECENT_EVENTS).map(toEvent),
      artifacts: artifacts.map(toArtifact),
      reports,
      buildProgress,
      ship,
      pr: localPr({ task, events, ship }),
      plan: planViewOf(approvals, comments),
      tests,
      criteriaStatus: criteriaStatusOf(task, approvals, tests),
      questions: questionsViewOf(approvals, task.record ?? null),
      engines: enginesViewOf(stageRuns, task.stages ?? {}, defaults),
    }, 200);
  });

  /** The live facts of the task's pull request: a light read, kept, within a few seconds. */
  app.openapi(r.taskPrRoute, async (c) => {
    const id = taskId(c);
    const [task, events] = await Promise.all([pipeline.get(id), pipeline.events(id)]);
    const ship = (await shipView?.(id).catch(() => null)) ?? null;
    return c.json(await livePr.read({ task, events, ship }), 200);
  });

  /** Every event, gate, run and comment of the task, as the journey the task page draws; read-only. */
  app.openapi(r.taskTimelineRoute, async (c) => {
    const id = taskId(c);
    const { view, before, limit } = c.req.valid("query");
    const cursor = before === undefined ? null : decodeCursor(before);
    if (before !== undefined && cursor === null) throw new BadRequest("before is not a cursor this timeline gave");
    const [task, events, approvals, runs, comments, glance, queuePosition] = await Promise.all([pipeline.get(id), pipeline.events(id), pipeline.approvals(id), pipeline.stageRuns(id), new PgPlannerStore(db).list("comment", id), pipeline.glance(id), pipeline.queuePosition(id)]);
    const stageClock = (await sla?.(task))?.stage;
    const journey = journeyOf({ task, events, approvals, runs, comments: comments.rows.map(toComment), now: clock(), plan: { estimateMinutes: glance.plan.estimateMinutes, labels: glance.refs.labelRefs.map((l) => l.name) }, limitMs: stageClock ? stageClock.targetSecs * 1000 : null, queuePosition });
    const { stages, nextCursor } = pageOf(journey, { view, before: cursor, limit });
    return c.json({ since: journey.since, totals: journey.totals, stages, next: journey.next, movesBack: journey.movesBack, nextCursor: nextCursor ? encodeCursor(nextCursor) : null }, 200);
  });

  app.openapi(r.updateTaskRoute, async (c) => {
    const id = taskId(c);
    const { editedBy, ...patch } = c.req.valid("json");
    const fields = Object.entries(patch).filter(([, value]) => value !== undefined).map(([field]) => field);
    // Its pull request is held to the ticket's repository: a session that could change that could name any.
    if (sessionWrites(c, editedBy) && (patch.repo !== undefined || patch.repoPath !== undefined) && (await pipeline.get(id)).state === "in_session") throw new Refusal(409, "local_session", "a session cannot move the ticket it holds to another repository");
    await withCurrent(async () => serialize(await pipeline.get(id)), () => edited(c, pipeline, id, fields, () => pipeline.update(id, patch, ifMatch(c)), { editedBy }));
    const task = await serialize(await pipeline.get(id));
    bus.publish({ type: "task.updated", task, seq: task.seq });
    return c.json(task, 200);
  });

  app.openapi(r.editPlanRoute, async (c) => {
    const id = taskId(c);
    const patch = c.req.valid("json");
    await edited(c, pipeline, id, ["plan"], () => pipeline.editPlan(id, patch));
    const task = await serialize(await pipeline.get(id));
    bus.publish({ type: "task.updated", task, seq: task.seq });
    return c.json(task, 200);
  });

  /** A person's correction of the Triage Record while the card waits at a gate: enum values only. */
  app.openapi(r.editRecordRoute, async (c) => {
    const id = taskId(c);
    const patch = c.req.valid("json");
    await edited(c, pipeline, id, ["record"], () => pipeline.editRecord(id, patch));
    const task = await serialize(await pipeline.get(id));
    bus.publish({ type: "task.updated", task, seq: task.seq });
    return c.json(task, 200);
  });

  /** A person's tap: post the open questions where the card came from. Idempotent. */
  app.openapi(r.postQuestionsRoute, async (c) => {
    const id = taskId(c);
    const { task, posted } = await pipeline.postQuestions(id);
    return c.json({ ...(await serialize(task)), posted }, 200);
  });

  app.openapi(r.editCasesRoute, async (c) => {
    const id = taskId(c);
    const { cases } = c.req.valid("json");
    await edited(c, pipeline, id, ["cases"], () => pipeline.editCases(id, cases));
    const task = await serialize(await pipeline.get(id));
    bus.publish({ type: "task.updated", task, seq: task.seq });
    return c.json(task, 200);
  });

  /** Change the engine a pack runs on for this task, until that pack's stage starts. */
  app.openapi(r.editStagesRoute, async (c) => {
    const id = taskId(c);
    const { stages } = c.req.valid("json");
    checkStages(stages);
    const task = await serialize(await pipeline.setStages(id, stages));
    bus.publish({ type: "task.updated", task, seq: task.seq });
    return c.json(task, 200);
  });

  if (taskDiff) {
    /** The branch against its base, one row per file; `?file=<path>` adds that file's patch (404 no_file unless the path is one of the rows). */
    app.openapi(r.taskDiffRoute, async (c) => {
      const task = await pipeline.get(taskId(c));
      if (!task.worktreePath) throw new NoWorktreeError(null);
      const file = c.req.query("file");
      return c.json(await taskDiff(task.worktreePath, task.repoPath, file === undefined || file === "" ? undefined : file), 200);
    });
  }

  app.openapi(r.deleteTaskRoute, async (c) => {
    const id = taskId(c);
    const seq = await pipeline.delete(id);
    await watcher?.close(id);
    bus.publish({ type: "task.deleted", id, seq });
    return c.body(null, 204);
  });

  app.openapi(r.startTaskRoute, async (c) => c.json(await serialize(await pipeline.start(taskId(c))), 200));

  app.openapi(r.answersRoute, async (c) => {
    const id = taskId(c);
    const { answers } = c.req.valid("json");
    return c.json(await serialize(await pipeline.answer(id, answers)), 200);
  });

  /** Approves or sends back whatever the task is waiting on, including an escalation. */
  app.openapi(r.decisionRoute, async (c) => {
    const id = taskId(c);
    const { decision, reason, comment, applyRules, approval, approver, keepWhole, untestable, design, unlockTests, gate, edits } = c.req.valid("json");
    const response = applyRules === undefined && keepWhole === undefined && untestable === undefined && design === undefined && unlockTests === undefined ? undefined : { ...(applyRules === undefined ? {} : { applyRules }), ...(keepWhole === undefined ? {} : { keepWhole }), ...(untestable === undefined ? {} : { untestable }), ...(design === undefined ? {} : { design }), ...(unlockTests === undefined ? {} : { unlockTests }) };
    return c.json(await serialize(await pipeline.decide(id, decision, (reason?.trim() ? reason : comment?.trim() ? comment : reason) ?? undefined, response, { ...(approver ? { approver } : {}), ...(edits ? { edits } : {}), ...((gate ?? approval) !== undefined ? { gate: (gate ?? approval)! } : {}) })), 200);
  });

  /** Corrects the reason an escalation was decided with (the enum only); the card stays at its escalated gate. */
  app.openapi(r.escalationReasonRoute, async (c) => {
    const id = taskId(c);
    const { reason } = c.req.valid("json");
    return c.json(await serialize(await pipeline.correctEscalationReason(id, reason)), 200);
  });

  /** Holds the open escalated gate (the machine will not answer it) or lets it go back to the clock. */
  app.openapi(r.gateHoldRoute, async (c) => {
    const id = taskId(c);
    const { hold } = c.req.valid("json");
    return c.json(await serialize(await pipeline.holdGate(id, hold)), 200);
  });

  /** Exempts a card from the machine's ceiling in money, or gives it one of its own. */
  app.openapi(r.budgetRoute, async (c) => {
    const id = taskId(c);
    return c.json(await serialize(await pipeline.setBudget(id, c.req.valid("json"))), 200);
  });

  /** Ends the task as archived with a reason (duplicate, sla_expired, rejected, not_for_agent, pr_closed). */
  app.openapi(r.archiveRoute, async (c) => {
    const id = taskId(c);
    const { reason } = c.req.valid("json");
    const task = await serialize(await pipeline.archive(id, reason));
    bus.publish({ type: "task.updated", task, seq: task.seq });
    return c.json(task, 200);
  });

  /** Intake's context gate: a person picks the repository or project, or adds text; the card goes back through the check. */
  app.openapi(r.contextRoute, async (c) => {
    const id = taskId(c);
    const task = await serialize(await pipeline.provideContext(id, c.req.valid("json")));
    bus.publish({ type: "task.updated", task, seq: task.seq });
    return c.json(task, 200);
  });

  /** Intake's dedup gate: "duplicate of one", "related to some" or "neither". */
  app.openapi(r.dedupRoute, async (c) => {
    const id = taskId(c);
    const task = await serialize(await pipeline.answerDedup(id, c.req.valid("json")));
    bus.publish({ type: "task.updated", task, seq: task.seq });
    return c.json(task, 200);
  });

  /** A person marks the task as a duplicate of another card: its report merges into it. */
  app.openapi(r.mergeRoute, async (c) => {
    const id = taskId(c);
    const { into } = c.req.valid("json");
    const task = await serialize(await pipeline.merge(id, into));
    bus.publish({ type: "task.updated", task, seq: task.seq });
    return c.json(task, 200);
  });

  /** A person undoes a merge: the duplicate comes back as a new card. */
  app.openapi(r.unmergeRoute, async (c) => {
    const task = await serialize(await pipeline.unmerge(taskId(c)));
    bus.publish({ type: "task.updated", task, seq: task.seq });
    return c.json(task, 200);
  });

  /** A person's thumbs on the card's Evidence Pack: useful or not, with a short note. A card with no pack is a 409 (no_evidence). */
  app.openapi(r.evidenceFeedbackRoute, async (c) => {
    const id = taskId(c);
    const { useful, note } = c.req.valid("json");
    await pipeline.evidenceFeedback(id, { useful, note });
    return c.json(await serialize(await pipeline.get(id)), 200);
  });

  /** A person dismisses one of the findings the last Verify reported, while the card waits at awaiting_ship. */
  app.openapi(r.dismissFindingRoute, async (c) => {
    const id = taskId(c);
    const { reason } = c.req.valid("json");
    await pipeline.dismissFinding(id, c.req.param("findingId").slice(0, 200), reason);
    return c.json(await serialize(await pipeline.get(id)), 200);
  });

  /** A person waives one design finding at the design sign-off, with a kind and a reason (RFC 0013): not at any other gate (409), not a finding the gate does not hold (404). */
  app.openapi(r.waiveDesignFindingRoute, async (c) => {
    const id = taskId(c);
    const input = c.req.valid("json");
    await pipeline.waiveDesignFinding(id, c.req.param("findingId").slice(0, 200), input);
    return c.json(await serialize(await pipeline.get(id)), 200);
  });

  /** A person adds a finding Verify missed. */
  app.openapi(r.addFindingRoute, async (c) => {
    const id = taskId(c);
    await pipeline.addFinding(id, c.req.valid("json"));
    return c.json(await serialize(await pipeline.get(id)), 200);
  });

  app.openapi(r.abortRoute, async (c) => c.json(await serialize(await pipeline.abort(taskId(c))), 200));

  /** Re-runs the stage a task paused in after a usage limit. */
  app.openapi(r.resumeRoute, async (c) => c.json(await serialize(await pipeline.windowReset(taskId(c))), 200));

  /** A card watching its PR runs its route's first stage again now, on the PR's head as it is now (the board's `r` on a card in Ship). */
  app.openapi(r.rewatchRoute, async (c) => c.json(await serialize(await pipeline.rewatchNow(taskId(c))), 200));
  app.openapi(r.restoreRoute, async (c) => c.json(await serialize(await pipeline.restore(taskId(c))), 200));

  /** Removes the task's worktree from disk; the task and its branch stay. */
  app.openapi(r.removeWorktreeRoute, async (c) => c.json(await serialize(await pipeline.removeWorktree(taskId(c), { discard: c.req.query("discard") === "true" })), 200));
  return app;
}
