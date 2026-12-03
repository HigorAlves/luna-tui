// OpenAPI route definitions of the planner (RFC 0015): its entities, a ticket's plan fields, its comments and its subtasks.
import { Comment, CommentAuthor, CommentKind, EditCommentInput, EditSubtaskInput, NewSubtaskInput, PlanFieldsInput, Subtask } from "@hardness/contracts";
import { createRoute, z } from "@hono/zod-openapi";

import { errorResponses, jsonBody, jsonContent, TaskIdParams } from "../../openapi/schemas.ts";
import { TaskSchema } from "../../openapi/task.schema.ts";
import { ByHeader } from "../../edited-by.ts";
import { IfMatchHeader, KeyHeader } from "../preconditions.ts";

const TAGS = ["Planner"];
const ENTITIES = "`project`, `label`, `template`, `recurrence`, `view`, `day`, `focus` or `recipe`";

const ItemSchema = z.object({ id: z.string(), seq: z.number().int() }).catchall(z.unknown()).openapi("PlannerItem");
const EntityParams = z.object({ entity: z.string().openapi({ param: { name: "entity", in: "path" }, example: "project" }) });
const ItemParams = EntityParams.extend({ id: z.string().openapi({ param: { name: "id", in: "path" } }) });
const FieldsBody = z.record(z.string(), z.unknown());

export const setPlanFieldsRoute = createRoute({
  operationId: "setTaskPlanFields", method: "patch", path: "/tasks/{id}/plan-fields", tags: TAGS,
  summary: "Edit a ticket's plan fields",
  description: "Any of the planner's fields; null clears one. 409 `stale_seq` only when a field the body names changed after `If-Match`; `current` is the ticket. A change of project takes the new one's next number. `updatedAt` does not move.",
  request: { params: TaskIdParams, headers: IfMatchHeader.extend(ByHeader.shape), ...jsonBody(PlanFieldsInput) },
  responses: { 200: jsonContent(TaskSchema, "The task after the edit"), ...errorResponses(400, 404, 409, 428) },
});

export const listPlannerRoute = createRoute({
  operationId: "listPlannerItems", method: "get", path: "/planner/{entity}", tags: TAGS,
  summary: "Everything of one planner entity",
  description: `${ENTITIES}; also \`comment\` and \`subtask\`, which take \`?taskId=\`. \`seq\` is the last change in the snapshot the list was read in: the place to read \`/events?since=\` from.`,
  request: { params: EntityParams, query: z.object({ taskId: z.uuid().optional() }) },
  responses: { 200: jsonContent(z.object({ items: z.array(ItemSchema), seq: z.number().int() }), "The items"), ...errorResponses(400, 404) },
});

export const createPlannerRoute = createRoute({
  operationId: "createPlannerItem", method: "post", path: "/planner/{entity}", tags: TAGS,
  summary: "Make a planner item",
  description: `${ENTITIES}. A client \`id\` is allowed (a UUID; a \`day\`'s is the day): one that is in use, or was, is 409 \`id_taken\`. 409 \`prefix_taken\` for a project, 400 \`unknown_template\`, \`unknown_recipe\`, \`unknown_project\` or \`unknown_label\` for what it names.`,
  request: { params: EntityParams, headers: KeyHeader, ...jsonBody(FieldsBody) },
  responses: { 201: jsonContent(ItemSchema, "The item"), ...errorResponses(400, 404, 409, 428) },
});

export const editPlannerRoute = createRoute({
  operationId: "editPlannerItem", method: "patch", path: "/planner/{entity}/{id}", tags: TAGS,
  summary: "Edit a planner item",
  description: "Only the fields given. 409 `stale_seq` when one of them changed after `If-Match`; `current` is the item. The focus log is append only.",
  request: { params: ItemParams, headers: IfMatchHeader, ...jsonBody(FieldsBody) },
  responses: { 200: jsonContent(ItemSchema, "The item after the edit"), ...errorResponses(400, 404, 409, 428) },
});

export const removePlannerRoute = createRoute({
  operationId: "removePlannerItem", method: "delete", path: "/planner/{entity}/{id}", tags: TAGS,
  summary: "Remove a planner item",
  description: "A project or a label that a ticket names is taken off it in the same transaction; the ticket's number stays. The id is never given again.",
  request: { params: ItemParams },
  responses: { 204: { description: "Removed" }, ...errorResponses(400, 404) },
});

const CommentSchema = Comment;
const SubtaskSchema = Subtask;
const CommentBody = z.object({ id: z.uuid().optional(), body: z.string(), kind: CommentKind.optional(), author: CommentAuthor.optional(), name: z.string().nullable().optional() }).openapi("NewComment");
const CommentParams = TaskIdParams.extend({ commentId: z.string().openapi({ param: { name: "commentId", in: "path" } }) });
const SubtaskParams = TaskIdParams.extend({ subtaskId: z.string().openapi({ param: { name: "subtaskId", in: "path" } }) });

export const listCommentsRoute = createRoute({ operationId: "listTaskComments", method: "get", path: "/tasks/{id}/comments", tags: TAGS, summary: "A ticket's comments, oldest first", request: { params: TaskIdParams }, responses: { 200: jsonContent(z.object({ comments: z.array(CommentSchema) }), "The comments"), ...errorResponses(404) } });
export const addCommentRoute = createRoute({ operationId: "addTaskComment", method: "post", path: "/tasks/{id}/comments", tags: TAGS, summary: "Comment on a ticket", description: "The same key and body answers what the first request answered.", request: { params: TaskIdParams, headers: KeyHeader, ...jsonBody(CommentBody) }, responses: { 201: jsonContent(CommentSchema, "The comment"), ...errorResponses(400, 404, 409, 428) } });
export const editCommentRoute = createRoute({ operationId: "editTaskComment", method: "patch", path: "/tasks/{id}/comments/{commentId}", tags: TAGS, summary: "Edit a comment", request: { params: CommentParams, headers: IfMatchHeader, ...jsonBody(EditCommentInput) }, responses: { 200: jsonContent(CommentSchema, "The comment after the edit"), ...errorResponses(400, 404, 409, 428) } });
export const removeCommentRoute = createRoute({ operationId: "removeTaskComment", method: "delete", path: "/tasks/{id}/comments/{commentId}", tags: TAGS, summary: "Remove a comment", request: { params: CommentParams }, responses: { 204: { description: "Removed" }, ...errorResponses(404) } });
export const listSubtasksRoute = createRoute({ operationId: "listTaskSubtasks", method: "get", path: "/tasks/{id}/subtasks", tags: TAGS, summary: "A ticket's subtasks, in order", request: { params: TaskIdParams }, responses: { 200: jsonContent(z.object({ subtasks: z.array(SubtaskSchema) }), "The subtasks"), ...errorResponses(404) } });
export const addSubtaskRoute = createRoute({ operationId: "addTaskSubtask", method: "post", path: "/tasks/{id}/subtasks", tags: TAGS, summary: "Add a subtask", description: "With no `order` it goes last.", request: { params: TaskIdParams, headers: KeyHeader.extend(ByHeader.shape), ...jsonBody(NewSubtaskInput) }, responses: { 201: jsonContent(SubtaskSchema, "The subtask"), ...errorResponses(400, 404, 409, 428) } });
export const editSubtaskRoute = createRoute({ operationId: "editTaskSubtask", method: "patch", path: "/tasks/{id}/subtasks/{subtaskId}", tags: TAGS, summary: "Edit a subtask", request: { params: SubtaskParams, headers: IfMatchHeader.extend(ByHeader.shape), ...jsonBody(EditSubtaskInput) }, responses: { 200: jsonContent(SubtaskSchema, "The subtask after the edit"), ...errorResponses(400, 404, 409, 428) } });
export const removeSubtaskRoute = createRoute({ operationId: "removeTaskSubtask", method: "delete", path: "/tasks/{id}/subtasks/{subtaskId}", tags: TAGS, summary: "Remove a subtask", request: { params: SubtaskParams, headers: ByHeader }, responses: { 204: { description: "Removed" }, ...errorResponses(404) } });

export const SuggestionChoice = z.strictObject({ estimateMinutes: z.boolean().optional().openapi({ description: "Take the suggested hours" }), labels: z.boolean().optional().openapi({ description: "Take the suggested labels" }) }).openapi("SuggestionChoice");

export const acceptSuggestionRoute = createRoute({
  operationId: "acceptTaskSuggestion", method: "post", path: "/tasks/{id}/suggestion/accept", tags: TAGS,
  summary: "Accept triage's suggested hours and labels",
  description: "Writes the chosen suggested values through the planner's own write, as the person, and marks them accepted in `record.suggestion.accepted`. A repeat changes nothing. 409 `already_set` when a person set that field (it is never overwritten), `not_suggested`, `suggestion_dismissed`, or `stale_seq` (a field changed after `If-Match`); 404 `no_suggestion`.",
  request: { params: TaskIdParams, headers: IfMatchHeader, ...jsonBody(SuggestionChoice) },
  responses: { 200: jsonContent(TaskSchema, "The task after the accept"), ...errorResponses(400, 404, 409, 428) },
});

export const dismissSuggestionRoute = createRoute({
  operationId: "dismissTaskSuggestion", method: "post", path: "/tasks/{id}/suggestion/dismiss", tags: TAGS,
  summary: "Dismiss triage's suggestion",
  description: "Hides it: it stays in the record with `dismissedAt`. A repeat answers the same. A re-triage does not bring a dismissed suggestion back. 404 `no_suggestion`.",
  request: { params: TaskIdParams },
  responses: { 200: jsonContent(TaskSchema, "The task after the dismissal"), ...errorResponses(404) },
});
