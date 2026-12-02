// The planner's `ChangeLog` over the stream's `changes` table (AddStream): one row per entity, its last change or its deletion, and a notice for the open
// streams. `planner_items` holds every entity in one table and stamps its own `seq` under the same lock, so it takes no `entity_seq_stamp` trigger of its own.
import type { ChangeLog } from "../../application/changes.ts";

export const streamChangeLog = (): ChangeLog => ({
  async record(tx, { entity, id, op, seq }) {
    await tx.query(
      `insert into changes (seq, entity, id, op, at) values ($1, $2, $3, $4, now())
         on conflict (entity, id) do update set seq = excluded.seq, op = excluded.op, at = excluded.at`,
      [seq, entity, id, op === "deleted" ? "delete" : "update"],
    );
    await tx.query(`select pg_notify('luna_stream', '{"type":"changed"}')`);
  },
});
