// An in-memory planner store for the tests of what stands on it. Postgres is tested on its own (planner-store.test.ts).
import { NO_PLAN, type StreamEntity } from "@hardness/contracts";

import type { PlannerRow, PlannerStore, PlannerTicket } from "@hardness/application/tickets";
import { checkFresh, idTaken, notFound } from "@hardness/application/tickets";

export class FakePlannerStore implements PlannerStore {
  readonly rows = new Map<string, PlannerRow>();
  readonly gone = new Set<string>();
  tickets: PlannerTicket[] = [];
  readonly taken = new Set<string>();
  readonly answers = new Map<string, Record<string, unknown>>();
  seq = 0;

  put(entity: StreamEntity, id: string, value: Record<string, unknown>, taskId: string | null = null): PlannerRow {
    const row: PlannerRow = { entity, id, value, taskId, seq: ++this.seq, fieldSeq: {}, createdAt: new Date() };
    this.rows.set(`${entity}/${id}`, row);
    return row;
  }
  ticket(over: Partial<PlannerTicket> & { id: string }): PlannerTicket {
    const ticket: PlannerTicket = { ...NO_PLAN, state: "draft", ended: false, ...over };
    this.tickets.push(ticket);
    return ticket;
  }
  list: PlannerStore["list"] = async (entity, taskId) => ({ rows: [...this.rows.values()].filter((r) => r.entity === entity && (taskId === undefined || r.taskId === taskId)), seq: this.seq });
  get: PlannerStore["get"] = async (entity, id) => this.rows.get(`${entity}/${id}`) ?? null;
  private async once(entity: StreamEntity, id: string, value: Record<string, unknown>, taskId: string | null, once: Parameters<PlannerStore["create"]>[3]) {
    const kept = this.answers.get(`${once.route} ${once.key}`);
    if (kept) return { row: null, replay: kept };
    if (this.rows.has(`${entity}/${id}`) || this.gone.has(`${entity}/${id}`)) throw idTaken(id);
    const row = this.put(entity, id, value, taskId);
    this.answers.set(`${once.route} ${once.key}`, once.answer(row));
    return { row, replay: null };
  }
  create: PlannerStore["create"] = (entity, id, value, once) => this.once(entity, id, value, null, once);
  patch: PlannerStore["patch"] = async (entity, id, change, ifMatch) => {
    const row = this.rows.get(`${entity}/${id}`);
    if (!row) throw notFound(id);
    checkFresh(row.fieldSeq, Object.keys(change), ifMatch);
    row.seq = ++this.seq;
    Object.assign(row.value, change);
    for (const field of Object.keys(change)) row.fieldSeq[field] = row.seq;
    return row;
  };
  remove: PlannerStore["remove"] = async (entity, id) => {
    const row = this.rows.get(`${entity}/${id}`);
    if (!row) throw notFound(id);
    this.rows.delete(`${entity}/${id}`);
    this.gone.add(`${entity}/${id}`);
    return { row, seq: ++this.seq, tasks: [], rows: [] };
  };
  addComment: PlannerStore["addComment"] = (taskId, id, input, once) => this.once("comment", id, { ...input }, taskId, once);
  addSubtask: PlannerStore["addSubtask"] = (taskId, id, input, once) => this.once("subtask", id, { text: input.text, done: false, order: input.order ?? 1 }, taskId, once);
  addSubtasks: PlannerStore["addSubtasks"] = async (taskId, inputs) => inputs.map(({ id, text }, i) => this.put("subtask", id, { text, done: false, order: i + 1 }, taskId));
  addFocus: PlannerStore["addFocus"] = (id, value, once) => this.once("focus", id, { ...value }, null, once);
  setPlan: PlannerStore["setPlan"] = async () => {};
  planned: PlannerStore["planned"] = async () => this.tickets.filter((t) => t.day !== null);
  roll: PlannerStore["roll"] = async (moves) => {
    for (const { id, ...move } of moves) Object.assign(this.tickets.find((t) => t.id === id)!, move);
    return moves.map((m) => m.id);
  };
  takenIds: PlannerStore["takenIds"] = async (ids) => new Set(ids.filter((id) => this.taken.has(id)));
  prune: PlannerStore["prune"] = async () => 0;
}
