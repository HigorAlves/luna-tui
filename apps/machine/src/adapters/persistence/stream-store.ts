// The stream's own rows (RFC 0014): the planner entities' changes beside the tasks', where the sequence
// stands, and the database's identity. An area that owns an entity registers how its rows are read; the
// replay reads them in the tasks' own snapshot.
import type { EntityName } from "@hardness/contracts";
import type { DataSource, EntityManager } from "typeorm";

import type { EntityChange } from "../../application/task-store.ts";

/** The entities of `ids` as the API answers them, read on `manager` (the replay's snapshot). One that is gone is left out. */
export type EntityReader = (manager: EntityManager, ids: string[]) => Promise<Map<string, Record<string, unknown>>>;

const readers = new WeakMap<DataSource, Map<EntityName, EntityReader>>();

/** How an entity's rows are read for `entity.updated`; its table attaches the `entity_seq_stamp` trigger. */
export function registerEntity(db: DataSource, entity: EntityName, read: EntityReader): void {
  const known = readers.get(db) ?? new Map<EntityName, EntityReader>();
  known.set(entity, read);
  readers.set(db, known);
}

/** Every entity changed or deleted after `since`, oldest first, read on `manager`. */
export async function entityChangesSince(db: DataSource, manager: EntityManager, since: number): Promise<EntityChange[]> {
  const rows = (await manager.query("select seq, entity, id, op from changes where seq > $1 order by seq", [since])) as Array<{ seq: string; entity: EntityName; id: string; op: "update" | "delete" }>;
  const wanted = new Map<EntityName, string[]>();
  for (const row of rows) if (row.op === "update") wanted.set(row.entity, [...(wanted.get(row.entity) ?? []), row.id]);
  const values = new Map<EntityName, Map<string, Record<string, unknown>>>();
  for (const [entity, ids] of wanted) {
    const read = readers.get(db)?.get(entity);
    if (read) values.set(entity, await read(manager, ids));
    else console.error(`stream: no reader for "${entity}"; ${ids.length} change(s) left out`);
  }
  return rows.flatMap((row): EntityChange[] => {
    const at = { seq: Number(row.seq), entity: row.entity, id: row.id };
    if (row.op === "delete") return [{ ...at, value: null }];
    const value = values.get(row.entity)?.get(row.id);
    return value ? [{ ...at, value }] : [];
  });
}

export interface StreamPosition {
  /** The highest number any committed change holds or held; 0 before the first. */
  last: number;
  /** The highest number a prune removed: a cursor below it cannot be replayed from. */
  pruned: number;
}

export async function streamPosition(db: Pick<DataSource, "query">): Promise<StreamPosition> {
  const [row] = (await db.query(
    `select greatest((select max(seq) from tasks), (select max(seq) from task_tombstones), (select max(seq) from changes), s.pruned_seq) as last, s.pruned_seq as pruned from stream_state s`,
  )) as Array<{ last: string; pruned: string }>;
  return { last: Number(row?.last ?? 0), pruned: Number(row?.pruned ?? 0) };
}

/** Which database this is: a wiped one has another id, and a client then drops its cursor. */
export async function instanceId(db: Pick<DataSource, "query">): Promise<string> {
  const [row] = (await db.query("select instance_id from stream_state")) as Array<{ instance_id: string }>;
  if (!row) throw new Error("stream_state has no row");
  return row.instance_id;
}
