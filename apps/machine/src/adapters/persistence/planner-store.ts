// Postgres implementation of the planner's store: `planner_items`, one row per entity with its fields in `value`; `task_plan` for what a ticket carries.
// Lock order, everywhere: the entities (recipes, projects, labels, recurrences, templates), then the task's row, then what hangs on the task, then (by
// the triggers) the advisory lock of the change sequence. So every row a transaction writes is locked before its first write: with the sequence in hand
// it would wait for a row whose holder waits for the sequence.
import type { NewCommentInput, NewSubtaskInput, PlanFieldsInput, PlannerEntity, PlannerItem, StreamEntity } from "@hardness/contracts";
import { NO_PLAN, TERMINAL } from "@hardness/contracts";
import type { DataSource, EntityManager } from "typeorm";

import { type ChangeLog, type Tx, noChangeLog } from "../../application/changes.ts";
import type { FocusValue, Made, Once, PlannerRow, PlannerStore, PlannerTicket, Removed } from "../../application/planner-store.ts";
import { toItem } from "../../application/planner-store.ts";
import { Refusal, checkFresh, idTaken, notFound } from "../../application/refusal.ts";
import type { Rolled } from "../../domain/planner-days.ts";
import { type PlanRowSql, lockNamed, lockProject, nextNumber, planOfRow, writePlan } from "./task-plan.ts";

interface Raw {
  entity: StreamEntity;
  id: string;
  value: Record<string, unknown>;
  task_id: string | null;
  seq: string;
  field_seq: Record<string, number>;
  created_at: Date;
}

const COLUMNS = "entity, id, value, task_id, seq, field_seq, created_at";
const rowOf = (r: Raw): PlannerRow => ({ entity: r.entity, id: r.id, value: r.value, taskId: r.task_id, seq: Number(r.seq), fieldSeq: r.field_seq, createdAt: new Date(r.created_at) });
const rows = async (tx: Tx, sql: string, parameters: unknown[]): Promise<PlannerRow[]> => {
  const got = (await tx.query(sql, parameters)) as Raw[] | [Raw[], number];
  // An UPDATE ... RETURNING answers [rows, affected] on this driver.
  const list = (Array.isArray(got[0]) ? got[0] : got) as Raw[];
  return list.map(rowOf);
};

/** The task's row, locked first: `key share` for a row that hangs on it, `update` for a change of it. */
async function lockTask(tx: Tx, taskId: string, mode: "key share" | "update"): Promise<{ state: string; field_seq: Record<string, number>; number: number | null }> {
  const [row] = (await tx.query(`select state, field_seq, number from tasks where id = $1 for ${mode}`, [taskId])) as Array<{ state: string; field_seq: Record<string, number>; number: number | null }>;
  if (!row) throw notFound(`task ${taskId}`);
  return row;
}

/** What hangs on a task that is being deleted leaves its own deletions in the log; the rows go with it. */
export async function deleteChildren(tx: Tx, taskId: string, changes: ChangeLog): Promise<void> {
  await tx.query("select 1 from planner_items where task_id = $1 and entity in ('comment', 'subtask') and deleted_at is null order by entity, id for update", [taskId]);
  for (const row of await rows(tx, `update planner_items set value = '{}'::jsonb, deleted_at = now() where task_id = $1 and entity in ('comment', 'subtask') and deleted_at is null returning ${COLUMNS}`, [taskId])) {
    await changes.record(tx, { entity: row.entity, id: row.id, op: "deleted", seq: row.seq });
  }
}

export class PgPlannerStore implements PlannerStore {
  constructor(
    private readonly db: DataSource,
    private readonly changes: ChangeLog = noChangeLog(),
  ) {}

  async list(entity: StreamEntity, taskId?: string): Promise<{ rows: PlannerRow[]; seq: number }> {
    return this.db.transaction("REPEATABLE READ", async (tx) => {
      const found = await rows(tx, `select ${COLUMNS} from planner_items where entity = $1 and deleted_at is null and ($2::uuid is null or task_id = $2) order by created_at, seq`, [entity, taskId ?? null]);
      const [last] = (await tx.query("select greatest((select max(seq) from tasks), (select max(seq) from task_tombstones), (select max(seq) from planner_items), 0) as seq")) as Array<{ seq: string }>;
      return { rows: found, seq: Number(last!.seq) };
    });
  }

  async get(entity: StreamEntity, id: string): Promise<PlannerRow | null> {
    return (await rows(this.db.manager, `select ${COLUMNS} from planner_items where entity = $1 and id = $2 and deleted_at is null`, [entity, id]))[0] ?? null;
  }

  /** The entities of `ids` as the API answers them, read on `tx` (the replay's snapshot); one that is gone is left out. */
  async values(tx: Tx, entity: StreamEntity, ids: string[]): Promise<Map<string, PlannerItem>> {
    const found = await rows(tx, `select ${COLUMNS} from planner_items where entity = $1 and id = any($2) and deleted_at is null`, [entity, ids]);
    return new Map(found.map((row) => [row.id, toItem(row)]));
  }

  create(entity: PlannerEntity, id: string, value: Record<string, unknown>, once: Once): Promise<Made> {
    return this.writeOnce(once, (tx) => this.insert(tx, entity, id, value, null));
  }

  /** The key is claimed first: a request under the same key at the same time waits for this one's answer. */
  private writeOnce(once: Once, work: (tx: EntityManager) => Promise<PlannerRow>): Promise<Made> {
    return this.write(async (tx) => {
      const claimed = (await tx.query("insert into idempotency_keys (route, key, request_hash) values ($1, $2, $3) on conflict do nothing returning 1", [once.route, once.key, once.hash])) as unknown[];
      if (claimed.length === 0) {
        const [kept] = (await tx.query("select request_hash, status, response from idempotency_keys where route = $1 and key = $2", [once.route, once.key])) as Array<{ request_hash: string; status: number | null; response: Record<string, unknown> | null }>;
        if (kept && kept.request_hash !== once.hash) throw new Refusal(409, "idempotency_conflict", `Idempotency-Key "${once.key}" came with another body`);
        if (!kept?.response) throw new Refusal(409, "idempotency_pending", `the first request under Idempotency-Key "${once.key}" has no recorded answer`);
        return { row: null, replay: kept.response };
      }
      const row = await work(tx);
      await tx.query("update idempotency_keys set status = 201, response = $3 where route = $1 and key = $2", [once.route, once.key, JSON.stringify(once.answer(row))]);
      return { row, replay: null };
    });
  }

  private async insert(tx: Tx, entity: StreamEntity, id: string, value: Record<string, unknown>, taskId: string | null): Promise<PlannerRow> {
    const [row] = await rows(tx, `insert into planner_items (entity, id, value, task_id, seq) values ($1, $2, $3, $4, 0) on conflict (entity, id) do nothing returning ${COLUMNS}`, [entity, id, JSON.stringify(value), taskId]);
    if (!row) throw idTaken(id);
    await this.changes.record(tx, { entity, id, op: "updated", seq: row.seq });
    return row;
  }

  patch(entity: StreamEntity, id: string, change: Record<string, unknown>, ifMatch: number | null, taskId?: string): Promise<PlannerRow> {
    return this.write(async (tx) => {
      const before = await this.lock(tx, entity, id, taskId);
      checkFresh(before.fieldSeq, Object.keys(change), ifMatch);
      const [after] = await rows(tx, `update planner_items set value = value || $3::jsonb where entity = $1 and id = $2 returning ${COLUMNS}`, [entity, id, JSON.stringify(change)]);
      if (after!.seq !== before.seq) await this.changes.record(tx, { entity, id, op: "updated", seq: after!.seq });
      return after!;
    });
  }

  private async lock(tx: Tx, entity: StreamEntity, id: string, taskId?: string): Promise<PlannerRow> {
    const [row] = await rows(tx, `select ${COLUMNS} from planner_items where entity = $1 and id = $2 and deleted_at is null and ($3::uuid is null or task_id = $3) for update`, [entity, id, taskId ?? null]);
    if (!row) throw notFound(`${entity} ${id}`);
    return row;
  }

  remove(entity: StreamEntity, id: string, taskId?: string): Promise<Removed> {
    return this.write(async (tx) => {
      const row = await this.lock(tx, entity, id, taskId);
      const naming = await this.lockNaming(tx, entity, id);
      const tasks = await this.forget(tx, entity, id);
      const named = await this.unname(tx, entity, id, naming);
      // The row stays, empty: its id is never given again, and its text is gone.
      const [gone] = await rows(tx, `update planner_items set value = '{}'::jsonb, deleted_at = now() where entity = $1 and id = $2 returning ${COLUMNS}`, [entity, id]);
      await this.changes.record(tx, { entity, id, op: "deleted", seq: gone!.seq });
      if (entity === "project") {
        await tx.query("delete from project_counters where project_id = $1", [id]);
        await tx.query("delete from budgets where scope = 'project' and id = $1", [id]);
      }
      return { row, seq: gone!.seq, tasks, rows: named };
    });
  }

  /** The tickets that name a deleted project, label, recurrence or recipe no longer do. Their rows are locked in one order before any is written; a number stays. */
  private async forget(tx: Tx, entity: StreamEntity, id: string): Promise<string[]> {
    const where = { project: "project_id = $1", label: "labels @> to_jsonb($1::text)", recurrence: "recurrence_id = $1", recipe: "recipe_id = $1" }[entity as string];
    if (!where) return [];
    const match = entity === "label" ? where : where.replace("$1", "$1::uuid");
    const found = (await tx.query(`select t.id from tasks t join task_plan p on p.task_id = t.id where p.${match} order by t.id for update of t`, [id])) as Array<{ id: string }>;
    const ids = found.map((r) => r.id);
    if (ids.length === 0) return [];
    const set = { project: "project_id = null", label: "labels = labels - $2::text", recurrence: "recurrence_id = null", recipe: "recipe_id = null" }[entity as string]!;
    await tx.query(`update task_plan set ${set} where task_id = any($1::uuid[])`, entity === "label" ? [ids, id] : [ids]);
    return ids;
  }

  /** The projects and templates that name it, locked in one order before the first write. */
  private async lockNaming(tx: Tx, entity: StreamEntity, id: string): Promise<string[]> {
    const where: Partial<Record<StreamEntity, string>> = {
      project: "entity = 'template' and value->>'projectId' = $1",
      label: "entity = 'template' and value->'labels' @> to_jsonb($1::text)",
      recipe: "entity = 'project' and value->>'recipeId' = $1",
    };
    if (!where[entity]) return [];
    const found = (await tx.query(`select id from planner_items where ${where[entity]} and deleted_at is null order by id for update`, [id])) as Array<{ id: string }>;
    return found.map((row) => row.id);
  }

  /** These, which name it, no longer do. */
  private async unname(tx: Tx, entity: StreamEntity, id: string, naming: string[]): Promise<PlannerRow[]> {
    if (naming.length === 0) return [];
    const change: Partial<Record<StreamEntity, [string, string]>> = {
      project: ["template", "jsonb_set(value, '{projectId}', 'null')"],
      label: ["template", "jsonb_set(value, '{labels}', (value->'labels') - $2::text)"],
      recipe: ["project", "jsonb_set(value, '{recipeId}', 'null')"],
    };
    const [of, value] = change[entity]!;
    const changed = await rows(tx, `update planner_items set value = ${value} where entity = '${of}' and id = any($1) returning ${COLUMNS}`, entity === "label" ? [naming, id] : [naming]);
    for (const row of changed) await this.changes.record(tx, { entity: row.entity, id: row.id, op: "updated", seq: row.seq });
    return changed;
  }

  addComment(taskId: string, id: string, input: Omit<NewCommentInput, "id">, once: Once): Promise<Made> {
    return this.writeOnce(once, async (tx) => {
      await lockTask(tx, taskId, "key share");
      return this.insert(tx, "comment", id, { author: input.author, name: input.name, body: input.body, kind: input.kind, at: new Date().toISOString() }, taskId);
    });
  }

  addSubtask(taskId: string, id: string, input: Omit<NewSubtaskInput, "id">, once: Once): Promise<Made> {
    return this.writeOnce(once, async (tx) => (await this.subtasksIn(tx, taskId, [{ id, text: input.text, ...(input.order !== undefined ? { order: input.order } : {}) }]))[0]!);
  }

  addSubtasks(taskId: string, inputs: Array<{ id: string; text: string }>): Promise<PlannerRow[]> {
    return this.write((tx) => this.subtasksIn(tx, taskId, inputs));
  }

  /** After the ticket's last one, unless it says where. */
  private async subtasksIn(tx: Tx, taskId: string, inputs: Array<{ id: string; text: string; order?: number }>): Promise<PlannerRow[]> {
    await lockTask(tx, taskId, "update");
    const [last] = (await tx.query("select max((value->>'order')::float8) as place from planner_items where entity = 'subtask' and task_id = $1 and deleted_at is null", [taskId])) as Array<{ place: number | null }>;
    let place = last?.place ?? 0;
    const made: PlannerRow[] = [];
    for (const { id, text, order } of inputs) made.push(await this.insert(tx, "subtask", id, { text, done: false, order: order ?? ++place }, taskId));
    return made;
  }

  addFocus(id: string, value: FocusValue, once: Once): Promise<Made> {
    return this.writeOnce(once, async (tx) => {
      if (value.taskId) await lockTask(tx, value.taskId, "update");
      const row = await this.insert(tx, "focus", id, value, null);
      if (value.taskId) await tx.query("update task_plan set actual_seconds = actual_seconds + $2 where task_id = $1", [value.taskId, value.seconds]);
      return row;
    });
  }

  setPlan(taskId: string, fields: PlanFieldsInput, ifMatch: number | null): Promise<void> {
    return this.write(async (tx) => {
      const wanted = fields.projectId;
      await lockNamed(tx, fields);
      const task = await lockTask(tx, taskId, "update");
      checkFresh(task.field_seq, Object.keys(fields), ifMatch);
      const [plan] = (await tx.query("select * from task_plan where task_id = $1", [taskId])) as PlanRowSql[];
      if (wanted !== undefined && wanted !== plan!.project_id) {
        const number = wanted ? await nextNumber(tx, wanted) : null;
        await tx.query("update tasks set number = $2 where id = $1", [taskId, number]);
      }
      await writePlan(tx, taskId, fields);
    });
  }

  /** The GitHub repositories (lower case) of the tickets that have no project, with how many tickets each has. */
  async unprojected(): Promise<Array<{ repo: string; tickets: number }>> {
    return (await this.db.query("select lower(t.repo) as repo, count(*)::int as tickets from tasks t join task_plan p on p.task_id = t.id where p.project_id is null and lower(t.repo) like 'github.com/%' group by 1 order by 1")) as Array<{ repo: string; tickets: number }>;
  }

  /** Puts up to `limit` of the project-less tickets of `repo` (the oldest first) in the project, with the numbers it gives; a ticket that has a number keeps it.
   *  SQL on the plan row, as `setPlan`: `updated_at` stays and the change is stamped. The ticket's row is locked first (as `setPlan` does), then its plan is
   *  changed only if it still has no project: one a person gave a project meanwhile is left as it is. */
  assignProject(repo: string, projectId: string, limit: number): Promise<number> {
    return this.write(async (tx) => {
      await lockProject(tx, projectId);
      const ids = (await tx.query("select t.id, t.number from tasks t join task_plan p on p.task_id = t.id where lower(t.repo) = $1 and p.project_id is null order by t.created_at, t.id limit $2 for update of t", [repo, limit])) as Array<{ id: string; number: number | null }>;
      let joined = 0;
      for (const { id, number } of ids) {
        const [, taken] = (await tx.query("update task_plan set project_id = $2 where task_id = $1 and project_id is null returning 1", [id, projectId])) as [unknown[], number];
        if (taken === 0) continue;
        joined++;
        if (number === null) await tx.query("update tasks set number = $2 where id = $1", [id, await nextNumber(tx, projectId)]);
      }
      return joined;
    });
  }

  async planned(): Promise<PlannerTicket[]> {
    const found = (await this.db.query("select p.*, t.state from task_plan p join tasks t on t.id = p.task_id where p.day is not null")) as Array<PlanRowSql & { state: PlannerTicket["state"] }>;
    return found.map((row) => ({ ...NO_PLAN, ...planOfRow(row), id: row.task_id, state: row.state, ended: TERMINAL.has(row.state) }));
  }

  roll(moves: readonly Rolled[]): Promise<string[]> {
    return this.write(async (tx) => {
      // One order, so two passes never wait for each other; the last pass's day is looked at again under the lock.
      const still = (await tx.query("select t.id, p.day from tasks t join task_plan p on p.task_id = t.id where t.id = any($1::uuid[]) and t.state not in ('closed', 'archived') order by t.id for update of t", [moves.map((m) => m.id)])) as Array<{ id: string; day: string | null }>;
      const dayOf = new Map(still.map((r) => [r.id, r.day]));
      const moved = moves.filter((m) => dayOf.get(m.id) === m.lastRoll.from);
      for (const m of moved) await tx.query("update task_plan set day = $2, day_order = $3, start_minute = null, rolled_count = $4, last_roll = $5 where task_id = $1", [m.id, m.day, m.dayOrder, m.rolledCount, JSON.stringify(m.lastRoll)]);
      return moved.map((m) => m.id);
    });
  }

  async takenIds(ids: readonly string[]): Promise<Set<string>> {
    if (ids.length === 0) return new Set();
    const found = (await this.db.query("select id from tasks where id = any($1::uuid[]) union select id from task_tombstones where id = any($1::uuid[])", [ids])) as Array<{ id: string }>;
    return new Set(found.map((r) => r.id));
  }

  async prune(days: number): Promise<number> {
    const [, items] = (await this.db.query("delete from planner_items where deleted_at < now() - make_interval(days => $1) returning id", [days])) as [unknown[], number];
    const [, keys] = (await this.db.query("delete from idempotency_keys where at < now() - make_interval(days => $1) returning key", [days])) as [unknown[], number];
    return items + keys;
  }

  /** One transaction; a project's prefix or repository that another live project has, and a board order's project and column that another has, are said as such. */
  private async write<T>(work: (tx: EntityManager) => Promise<T>): Promise<T> {
    try {
      return await this.db.transaction(work);
    } catch (error) {
      const driver = error as { code?: unknown; constraint?: unknown } | null;
      if (driver?.code === "23505" && driver.constraint === "IDX_planner_items_prefix") throw new Refusal(409, "prefix_taken", "another project has this prefix");
      if (driver?.code === "23505" && driver.constraint === "IDX_planner_items_project_repo") throw new Refusal(409, "repo_taken", "another project is this repository's: a repository has one project");
      if (driver?.code === "23505" && driver.constraint === "IDX_planner_items_board_order") throw new Refusal(409, "board_order_taken", "this project and column already have an order: PUT or PATCH it");
      throw error;
    }
  }
}

