// The planner in the backend (RFC 0015): a ticket's own plan fields, and the entities around it.
import { z } from "zod";
import { ENTITY_NAMES, type EntityName } from "../api/stream.ts";
import { COLUMNS } from "../card/columns.ts";
import { ClientData } from "./projects.ts";

import { RepoAddress } from "../card/session.ts";

/** A civil day, `yyyy-MM-dd`, that exists. */
export const Day = z.string().regex(/^\d{4}-\d{2}-\d{2}$/).refine((day) => {
  const at = new Date(`${day}T00:00:00Z`);
  return !Number.isNaN(at.getTime()) && at.toISOString().slice(0, 10) === day;
}, "must be a day that exists, as yyyy-MM-dd");
export type Day = z.infer<typeof Day>;

/** Minutes after midnight, in the client's own time zone: a wall clock, so a change of the clocks moves nothing. */
const Minute = z.number().int().min(0).max(1439);
const Minutes = z.number().int().min(0).max(100_000);
const Order = z.number().finite();
const name = z.string().trim().min(1).max(200);
/** A place in the client's fixed palette. */
const hue = z.number().int().min(0).max(1000);

export const ManualPriority = z.enum(["none", "low", "medium", "high", "urgent"]);
export type ManualPriority = z.infer<typeof ManualPriority>;

/** What `PATCH /tasks/:id/plan-fields` sets, and a create may carry; a null clears it. */
export const PlanFieldsInput = z.strictObject({
  projectId: z.uuid().nullable().optional(),
  labels: z.array(z.uuid()).max(50).nullable().optional(),
  dueAt: z.iso.datetime({ offset: true }).nullable().optional(),
  manualPriority: ManualPriority.nullable().optional(),
  estimateMinutes: Minutes.nullable().optional(),
  day: Day.nullable().optional(),
  dayOrder: Order.nullable().optional(),
  startMinute: Minute.nullable().optional(),
  order: Order.nullable().optional(),
  recurrenceId: z.uuid().nullable().optional(),
  eventRef: z.string().max(500).nullable().optional(),
  recipeId: z.uuid().nullable().optional(),
});
export type PlanFieldsInput = z.infer<typeof PlanFieldsInput>;
export type PlanField = keyof PlanFieldsInput;
export const PLAN_FIELDS = Object.keys(PlanFieldsInput.shape) as PlanField[];

/** A ticket's plan, flat on the `Task`. The last three are the backend's own: focus minutes add up, rollover counts. */
export interface PlanFields {
  projectId: string | null;
  labels: string[];
  dueAt: string | null;
  manualPriority: ManualPriority;
  estimateMinutes: number | null;
  day: string | null;
  dayOrder: number | null;
  startMinute: number | null;
  order: number | null;
  recurrenceId: string | null;
  eventRef: string | null;
  recipeId: string | null;
  /** What the focus log adds up to for this ticket. */
  actualSeconds: number;
  /** How many times the day turned with it open, and the last time. */
  rolledCount: number;
  lastRoll: { from: string; onto: string } | null;
}

export const NO_PLAN: PlanFields = {
  projectId: null, labels: [], dueAt: null, manualPriority: "none", estimateMinutes: null, day: null, dayOrder: null, startMinute: null,
  order: null, recurrenceId: null, eventRef: null, recipeId: null, actualSeconds: 0, rolledCount: 0, lastRoll: null,
};

/** A weekday as the recurrence rule counts them: 1 is Sunday, 7 is Saturday. */
const Weekday = z.number().int().min(1).max(7);
export const RecurrenceRule = z.discriminatedUnion("kind", [
  z.strictObject({ kind: z.literal("daily") }),
  z.strictObject({ kind: z.literal("weekdays") }),
  z.strictObject({ kind: z.literal("weekly"), days: z.array(Weekday).min(1).max(7) }),
  z.strictObject({ kind: z.literal("everyNDays"), n: z.number().int().min(1).max(3650) }),
  /** Past the month's end, its last day. */
  z.strictObject({ kind: z.literal("monthly"), day: z.number().int().min(1).max(31) }),
]);
export type RecurrenceRule = z.infer<typeof RecurrenceRule>;

const json = z.record(z.string(), z.unknown()).refine((value) => JSON.stringify(value).length <= 64_000, "is too large");
const text = z.string().max(20_000);

/** What a recipe's text may name, and nothing else (the notch's docs/HARNESS.md). */
export const RECIPE_PLACEHOLDERS = ["task.title", "task.description", "task.notes", "task.acceptance", "task.pr", "task.branch", "task.job", "task.subtasks", "task.id", "task.kind", "task.labels", "task.brief", "project.name", "comment"] as const;
const recipeText = text.refine((value) => [...value.matchAll(/\{\{\s*([^{}]*?)\s*\}\}/g)].every((m) => (RECIPE_PLACEHOLDERS as readonly string[]).includes(m[1]!)), "names a placeholder that is not one of a recipe's");

/** The planner's entities as they are stored and served, beside `id` and `seq`. Each field with a default may be left out of a POST. */
export const PLANNER_FIELDS = {
  project: z.strictObject({
    name,
    prefix: z.string().trim().toUpperCase().regex(/^[A-Z][A-Z0-9]{0,9}$/, "must be 1 to 10 letters or digits, a letter first"),
    hue: hue.default(0),
    repo: RepoAddress.nullable().default(null),
    recipeId: z.uuid().nullable().default(null),
    archived: z.boolean().default(false),
    /** Off: the machine starts no new work for the project. A project stored before this has none, and is on. */
    active: z.boolean().default(true),
    /** Read-only here: `PUT /budgets/project/{id}` is its only writer. */
    budgetUsd: z.null().default(null),
    /** Luna's own data for the project (its choices for the sessions it starts), stored and never read by the machine (RFC 0015, B9, Addendum 1). */
    client: ClientData.nullable().default(null),
  }),
  label: z.strictObject({ name, hue: hue.default(0), excludedFromCapacity: z.boolean().default(false) }),
  template: z.strictObject({
    title: name,
    brief: text.default(""),
    estimateMinutes: Minutes.nullable().default(null),
    manualPriority: ManualPriority.default("none"),
    labels: z.array(z.uuid()).max(50).default([]),
    subtasks: z.array(z.string().trim().min(1).max(500)).max(100).default([]),
    projectId: z.uuid().nullable().default(null),
  }),
  recurrence: z.strictObject({
    rule: RecurrenceRule,
    startDay: Day,
    atMinute: Minute.nullable().default(null),
    templateId: z.uuid(),
    stoppedAfter: Day.nullable().default(null),
  }),
  /** `filter` and `options` are the client's: stored, never read. */
  view: z.strictObject({ name, filter: json.default({}), options: json.default({}) }),
  /** Its id is the day. */
  day: z.strictObject({ plannedAt: z.iso.datetime({ offset: true }).nullable().default(null), shutDownAt: z.iso.datetime({ offset: true }).nullable().default(null) }),
  /** A block of time Luna plans on a day (RFC 0015, B9, Addendum 1): stored and streamed like the others, read by nothing on the machine. */
  focus_block: z.strictObject({ day: Day, startMinute: Minute, minutes: z.number().int().min(1).max(1440), taskId: z.uuid().nullable().default(null) }),
  /** Luna's manual order of the cards of one board column, for a project or (`projectId: null`) for all: stored and streamed like the others, read by nothing on the machine. One live row per project and column. */
  board_order: z.strictObject({
    projectId: z.uuid().nullable().default(null),
    column: z.enum(COLUMNS),
    ids: z.array(z.uuid()).max(2000).refine((ids) => new Set(ids).size === ids.length, "names a card twice"),
  }),
  /** A focus block of a ticket. Append only. */
  focus: z.strictObject({ taskId: z.uuid().nullable().default(null), day: Day, seconds: z.number().int().min(1).max(86_400), at: z.iso.datetime({ offset: true }) }),
  /** `luna-harness.json`'s fields. A pipeline run reads `start`, `phases` and `doneWhen` as text, and `model` as an engine where a pack allows it. */
  recipe: z.strictObject({
    name,
    agent: z.string().max(60).nullable().default(null),
    needsPlugin: z.string().max(200).nullable().default(null),
    start: recipeText.default(""),
    reply: recipeText.default(""),
    phases: z.array(z.string().trim().min(1).max(200)).max(40).default([]),
    doneWhen: z.enum(["prMerged", "reported"]).nullable().default(null),
    model: z.string().max(100).nullable().default(null),
    mode: z.string().max(60).nullable().default(null),
  }),
} as const;

export const PlannerEntity = z.enum(["project", "label", "template", "recurrence", "view", "day", "focus", "focus_block", "board_order", "recipe"]);
export type PlannerEntity = z.infer<typeof PlannerEntity>;
/** What the stream and `GET /planner/{entity}` name: the planner's entities, and a ticket's comments and subtasks. */
export const StreamEntity = z.enum(ENTITY_NAMES);
export type StreamEntity = EntityName;

export type PlannerValue<E extends PlannerEntity = PlannerEntity> = z.infer<(typeof PLANNER_FIELDS)[E]>;
/** An entity on the wire. */
export type PlannerItem = { id: string; seq: number } & Record<string, unknown>;

export const CommentAuthor = z.enum(["person", "session", "machine"]);
export const CommentKind = z.enum(["note", "summary", "question", "answer", "status"]);
export const Comment = z.object({ id: z.string(), taskId: z.string(), author: CommentAuthor, name: z.string().nullable(), body: z.string(), kind: CommentKind, at: z.string(), seq: z.number().int() });
export type Comment = z.infer<typeof Comment>;
export const NewCommentInput = z.strictObject({
  id: z.uuid().optional(),
  body: z.string().trim().min(1).max(20_000),
  kind: CommentKind.default("note"),
  author: CommentAuthor.default("person"),
  name: z.string().trim().min(1).max(100).nullable().default(null),
});
export type NewCommentInput = z.infer<typeof NewCommentInput>;
export const EditCommentInput = z.strictObject({ body: z.string().trim().min(1).max(20_000) });

export const Subtask = z.object({ id: z.string(), taskId: z.string(), text: z.string(), done: z.boolean(), order: z.number(), seq: z.number().int() });
export type Subtask = z.infer<typeof Subtask>;
export const NewSubtaskInput = z.strictObject({ id: z.uuid().optional(), text: z.string().trim().min(1).max(500), order: Order.optional() });
export type NewSubtaskInput = z.infer<typeof NewSubtaskInput>;
export const EditSubtaskInput = z.strictObject({ text: z.string().trim().min(1).max(500).optional(), done: z.boolean().optional(), order: Order.optional() });
export type EditSubtaskInput = z.infer<typeof EditSubtaskInput>;

/** `settings/planner` `values`: the client's clock, and the day's habits. */
export const PlannerSettings = z.strictObject({
  /** The client's IANA zone: what "today" is, and when the day turns. */
  timeZone: z.string().max(60).refine((zone) => {
    try {
      new Intl.DateTimeFormat("en-US", { timeZone: zone });
      return true;
    } catch {
      return false;
    }
  }, "must be an IANA time zone").default("UTC"),
  rollover: z.boolean().default(true),
  rollToTop: z.boolean().default(false),
  rollRecurring: z.boolean().default(false),
  /** Rollover leaves a ticket this many days late where it is. */
  rollLimitDays: z.number().int().min(1).max(365).default(14),
  workdayMinutes: Minutes.default(360),
  snapMinutes: z.number().int().min(1).max(60).default(15),
  dayStartsAt: Minute.default(480),
  dayEndsAt: Minute.default(1140),
  rituals: z.boolean().default(true),
  planningAt: Minute.default(540),
  shutdownAt: Minute.default(1080),
  /** Luna's own display choices (due dates, templates, suggestions, the board's view, collapsed columns): stored as given and never read by the machine
   *  (RFC 0015, B9, Addendum 1). A patch replaces it whole. */
  client: ClientData.default({}),
});
export type PlannerSettings = z.infer<typeof PlannerSettings>;

/** What a ticket can be asked, with why not and what to say first. `allowed` is true exactly when `reason` is null. `confirm` and `needsReason` are for the client's prompt:
 *  the routes do not enforce them. `needsReason`: ask for a note first (a send-back's `reason`); true only when `allowed`. */
export const ItemAction = z.object({ id: z.string(), allowed: z.boolean(), reason: z.string().nullable(), confirm: z.string().nullable(), needsReason: z.boolean() });
export type ItemAction = z.infer<typeof ItemAction>;
