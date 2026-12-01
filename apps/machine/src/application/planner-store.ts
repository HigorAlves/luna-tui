// What the planner needs from storage (RFC 0014). Each method is one transaction, and notes what it changed in the stream's log.
import type { Comment, NewCommentInput, NewSubtaskInput, PlanFields, PlanFieldsInput, PlannerEntity, PlannerItem, StreamEntity, Subtask, TaskState } from "@hardness/contracts";

import type { Rolled } from "../domain/planner-days.ts";

/** A stored entity: its fields in `value`, as they are on the wire. */
export interface PlannerRow {
  entity: StreamEntity;
  id: string;
  value: Record<string, unknown>;
  taskId: string | null;
  seq: number;
  fieldSeq: Record<string, number>;
  createdAt: Date;
}

/** An entity on the wire. A focus block and a comment carry their ticket in `value` or beside it. */
export const toItem = (row: PlannerRow): PlannerItem => ({ ...row.value, ...(row.entity === "comment" || row.entity === "subtask" ? { taskId: row.taskId } : {}), id: row.id, seq: row.seq });
export const toComment = (row: PlannerRow): Comment => toItem(row) as unknown as Comment;
export const toSubtask = (row: PlannerRow): Subtask => toItem(row) as unknown as Subtask;

export type FocusValue = { taskId: string | null; day: string; seconds: number; at: string };

/** What a delete took with it, for the messages that follow. */
export interface Removed {
  row: PlannerRow;
  /** Its place in the sequence. */
  seq: number;
  /** The tickets that no longer name it. */
  tasks: string[];
  /** The entities that no longer name it, as they are now. */
  rows: PlannerRow[];
}

/** A create under an `Idempotency-Key`: its answer is kept in the transaction that makes it, so a key never has a request without one. */
export interface Once {
  route: string;
  key: string;
  hash: string;
  /** The body the first request is answered with. */
  answer(row: PlannerRow): Record<string, unknown>;
}
/** What was made, or (`replay`) what the first request under the key was answered. */
export type Made = { row: PlannerRow; replay: null } | { row: null; replay: Record<string, unknown> };

export interface PlannerTicket extends PlanFields {
  id: string;
  ended: boolean;
  state: TaskState;
}

export interface PlannerStore {
  /** Everything of one kind (of one ticket, when given), in the order it was made, with the last `seq` of the snapshot it was read in. */
  list(entity: StreamEntity, taskId?: string): Promise<{ rows: PlannerRow[]; seq: number }>;
  get(entity: StreamEntity, id: string): Promise<PlannerRow | null>;
  /** 409 `id_taken` for an id that is in use, or was. */
  create(entity: PlannerEntity, id: string, value: Record<string, unknown>, once: Once): Promise<Made>;
  /** The fields given, refused when one of them changed after `ifMatch`. */
  patch(entity: StreamEntity, id: string, change: Record<string, unknown>, ifMatch: number | null, taskId?: string): Promise<PlannerRow>;
  remove(entity: StreamEntity, id: string, taskId?: string): Promise<Removed>;
  addComment(taskId: string, id: string, input: Omit<NewCommentInput, "id">, once: Once): Promise<Made>;
  addSubtask(taskId: string, id: string, input: Omit<NewSubtaskInput, "id">, once: Once): Promise<Made>;
  /** The subtasks a template gives a new ticket. */
  addSubtasks(taskId: string, inputs: Array<{ id: string; text: string }>): Promise<PlannerRow[]>;
  /** A focus block and the minutes it adds to its ticket. */
  addFocus(id: string, value: FocusValue, once: Once): Promise<Made>;
  /** Sets a ticket's plan fields. A change of project takes the new one's next number, in the same transaction. */
  setPlan(taskId: string, fields: PlanFieldsInput, ifMatch: number | null): Promise<void>;
  /** The tickets with a day, and those of a recurrence: what the day's turn reads. */
  planned(): Promise<PlannerTicket[]>;
  /** Moves each ticket whose day is still the one it was rolled from, and is still open; answers which moved. */
  roll(moves: readonly Rolled[]): Promise<string[]>;
  /** Of these ids, the ones a ticket has or had. */
  takenIds(ids: readonly string[]): Promise<Set<string>>;
  /** Deletes the kept ids of entities deleted more than `days` ago, and the idempotency answers as old. */
  prune(days: number): Promise<number>;
}
