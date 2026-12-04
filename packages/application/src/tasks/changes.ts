// The stream's log of entity changes (RFC 0015, "One cursor"): the stream's own area writes it; what the planner needs of it is here.
import type { StreamEntity } from "@hardness/contracts";

/** The open transaction a change is written in: TypeORM's EntityManager is one. */
export interface Tx {
  query(sql: string, parameters?: unknown[]): Promise<unknown>;
}

export interface EntityChange {
  entity: StreamEntity;
  id: string;
  op: "updated" | "deleted";
  /** From `task_seq`, under the advisory lock of the `tasks_seq` trigger: the entity's own row holds the same number. */
  seq: number;
}

/** Notes a change in the transaction that makes it, so a replay never misses one and never tells of one that was rolled back. */
export interface ChangeLog {
  record(tx: Tx, change: EntityChange): Promise<void>;
}

/** Until the stream's log is wired: the entities carry their own `seq`, and nothing is replayed. */
export const noChangeLog = (): ChangeLog => ({ record: async () => {} });
