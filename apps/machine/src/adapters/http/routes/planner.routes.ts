// The planner's routes: its entities, a ticket's plan fields, its comments and its subtasks.
import { type Planner, plannerEntity, streamEntity } from "../../../application/planner.ts";
import type { PlannerNews } from "../../../application/entity-messages.ts";
import { Suggestions } from "../../../application/suggestions.ts";
import type { Pipeline } from "../../../application/pipeline.ts";
import { edited } from "../edited-by.ts";
import { withCurrent } from "../if-match.ts";
import { createOpenApiRouter } from "../openapi/router.ts";
import { type Serialize, taskId } from "./kit.ts";
import * as r from "./planner.openapi.ts";
import { answerRefusals, requireIfMatch, requireKey } from "./preconditions.ts";

export interface PlannerRouteDeps {
  planner: Planner;
  pipeline: Pick<Pipeline, "get" | "noteSessionEdit" | "notePersonEdit" | "settleSuggestion">;
  serialize: Serialize;
  news: Pick<PlannerNews, "task">;
}

export function plannerRoutes({ planner, pipeline, serialize, news }: PlannerRouteDeps) {
  const app = createOpenApiRouter();
  answerRefusals(app);
  const task = async (id: string) => serialize(await pipeline.get(id));
  const suggestions = new Suggestions({ pipeline, planner, plan: async (id) => task(id), changed: news.task });

  app.openapi(r.setPlanFieldsRoute, async (c) => {
    const id = taskId(c);
    const match = requireIfMatch(c);
    const fields = c.req.valid("json");
    // What reaches a run: the recipe (its own, or its project's) and the labels its text names. A day or an estimate marks nothing.
    const reaches = (["recipeId", "projectId", "labels"] as const).filter((field) => fields[field] !== undefined);
    const set = () => planner.setPlan(id, fields, match);
    await withCurrent(() => task(id), () => (reaches.length > 0 ? edited(c, pipeline, id, reaches, set) : set()));
    return c.json(await task(id), 200);
  });

  app.openapi(r.acceptSuggestionRoute, async (c) => {
    const id = taskId(c);
    const match = requireIfMatch(c);
    await withCurrent(() => task(id), () => suggestions.accept(id, c.req.valid("json"), match));
    return c.json(await task(id), 200);
  });
  app.openapi(r.dismissSuggestionRoute, async (c) => {
    const id = taskId(c);
    await suggestions.dismiss(id);
    return c.json(await task(id), 200);
  });

  app.openapi(r.listPlannerRoute, async (c) => c.json(await planner.list(streamEntity(c.req.param("entity")), c.req.valid("query").taskId), 200));
  app.openapi(r.createPlannerRoute, async (c) => {
    const entity = plannerEntity(c.req.param("entity"));
    const keyed = await requireKey(c);
    return c.json(await planner.create(entity, c.req.valid("json"), keyed), 201);
  });
  app.openapi(r.editPlannerRoute, async (c) => {
    const entity = plannerEntity(c.req.param("entity"));
    const id = c.req.param("id");
    const match = requireIfMatch(c);
    return c.json(await withCurrent(() => planner.current(entity, id), () => planner.edit(entity, id, c.req.valid("json"), match)), 200);
  });
  app.openapi(r.removePlannerRoute, async (c) => {
    await planner.remove(plannerEntity(c.req.param("entity")), c.req.param("id"));
    return c.body(null, 204);
  });

  app.openapi(r.listCommentsRoute, async (c) => {
    const id = (await pipeline.get(taskId(c))).id;
    return c.json({ comments: await planner.comments(id) }, 200);
  });
  app.openapi(r.addCommentRoute, async (c) => {
    const id = taskId(c);
    const keyed = await requireKey(c);
    return c.json(await planner.comment(id, c.req.valid("json"), keyed), 201);
  });
  app.openapi(r.editCommentRoute, async (c) => {
    const id = taskId(c);
    const comment = c.req.param("commentId");
    const match = requireIfMatch(c);
    return c.json(await withCurrent(() => planner.current("comment", comment), () => planner.editComment(id, comment, c.req.valid("json"), match)), 200);
  });
  app.openapi(r.removeCommentRoute, async (c) => {
    await planner.removeChild("comment", taskId(c), c.req.param("commentId"));
    return c.body(null, 204);
  });

  app.openapi(r.listSubtasksRoute, async (c) => {
    const id = (await pipeline.get(taskId(c))).id;
    return c.json({ subtasks: await planner.subtasks(id) }, 200);
  });
  app.openapi(r.addSubtaskRoute, async (c) => {
    const id = taskId(c);
    const keyed = await requireKey(c);
    return c.json(await edited(c, pipeline, id, ["subtasks"], () => planner.subtask(id, c.req.valid("json"), keyed), { theirs: false }), 201);
  });
  app.openapi(r.editSubtaskRoute, async (c) => {
    const id = taskId(c);
    const subtask = c.req.param("subtaskId");
    const match = requireIfMatch(c);
    return c.json(await withCurrent(() => planner.current("subtask", subtask), () => edited(c, pipeline, id, ["subtasks"], () => planner.editSubtask(id, subtask, c.req.valid("json"), match), { theirs: false })), 200);
  });
  app.openapi(r.removeSubtaskRoute, async (c) => {
    const id = taskId(c);
    await edited(c, pipeline, id, ["subtasks"], () => planner.removeChild("subtask", id, c.req.param("subtaskId")), { theirs: false });
    return c.body(null, 204);
  });
  return app;
}
