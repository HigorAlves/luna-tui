// The planner's entities, a ticket's plan, its comments and its subtasks (RFC 0015): what may be written, and who hears of it.
import { createHash, randomUUID } from "node:crypto";

import { type Comment, Day, EditCommentInput, type EditSubtaskInput, NewCommentInput, type NewSubtaskInput, PLANNER_FIELDS, type PlanFieldsInput, PlannerEntity, type PlannerItem, StreamEntity, type Subtask } from "@hardness/contracts";
import { z } from "zod";

import { type PlannerNews, silent, tellRemoved, updated } from "./entity-messages.ts";
import { canonicalJson } from "@application/pipeline/pipeline.ts";
import { type FocusValue, type Made, type Once, type PlannerRow, type PlannerStore, toComment, toItem, toSubtask } from "./planner-store.ts";
import { Refusal, notFound } from "./refusal.ts";

export interface Keyed {
  key: string;
  /** Everything that was sent, for the hash. */
  sent: unknown;
}

const bad = (message: string): Refusal => new Refusal(400, "invalid_request", message);
const requestHash = (sent: unknown): string => createHash("sha256").update(canonicalJson(sent)).digest("hex");

/** An entity's schema with its fields optional and no defaults: an edit changes what it names. */
const editOf = (entity: PlannerEntity) =>
  z.strictObject(Object.fromEntries(Object.entries(PLANNER_FIELDS[entity].shape).map(([field, schema]) => [field, (schema instanceof z.ZodDefault ? (schema.unwrap() as z.ZodType) : (schema as z.ZodType)).optional()])));
const EDITS = Object.fromEntries(PlannerEntity.options.map((entity) => [entity, editOf(entity)])) as Record<PlannerEntity, ReturnType<typeof editOf>>;
const IDS = { day: Day } as Partial<Record<PlannerEntity, z.ZodType<string>>>;

export const plannerEntity = (name: string): PlannerEntity => {
  const entity = PlannerEntity.safeParse(name);
  if (!entity.success) throw notFound(`planner entity ${name}`);
  return entity.data;
};
export const streamEntity = (name: string): StreamEntity => {
  const entity = StreamEntity.safeParse(name);
  if (!entity.success) throw notFound(`planner entity ${name}`);
  return entity.data;
};

export class Planner {
  constructor(
    private readonly store: PlannerStore,
    private readonly news: PlannerNews = silent(),
    /** Told of a recurrence that was made or changed: its copies are due. */
    private readonly recurred: () => void = () => {},
  ) {}

  async list(entity: StreamEntity, taskId?: string): Promise<{ items: PlannerItem[]; seq: number }> {
    const { rows, seq } = await this.store.list(entity, taskId);
    return { items: rows.map(toItem), seq };
  }

  async create(entity: PlannerEntity, body: unknown, { key, sent }: Keyed): Promise<PlannerItem> {
    const { id: given, ...fields } = z.looseObject({ id: z.string().optional() }).parse(body);
    const id = given === undefined ? (entity === "day" ? undefined : randomUUID()) : (IDS[entity] ?? z.uuid()).parse(given);
    if (id === undefined) throw bad("a day's id is the day, as yyyy-MM-dd");
    const value = PLANNER_FIELDS[entity].parse(fields) as Record<string, unknown>;
    await this.check(entity, value);
    const once = this.once(`POST /planner/${entity}`, key, sent, toItem);
    const made = entity === "focus" ? await this.store.addFocus(id, value as FocusValue, once) : await this.store.create(entity, id, value, once);
    if (made.row && entity === "focus" && typeof value.taskId === "string") await this.news.task(value.taskId);
    if (made.row && entity === "recurrence") this.recurred();
    return this.answer(made, toItem);
  }

  async edit(entity: PlannerEntity, id: string, body: unknown, ifMatch: number): Promise<PlannerItem> {
    if (entity === "focus") throw bad("the focus log is append only");
    if (entity === "project" && body !== null && typeof body === "object" && "budgetUsd" in body) throw bad("a project's budget is set by PUT /budgets/project/{id}");
    const change = EDITS[entity].parse(body) as Record<string, unknown>;
    await this.check(entity, change);
    const row = await this.store.patch(entity, id, change, ifMatch);
    this.news.send(updated(row));
    if (entity === "recurrence") this.recurred();
    return toItem(row);
  }

  async remove(entity: PlannerEntity, id: string): Promise<void> {
    if (entity === "focus") throw bad("the focus log is append only");
    await tellRemoved(this.news, await this.store.remove(entity, id));
  }

  /** The item as it is now, for a conflict's `current`. */
  async current(entity: StreamEntity, id: string): Promise<PlannerItem | null> {
    const row = await this.store.get(entity, id);
    return row ? toItem(row) : null;
  }

  async setPlan(taskId: string, fields: PlanFieldsInput, ifMatch: number): Promise<void> {
    await this.store.setPlan(taskId, fields, ifMatch);
    await this.news.task(taskId);
  }

  async comments(taskId: string): Promise<Comment[]> {
    return (await this.store.list("comment", taskId)).rows.map(toComment);
  }

  async comment(taskId: string, body: unknown, { key, sent }: Keyed): Promise<Comment> {
    const { id, ...input } = NewCommentInput.parse(body);
    const made = await this.store.addComment(taskId, id ?? randomUUID(), input, this.once("POST /tasks/{id}/comments", key, { taskId, sent }, toComment));
    return this.answer(made, toComment);
  }

  async editComment(taskId: string, id: string, body: unknown, ifMatch: number): Promise<Comment> {
    const row = await this.store.patch("comment", id, EditCommentInput.parse(body), ifMatch, taskId);
    this.news.send(updated(row));
    return toComment(row);
  }

  async subtasks(taskId: string): Promise<Subtask[]> {
    return (await this.store.list("subtask", taskId)).rows.map(toSubtask).sort((a, b) => a.order - b.order);
  }

  async subtask(taskId: string, { id, ...input }: NewSubtaskInput, { key, sent }: Keyed): Promise<Subtask> {
    const made = await this.store.addSubtask(taskId, id ?? randomUUID(), input, this.once("POST /tasks/{id}/subtasks", key, { taskId, sent }, toSubtask));
    return this.answer(made, toSubtask);
  }

  async editSubtask(taskId: string, id: string, change: EditSubtaskInput, ifMatch: number): Promise<Subtask> {
    const given = Object.fromEntries(Object.entries(change).filter(([, value]) => value !== undefined));
    const row = await this.store.patch("subtask", id, given, ifMatch, taskId);
    this.news.send(updated(row));
    return toSubtask(row);
  }

  async removeChild(entity: "comment" | "subtask", taskId: string, id: string): Promise<void> {
    await tellRemoved(this.news, await this.store.remove(entity, id, taskId));
  }

  /** What an entity names must be there. */
  private async check(entity: PlannerEntity, value: Record<string, unknown>): Promise<void> {
    const named: Array<[StreamEntity, unknown]> = entity === "recurrence" ? [["template", value.templateId]] : entity === "project" ? [["recipe", value.recipeId]] : entity === "board_order" ? [["project", value.projectId]] : entity === "template" ? [["project", value.projectId], ...((value.labels as string[] | undefined) ?? []).map((id): [StreamEntity, unknown] => ["label", id])] : [];
    for (const [kind, id] of named) if (typeof id === "string" && !(await this.store.get(kind, id))) throw new Refusal(400, `unknown_${kind}`, `there is no ${kind} ${id}`);
  }

  private once(route: string, key: string, sent: unknown, answer: (row: PlannerRow) => object): Once {
    return { route, key, hash: requestHash(sent), answer: (row) => answer(row) as Record<string, unknown> };
  }

  private answer<T extends object>(made: Made, as: (row: PlannerRow) => T): T {
    if (!made.row) return made.replay as T;
    this.news.send(updated(made.row));
    return as(made.row);
  }
}
